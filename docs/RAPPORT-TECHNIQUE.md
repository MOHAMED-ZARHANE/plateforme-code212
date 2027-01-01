# Rapport technique — plateforme Code 212 Projets

**Dépôt :** [MOHAMED-ZARHANE/plateforme-code212](https://github.com/MOHAMED-ZARHANE/plateforme-code212)<br>
**Objet :** suivre une version Java depuis son commit Git jusqu'à sa recette, avec des contrôles vérifiables et une démonstration reproductible.

## Résumé

Le projet met en place une chaîne de livraison pour le service Code 212. Une soumission est rattachée à un SHA Git; Maven exécute les contrôles; Jenkins publie les résultats, construit une image identifiée par digest et enregistre les mesures. Le digest doit être approuvé par l'encadrant avant la recette. Les chapitres 04 et 05 ajoutent une configuration de recette versionnée et une comparaison contrôlée de deux conteneurs.

L'application est volontairement légère : serveur HTTP Java, persistance PostgreSQL avec Flyway, contrats Pact et image Docker. Les manifestes Kubernetes et Argo CD documentent la cible GitOps. Les scripts de recette et de canary offrent un mode local pour la démonstration sans cluster.

## Workflow et prérequis utilisés

Chaque version est un commit sur GitHub. Le job Jenkins `plateforme-code212` (pipeline déclaratif du `Jenkinsfile`) suit `main` et se déclenche par interrogation du dépôt toutes les 2 minutes. Il enchaîne : tests et contrat (01, 02), image, digest, SBOM et provenance (03), autorisation de l'encadrant puis recette déclarée dans Git (04), comparaison stable/candidate (05) et mesures (06). Chaque étape publie son résultat sur la plateforme par le SHA du commit. Les numéros de build cités dans ce rapport sont ceux de ce job, sauf `demo-ch01`, job temporaire du chantier 01.

| Élément | Version ou valeur réellement utilisée |
|---|---|
| Jenkins | 2.580.3, en conteneur Docker, port 8081 |
| JDK de l'agent / cible du code | Temurin 21.0.13.1 / Java 17 (`maven.compiler.release`) |
| Maven | 3.9.9 |
| Docker (moteur de l'agent) | 28.3.2 |
| Registre d'images | registre OCI local `localhost:5000` |
| Base de données des tests | PostgreSQL 16 (`postgres:16-alpine`) via Testcontainers 1.20.4 |
| Migrations | Flyway 10.20.1 |
| Contrat | Pact JVM 4.6.14 |
| SBOM | plugin CycloneDX Maven 2.9.1 |
| Image de base | `eclipse-temurin:17-jre` |
| Plateforme | application Java du dépôt, port 8090, PostgreSQL |
| Kubernetes, Argo CD, Argo Rollouts | non disponibles au labo : manifestes fournis, recette et canary exécutés en mode sans cluster |

## Architecture

### Vue d'ensemble

La plateforme suit une version depuis son commit Git jusqu'au Product Label. Le SHA du commit relie toutes les étapes : la soumission, le build, l'image et la recette.

```text
Équipe ── dépose V1, V2, V3 (SHA) ──┐
Encadrant ── autorise, labellise ───┤
                                    ▼
GitHub ──► Jenkins ── résultats ─► Plateforme Java ──► PostgreSQL
              │       (par SHA)    (port 8090)         (Flyway)
              ├─► Maven : tests, Pact, PostgreSQL éphémère
              ├─► Registre Docker (port 5000) : image et digest
              └─► Recette locale : digest autorisé, /health
```

### Organisation du code

L'application est écrite en Java 17, avec le serveur HTTP du JDK et sans framework. Les paquets sont dans `ma.uca.code212`.

| Paquet | Rôle |
|---|---|
| `soumissions` | Domaine : `Soumission`, `Statut`, `Evenement`, règles dans `ServiceSoumissions`, stockage derrière l'interface `DepotSoumissions` |
| `web` | API JSON `ApiSoumissions`, contrôle des acteurs (`Acces`), pages du site |
| `comptes` | Comptes des équipes et des encadrants, sessions |
| `contrat` | Consommateur et fournisseur de test du contrat Pact (chantier 02) |
| `mesure` | Calcul du délai et de la fréquence de livraison (chantier 06) |

`ServiceSoumissions` contient toutes les règles du parcours et ne connaît que l'interface `DepotSoumissions`. Celle-ci a deux implémentations : `DepotEnMemoire` et `DepotJdbc`. `Application` choisit PostgreSQL si `DB_URL` est définie, sinon la mémoire. Les mêmes règles sont donc testées sans base (`ServiceSoumissionsTest`) et avec une vraie base (`DepotJdbcIT`).

### États d'une version

```text
VERIFYING ──► TO_FIX
    │
    └──────► VERIFIED ──► DEPLOYING ──► READY ──► Product Label
                              │
                              └───────► DEPLOY_FAILED
```

| Action | Acteur | Condition | État obtenu |
|---|---|---|---|
| Déposer une version | Équipe | SHA complet, révision et version nouvelles pour le projet | `VERIFYING` |
| Publier le build | Jenkins | Le build concerne le SHA soumis | `VERIFIED` ou `TO_FIX` |
| Attester l'image | Jenkins | L'image vient du build qui a vérifié la version | `VERIFIED` |
| Autoriser l'image | Encadrant | Le digest est celui attesté par Jenkins | `DEPLOYING` |
| Publier la recette | Jenkins | Digest lancé égal au digest autorisé, et `/health` répond | `READY` ou `DEPLOY_FAILED` |
| Attribuer le label | Encadrant | La version est `READY` et n'a pas encore de label | `READY` avec Product Label |

Une version en `TO_FIX` ne revient pas en arrière : l'équipe corrige et dépose une nouvelle version. V1 et V2 restent ainsi deux lignes séparées.

L'unicité du numéro de version et l'attestation de l'image ont été ajoutées plus tard le 29/12/2026 (commit `ad3a836`), après le parcours V1, V2, V3. C'est pourquoi la synthèse montre deux livraisons de V2, avec deux SHA différents.

### Échanges entre Jenkins et la plateforme

Jenkins ne connaît que le commit qu'il construit. Il retrouve la soumission par son SHA :

- `POST /api/projets/{projet}/revisions/{sha}/build` : résultat des tests ;
- `POST /api/projets/{projet}/revisions/{sha}/image` : digest de l'image construite ;
- `POST /api/projets/{projet}/revisions/{sha}/recette` : digest observé et santé du service ;
- `GET /api/approbations/{digest}` : vérifie que l'encadrant a autorisé ce digest.

Chaque écriture demande une preuve d'identité : une session pour l'équipe ou l'encadrant, une clé d'API pour Jenkins. Chaque transition est enregistrée dans la table `evenement` avec sa date et son acteur.

## 01 — Persister et tester avec PostgreSQL

### Modification effectuée

Le stockage en mémoire est complété par un dépôt PostgreSQL, `DepotJdbc`. Flyway crée et fait évoluer le schéma au démarrage.

| Migration | Contenu |
|---|---|
| `V1__creer_soumissions.sql` | Table `soumission` : SHA, statut, build, digests, Product Label |
| `V2__creer_evenements.sql` | Table `evenement` : journal des transitions |
| `V3__creer_utilisateurs.sql` | Table `utilisateur` : comptes |
| `V4__tracer_acteurs_et_images.sql` | Acteur de chaque action, digest attesté, digest autorisé unique |

La base protège elle-même les données importantes :

- `uq_soumission_projet_revision` : un commit n'est soumis qu'une fois par projet ;
- `ck_soumission_statut` : seuls les six états prévus sont acceptés ;
- `uq_soumission_digest_approuve` : un digest n'est autorisé que pour une seule version.

### Résultat attendu

Les tests d'intégration démarrent un PostgreSQL 16 éphémère avec Testcontainers. Le schéma est recréé et toutes les migrations sont appliquées avant chaque test. Une migration défectueuse doit donc faire échouer la suite et arrêter Jenkins avant la construction de l'image.

| Test de `DepotJdbcIT` | Ce qu'il vérifie |
|---|---|
| `persisteV1EtV2Separement` | SHA, statut, build et digest sont relus ; V1 et V2 restent séparées |
| `parcoursCompletEtActeurs` | Le parcours complet est relu, avec l'acteur de chaque événement |
| `uniciteProjetRevision` | PostgreSQL refuse deux fois la même révision pour un projet |
| `digestUniqueEnBase` | Un digest ne peut pas être autorisé pour deux versions |
| `rejetBuildAutreSha` | Un build d'un autre SHA est refusé et rien n'est écrit |
| `repetitionDuMemeResultat` | Le même résultat envoyé deux fois ne crée ni doublon ni événement |

`DepotUtilisateursJdbcIT` vérifie de la même façon la persistance des comptes.

### Preuve observée

La démonstration a été faite sur la branche `ch01-demo`, avec un job Jenkins temporaire `demo-ch01`, pour ne pas mettre de build cassé sur `main`. La migration `V5__migration_defectueuse.sql` contient une faute volontaire, `DEFAUT` au lieu de `DEFAULT` :

```sql
ALTER TABLE soumission ADD COLUMN environnement VARCHAR(30) NOT NULL DEFAUT 'recette';
```

| Build | Commit | Action | Résultat |
|---|---|---|---|
| `demo-ch01` #1 | `7c9533d` | Migration V5 ajoutée | **Rouge** : 7 tests en échec sur 73 |
| `demo-ch01` #2 | `74fabca` | Migration V5 retirée, même suite relancée | **Vert** : 73 tests réussis sur 73 |

![Build rouge](captures/ch01/01-rouge-build1-statut.jpg)

*Chantier 01 · build `demo-ch01` #1 · commit `7c9533d` · migration V5 ajoutée. Le build est en échec avec 7 tests rouges. Les artefacts ne contiennent ni SBOM ni image : le pipeline s'est arrêté avant la livraison.*

![Rapport de tests rouge](captures/ch01/02-rouge-build1-tests.jpg)

*Chantier 01 · build `demo-ch01` #1 · commit `7c9533d` · rapport de tests publié dans Jenkins. Les 7 échecs sont les 6 tests de `DepotJdbcIT` et celui de `DepotUtilisateursJdbcIT`. Les 66 autres tests passent.*

![Migration en cause](captures/ch01/03-rouge-build1-console-V5.jpg)

*Chantier 01 · build `demo-ch01` #1 · commit `7c9533d` · console. La migration en cause est `V5__migration_defectueuse.sql`, ligne 4 : `syntax error at or near "DEFAUT"`.*

![Build vert](captures/ch01/04-vert-build2-statut.jpg)

*Chantier 01 · build `demo-ch01` #2 · commit `74fabca` · migration V5 retirée. Le build réussit et va jusqu'au bout : la référence de l'image, la SBOM, la provenance et le résultat de la recette sont archivés.*

![Rapport de tests vert](captures/ch01/05-vert-build2-tests.jpg)

*Chantier 01 · build `demo-ch01` #2 · commit `74fabca` · rapport de tests publié dans Jenkins. Les 73 tests passent. Jenkins indique que les 7 tests en échec du build #1 sont réparés : 6 dans `soumissions` et 1 dans `comptes`.*

![Tests du build final](captures/ch01/06-build18-tests-73-passing.jpg)

*Job `plateforme-code212` · build #18 · les 73 tests passent, sans échec ni test ignoré.*

### Interprétation

Les 7 tests rouges sont exactement ceux qui utilisent PostgreSQL. Les tests en mémoire restent verts : sans une vraie base, cette erreur SQL n'aurait pas été vue avant le déploiement. La persistance est donc réellement testée.

Le message de Flyway donne directement le fichier, la ligne et le mot en cause. La correction ne demande aucun changement dans le code Java.

Entre les deux builds, le seul changement est le retrait du fichier V5. Le retour au vert avec la même suite confirme donc que cette migration était la seule cause de l'échec.

### Exécuté et simulé

- **Exécuté :** migrations Flyway, tests sur PostgreSQL 16, build rouge puis build vert dans Jenkins.
- **Provoqué volontairement :** l'erreur de la migration V5. Elle n'a jamais été fusionnée dans `main`.

### Reproduire

Docker doit être démarré.

```bash
mvn -B clean verify
```

Avec un moteur Docker 29 qui refuse la connexion de Testcontainers, ajouter `-Dapi.version=1.44`.

Pour revoir l'échec, copier `demo/chantier01/V5__migration_defectueuse.sql` dans `src/main/resources/db/migration/` et relancer la commande.

## 02 — Vérifier le contrat du résultat de build

### Modification effectuée

- `ClientResultatBuild` est l'adaptateur consommateur : il appelle `GET /builds/{n}` et lit `commit`, `buildNumber` et `passed`. `FournisseurResultatBuild` est un petit fournisseur HTTP de test ; la voie de production reste simulée.
- `ResultatBuildConsommateurPactTest` génère le contrat `target/pacts/plateforme-code212-resultat-build.json`. `ResultatBuildFournisseurPactIT` le vérifie côté fournisseur, pendant la phase Failsafe de `mvn -B clean verify` dans Jenkins.
- Le scénario `CONTRAT_SANS_COMMIT=true` (fichier `demo/scenario.env` ou paramètre Jenkins) lance Maven avec `-Dcontrat.sans.commit=true` : le fournisseur retire alors le champ `commit`.
- À côté du contrat, des tests métier refusent un résultat dont le SHA n'est pas celui de la soumission : `ServiceSoumissionsTest.refuseBuildDunAutreCommit` et `DepotJdbcIT.rejetBuildAutreSha`.

### Résultat attendu

Sans le champ `commit`, la vérification fournisseur échoue, Maven échoue et Jenkins s'arrête avant de construire l'image. Rien ne peut donc être promu. Une fois le champ rétabli, la même suite passe.

### Preuve observée

| Build | Commit | Action | Résultat |
|---|---|---|---|
| #10 | `1ab69a8` | Le fournisseur retire `commit` | **Rouge** : `ResultatBuildFournisseurPactIT` échoue, `BUILD FAILURE` |
| #11 | `36d7afc` | Le fournisseur respecte de nouveau le contrat | **Vert** : consommateur et fournisseur passent |

![Pact rouge](captures/ch02/01-rouge-build10-champ-commit-manquant.jpg)

*Chantier 02 · build #10 · commit `1ab69a8` · le fournisseur retire `commit`. Le rapport de test Jenkins nomme le champ manquant : « Actual map is missing the following keys: commit ».*

![Promotion bloquée](captures/ch02/02-rouge-build10-sans-image.jpg)

*Chantier 02 · build #10 · commit `1ab69a8`. Le build est rouge et n'archive ni image, ni SBOM, ni provenance. Le journal indique « Build ou contrat en échec : la promotion est bloquée. » et toutes les étapes 03 à 06 sont sautées.*

![Pact vert](captures/ch02/03-vert-build11-contrat-respecte.jpg)

*Chantier 02 · build #11 · commit `36d7afc` · champ rétabli. Les deux tests du paquet `contrat` passent ; Jenkins marque le test fournisseur comme réparé.*

### Interprétation

Le contrat protège ce dont la plateforme a besoin pour relier un build à une soumission : sans `commit`, le résultat ne peut plus être rattaché au bon SHA. Le changement est détecté dans le build, avant toute image. Le contrat vérifie la forme de la réponse ; les tests métier vérifient la règle, c'est-à-dire qu'un build d'un autre SHA est refusé.

### Exécuté et simulé

- **Exécuté :** génération et vérification du contrat dans Jenkins, builds #10 et #11.
- **Simulé :** le fournisseur est un serveur HTTP de test ; la voie de production n'est pas appelée.

## 03 — Contrôler la provenance de l'image

### Modification effectuée

- Après `mvn -B clean verify`, Jenkins construit l'image avec le `Dockerfile` fourni, à partir du JAR testé. L'image porte le commit et le numéro de build dans ses étiquettes OCI.
- `image-publier.sh` pousse l'image dans le registre `localhost:5000` avec les tags `<sha court>` et `build-<n>`, puis relève son digest.
- Le plugin CycloneDX produit `sbom.json` et `sbom.xml`. **Périmètre :** le JAR applicatif et ses dépendances Maven d'exécution, hors image de base.
- `provenance.sh` écrit `provenance.json`, qui lie le commit, le numéro de build, le job, le digest, l'empreinte du JAR et celle de la SBOM. Son empreinte est archivée dans `provenance.json.sha256`.
- **Variante documentée :** le registre du labo ne stocke pas d'attestation. La provenance est donc un manifeste conservé par le job de confiance, comme artefact Jenkins. Si le credential `code212-provenance` existe, le manifeste est signé en HMAC-SHA256 (`provenance.json.sig`). Il n'est pas configuré sur le job `plateforme-code212` : ses journaux affichent « provenance non signée », et seule l'empreinte SHA-256 protège le manifeste.
- `verifier-digest.sh` contrôle l'intégrité du manifeste, vérifie que la provenance concerne le commit construit, puis compare le digest réel de l'image candidate au digest attesté. Le paramètre `IMAGE_CANDIDATE` permet de proposer une autre image.

### Résultat attendu

L'image construite par le build est acceptée. Une autre image, même déjà publiée et autorisée pour une version précédente, est refusée, et le pipeline s'arrête avant l'autorisation et la recette.

### Preuve observée

| Build | Image candidate | Digest attendu | Résultat |
|---|---|---|---|
| #21 (`a1f442b`) | image du build, `sha256:590e128f…` | `sha256:590e128f…` | **ACCEPTÉ** |
| #22 (`a1f442b`) | image de V3, `sha256:766a1bd1…` | `sha256:2ddac46c…` | **REFUSÉ**, build rouge |

![Digest publié](captures/ch03/01-build21-digest-publie.jpg)

*Chantier 03 · build #21 · commit `a1f442b` · publication de l'image. Le registre renvoie le digest `sha256:590e128f…` pour les tags `a1f442b1a1e3` et `build-21`.*

![SBOM et provenance archivées](captures/ch03/02-build21-artefacts-sbom-provenance.jpg)

*Chantier 03 · build #21 · commit `a1f442b`. Le job archive `image.env`, `provenance.json`, son empreinte, `sbom.json`, `sbom.xml` et `controle-digest.txt`.*

![Cas accepté](captures/ch03/03-accepte-build21-controle-digest.jpg)

*Chantier 03 · build #21 · contrôle avant promotion. Digest observé égal au digest attendu pour le build 21 et le commit `a1f442b` : « ACCEPTÉ ».*

![Cas refusé](captures/ch03/04-refuse-build22-image-v3.jpg)

*Chantier 03 · build #22 · `IMAGE_CANDIDATE` = image de V3. Le digest observé `766a1bd1…` diffère du digest attesté `2ddac46c…` : « REFUSÉ ». L'autorisation de l'encadrant et les étapes 04 à 06 sont sautées.*

![Artefacts du build final](captures/ch03/05-build18-artefacts.jpg)

*Job `plateforme-code212` · build #18 · Jenkins archive le digest, la SBOM, la provenance et les résultats de recette et de canary.*

Les journaux et artefacts complets de trois builds d'un premier job de l'équipe, `code212-ch03`, sont aussi conservés dans `preuves/ch03/` : build 1 accepté, build 2 refusé, build 3 accepté avec la provenance **signée** (« Provenance signée (HMAC-SHA256) », fichier `provenance.json.sig`).

### Interprétation

Le contrôle porte sur le digest, pas sur un nom ou un tag : une image ne passe que si c'est exactement celle que le build validé a produite. Le cas #22 le montre avec une image réelle, déjà autorisée pour V3, qui est pourtant refusée parce qu'elle ne vient pas de ce build. Les builds #21 et #22 portent sur le même commit mais donnent deux digests différents, car le numéro de build est inscrit dans l'image (étiquette OCI et variable d'environnement). C'est pourquoi la provenance enregistre le numéro de build et pas seulement le SHA. Sans signature, le manifeste prouve l'intégrité mais pas l'authenticité face à quelqu'un qui pourrait modifier l'espace de travail Jenkins ; c'est ce que la variante signée du build 3 de `code212-ch03` corrige.

### Exécuté et simulé

- **Exécuté :** image, digest, SBOM, provenance, cas accepté (#21) et cas refusé (#22).
- **Variante :** provenance conservée par le job ; non signée sur `plateforme-code212` faute de clé, signée sur le build 3 de `code212-ch03` (`preuves/ch03/`).

## 04 — Déployer et restaurer avec GitOps

### Modification effectuée

- `deploy/recette/` contient un Deployment avec des sondes `readinessProbe` et `livenessProbe` sur `/health`, son Service, et une Kustomization qui déclare l'image **par digest**.
- `argocd/application.yaml` relie l'application `code212-recette` au chemin `deploy/recette`. La synchronisation est manuelle, pour que l'autorisation Jenkins passe avant.
- `gitops-maj-digest.sh` prépare la modification Git du digest et l'archive sous `target/gitops/recette.patch`, sans la pousser. Elle n'est intégrée dans un commit qu'après la vérification du build et l'autorisation du digest. Le build #5 archive ce patch pour V2, intégré ensuite par le commit `93cec47`.
- Avec `RECETTE_DEPUIS_GIT=true`, `approbation.sh` revalide le digest déclaré dans Git, puis `recette-locale.sh` lance cette image, compare le digest lancé aux digests déclaré et autorisé, et interroge `/health`.

### Résultat attendu

La recette lance exactement l'image déclarée dans Git. Si la révision déclare V3, `/health` ne répond pas et la recette échoue. Le `git revert` de cette révision doit remettre V2 et une recette saine.

### Preuve observée

| Build | Révision de configuration | Image lancée | `/health` | Résultat |
|---|---|---|---|---|
| #7 | `93cec47` (déclare V2) | `sha256:1ac633df…` | OK | RECETTE OK |
| #8 | `84673c1` (déclare V3) | `sha256:766a1bd1…` | KO | RECETTE EN ÉCHEC |
| #9 | `d7afe2d` (`git revert` de `84673c1`) | `sha256:1ac633df…` | OK | RECETTE OK |

![Approbation de l'encadrant](captures/ch04/06-approbation-encadrant.jpg)

*Job `plateforme-code212` · build #5 · l'encadrant autorise le digest de V2; Jenkins vérifie ensuite l'autorisation avant la recette.*

![Label de V2 sur la plateforme](captures/ch04/07-label-v2.jpg)

*Plateforme · V2 est `READY`, son digest de recette est enregistré et le Product Label « Code 212 Ready » lui est attribué.*

![Recette V2](captures/ch04/01-recette-build7-v2-ok.jpg)

*Chantier 04 · build #7 · révision `93cec47`. Digest déclaré dans Git, image lancée et digest autorisé sont identiques (V2) ; `/health` OK.*

![Révision V3](captures/ch04/02-revision-84673c1-diff-v3.jpg)

*Chantier 04 · commit `84673c1` · diff du manifeste : le digest de V2 est remplacé par celui de V3 dans `deploy/recette/kustomization.yaml`.*

![Recette V3 en échec](captures/ch04/03-recette-build8-v3-echec.jpg)

*Chantier 04 · build #8 · révision `84673c1`. L'image de V3 est bien celle qui tourne, mais `/health` est KO : « RECETTE EN ÉCHEC ».*

![Retour à V2 dans Git](captures/ch04/04-revision-d7afe2d-revert-v2.jpg)

*Chantier 04 · commit `d7afe2d` · `git revert` de `84673c1` : le manifeste déclare de nouveau le digest de V2.*

![Recette après retour](captures/ch04/05-recette-build9-retour-v2-ok.jpg)

*Chantier 04 · build #9 · révision `d7afe2d`. L'image de V2 est relancée et `/health` répond : le retour arrière est vérifié.*

![Recette du build final](captures/ch04/08-recette-build18-ok.jpg)

*Job `plateforme-code212` · build #18 · le digest déclaré est celui lancé et approuvé; `/health` répond et la recette est déclarée OK.*

### Interprétation

La version en recette est celle que Git déclare, et le contrôle compare l'image réellement lancée à cette déclaration et à l'autorisation. Le retour arrière n'est pas une manipulation à la main : c'est un nouveau commit, que l'on peut relire, rejouer ou annuler. L'historique garde la promotion de V3 et son annulation. Le message « Aucune soumission pour … » des journaux est normal : ces révisions de configuration ne sont pas des versions soumises sur la plateforme.

### Exécuté et simulé

- **Exécuté :** recette locale depuis Git (builds #7 à #9), diff des manifestes, retour arrière par `git revert`.
- **Non exécuté :** synchronisation Argo CD, faute de cluster. Comme le prévoit l'énoncé en mode sans cluster, le rapport fournit le diff des manifestes et le résultat observé de la recette locale.

## 05 — Bloquer une version dégradée

### Modification effectuée

- `canary-comparer.sh` démarre deux conteneurs du même digest : la stable avec `DELAI_MS=0`, la candidate avec le délai `DELAI_CANDIDATE_MS` (variante de démonstration qui ralentit les réponses). Chacune reçoit 200 requêtes `GET /api/soumissions`.
- **Métrique :** latence p95. **Seuil :** p95 ≤ 150 ms. **Minimum :** 200 requêtes. La durée d'observation de chaque version est mesurée et notée.
- La décision est écrite dans `target/canary/decision.md`, avec les CSV `mesures-stable.csv` et `mesures-candidate.csv`. Après la décision, le script vérifie que la stable répond toujours sur `/health`.
- `deploy/rollout/rollout.yaml` décrit la cible avec cluster : 25 % du trafic vers la candidate, pause de 30 s, 50 %, analyse, puis 100 %. Ce manifeste n'est pas appliqué.

### Résultat attendu

Avec 250 ms de délai, le p95 de la candidate dépasse 150 ms : elle est interrompue et la stable reste accessible. Sans délai, la candidate respecte le seuil et peut être promue.

### Preuve observée

| Build | Délai candidate | p95 stable | p95 candidate | Durée d'observation (stable / candidate) | Décision |
|---|---|---|---|---|---|
| #5 | 250 ms | 11,6 ms | 273,4 ms | 4 s / 56 s | INTERRUPTION |
| #21 | 0 ms | 11,9 ms | 11,6 ms | 4 s / 3 s | PROMOTION |
| #18 | 0 ms | 12,4 ms | 13,1 ms | 4 s / 5 s | PROMOTION |

![Version dégradée interrompue](captures/ch05/01-degradee-build5-interruption.jpg)

*Chantier 05 · build #5 · candidate à 250 ms. 200 requêtes par version, p95 candidat 273,4 ms > 150 ms : « INTERRUPTION ». La stable répond toujours sur `/health`.*

![Version saine promue](captures/ch05/02-stable-build21-promotion.jpg)

*Chantier 05 · build #21 · candidate sans délai. p95 candidat 11,6 ms ≤ 150 ms : « PROMOTION ».*

![Détail de l'interruption du build 5](captures/ch05/03-canary-build5-interruption-detail.jpg)

*Job `plateforme-code212` · build #5 · les 200 mesures donnent un p95 candidat de 273,4 ms, supérieur au seuil de 150 ms; la candidate est interrompue et la stable reste saine.*

![Promotion du canary au build 18](captures/ch05/04-canary-build18-promotion.jpg)

*Job `plateforme-code212` · build #18 · 200 requêtes par version; p95 stable 12,4 ms et candidat 13,1 ms. La candidate respecte le seuil de 150 ms et la décision est PROMOTION.*

### Interprétation

La décision ne dépend que de mesures enregistrées et d'un seuil écrit dans le rapport de décision : on peut la refaire à partir des CSV archivés. Le p95 détecte nettement le ralentissement, car le délai ajouté est 20 fois plus grand que la latence normale. Les builds #7, #9, #11, #12 et #13, lancés avec le même délai de 250 ms, ont aussi abouti à INTERRUPTION.

### Exécuté et simulé

- **Exécuté :** comparaison de deux conteneurs locaux sous la même charge, à chaque build réussi.
- **Simulé :** le déploiement progressif. Le rapport de décision l'indique dans son titre : « SIMULATION du déploiement progressif, mode sans cluster ». Argo Rollouts n'est pas appliqué.

## 06 — Mesurer le délai et la fréquence de livraison

### Modification effectuée

- `MesureLivraison` calcule le délai commit → recette des versions livrées et la fréquence de livraison sur une période explicite. Une version en `TO_FIX` ou en `DEPLOY_FAILED` est exclue du délai.
- `evenements-run.sh` exporte les événements de chaque build (`COMMIT`, `BUILD_OK`, `APPROBATION`, `RECETTE_OK`…). Le commit, le build et le déploiement y sont associés au même identifiant de révision.
- Chaque build écrit aussi `target/mesures/run.csv` : durée de la phase Maven et état du cache.
- L'API expose les agrégats par `GET /api/metriques`.

### Résultat attendu

Sur le CSV fourni, V2 doit prendre 13 minutes et V1 doit être exclue. Sur les exécutions réelles, le calcul doit pouvoir être relancé depuis l'export archivé.

### Preuve observée

| Données | Versions livrées | Délai commit → recette | Exclues | Fréquence |
|---|---|---|---|---|
| `mesures/evenements-exemple.csv` | V2 | 13 min | V1 (TO_FIX), V3 (DEPLOY_FAILED) | 26,18 par jour sur 09:00 → 09:55 |
| Export du build #21 (`a1f442b`) | 1 | 2 min | aucune | 720 par jour sur 2 min 37 s |

Comparaison avant / après une amélioration du pipeline, le cache Maven :

| Build | Commit | Cache | Durée Maven | Durée totale |
|---|---|---|---|---|
| #12 | `9368fc2` | froid : dépendances téléchargées | 1 min 39 s | 182 s |
| #13 | `7452345` | chaud | 23,8 s | 142 s |

![Mesures](captures/ch06/01-mesures-build21-exemple-et-run.jpg)

*Chantier 06 · build #21 · étape 06. Tableau calculé sur le CSV d'exemple (V2 : 13 min, V1 et V3 exclues) puis sur l'export réel du build (2 min).*

![Cache froid](captures/ch06/02-cache-froid-build12.jpg)

*Chantier 06 · build #12 · commit `9368fc2` · cache froid. Phase Maven : 1 min 39 s ; ligne `12,avant,12,101,froid` de `run.csv`.*

![Cache chaud](captures/ch06/03-cache-chaud-build13.jpg)

*Chantier 06 · build #13 · commit `7452345` · cache chaud. Phase Maven : 23,8 s ; ligne `13,apres,13,25,chaud` de `run.csv`.*

![Mesures du build final](captures/ch06/04-mesures-build18.jpg)

*Job `plateforme-code212` · build #18 · Jenkins calcule le rapport à partir des événements de ce run et archive le CSV des mesures.*

### Interprétation

Le calcul retrouve la valeur attendue de 13 minutes, donc il est correct sur des données connues. Sur un seul run, la fréquence n'a pas de sens : 720 livraisons par jour vient d'une période de moins de 3 minutes. Elle doit se calculer sur une période plus longue, par exemple une journée de travail. Pour le cache, l'échantillon est d'**un run de chaque côté**. Il montre un gain d'environ 75 s sur la phase Maven sur cette machine, mais il ne permet pas de mesurer la variabilité. Il faudrait plusieurs runs par état de cache pour conclure de façon plus générale.

### Reproduire

```bash
java -cp "target/code212-projets.jar:target/lib/*" ma.uca.code212.mesure.MesureLivraison mesures/evenements-exemple.csv
java -cp "target/code212-projets.jar:target/lib/*" ma.uca.code212.mesure.MesureLivraison mesures-run/evenements-run.csv
```

La seconde commande est celle de l'étape 06 du `Jenkinsfile` ; l'export `evenements-run.csv` de chaque build est archivé dans Jenkins.

## Exécuté / simulé

Les builds Jenkins `plateforme-code212` #1 à #22 ont été exécutés. Les échecs V1 et V3 ainsi que le scénario Pact rouge sont volontaires et décrits dans leurs sections; le build #18 termine avec 73 tests réussis.

| Élément | Exécution et preuve |
|---|---|
| Tests Java, PostgreSQL et Pact | Exécutés dans Jenkins. Le build Ch01 #1 montre l'échec volontaire de la migration V5; le #2 passe 73 tests. Les builds Pact #10 et #11 montrent le contrat refusé puis rétabli. Le build #18 passe 73 tests sur 73. |
| Image, digest, SBOM et provenance | Construits et archivés par Jenkins sur les builds réussis. Le build #18 contient `image.env`, les SBOM JSON/XML et la provenance. Les cas Ch03 #21 accepté et #22 refusé vérifient le contrôle du digest. |
| Approbation et Product Label | L'encadrant approuve le digest de V2 avant la recette (build #5); la plateforme affiche V2 `READY` avec le Product Label « Code 212 Ready ». |
| Recette depuis Git | Exécutée sans cluster. Les builds #7 à #9 couvrent recette V2 saine, V3 en échec et retour arrière V2 sain; le build #18 confirme une recette saine. |
| Canary stable/candidate | Exécuté sans cluster, avec 200 requêtes par version et décision au p95, seuil de 150 ms. Le build #5 interrompt la candidate à 273,4 ms; le build #18 la promeut à 13,1 ms. |
| Mesures de livraison | Calculées et archivées dans les builds Jenkins, dont le build #18; les exemples de cache froid/chaud sont documentés aux builds #12 et #13. |
| Synchronisation Argo CD et Argo Rollouts dans un cluster | Non exécutées. Les manifestes et la procédure sont fournis; les démonstrations Ch04 et Ch05 ci-dessus utilisent le mode local sans cluster. |

Les captures sont intégrées au dépôt et présentées dans les sections 01 à 06. Les huit captures supplémentaires reçues pour cette synthèse sont également référencées ci-dessous.

## Captures ajoutées à la synthèse

| Fichier | Preuve |
|---|---|
| `captures/ch01/06-build18-tests-73-passing.jpg` | 73 tests réussis au build #18 |
| `captures/ch03/05-build18-artefacts.jpg` | Artefacts de livraison archivés au build #18 |
| `captures/ch04/06-approbation-encadrant.jpg` | Approbation du digest V2 |
| `captures/ch04/07-label-v2.jpg` | V2 READY et Product Label |
| `captures/ch04/08-recette-build18-ok.jpg` | Recette saine au build #18 |
| `captures/ch05/03-canary-build5-interruption-detail.jpg` | Candidate interrompue au build #5, p95 273,4 ms |
| `captures/ch05/04-canary-build18-promotion.jpg` | Candidate promue au build #18, p95 13,1 ms |
| `captures/ch06/04-mesures-build18.jpg` | Mesures de livraison archivées au build #18 |

## Synthèse du parcours V1 → V2 → V3

Les trois versions ont été livrées le 29/12/2026 sur le job Jenkins `plateforme-code212`. Le détail de chaque build est dans `docs/GUIDE-DEMONSTRATION.md`.

| Version | Changement | Build | Contrôle qui décide | Statut sur la plateforme |
|---|---|---|---|---|
| V1 (`0cfafa5`) | Deux réservations adjacentes sont refusées comme un chevauchement | #2 | Tests unitaires : `creneauxAdjacentsSontAutorises` échoue, aucune image n'est construite | TO_FIX |
| V2 (`1a2f573`) | Correction de la comparaison des créneaux | #3 | Recette : `/health` injoignable, à cause du script de recette et non du code | DEPLOY_FAILED |
| V2 (`f49d64d`) | Même code, livré après la correction du script de recette | #5 | Tous les contrôles passent : tests, contrat Pact, digest `sha256:1ac633df…` autorisé, recette saine | READY, Product Label « Code 212 Ready » |
| V3 (`609aff0`) | Route de santé renommée de `/health` en `/sante` | #6 | Recette : le digest est autorisé, mais `/health` ne répond plus | DEPLOY_FAILED |

Ce parcours montre que chaque contrôle arrête un défaut différent. Les tests arrêtent l'erreur métier de V1 avant qu'une image n'existe. La recette arrête V3 alors que ses tests sont verts et que son digest est autorisé : une approbation ne suffit pas pour obtenir le Product Label. Le premier échec de V2 venait de l'outillage de recette. Après correction, la même version a été livrée de nouveau et elle est la seule à obtenir le label.

Le retour arrière a été fait dans Git : le commit `84673c1` déclarait V3 en recette (build #8, échec), et son `git revert` (`d7afe2d`, build #9) a rétabli le digest de V2, avec une recette saine. Le délai entre le commit de V2 et sa recette est de 2 minutes. La route `/health` a ensuite été rétablie sur `main` : le build #18 passe les 73 tests et la recette, et la comparaison stable/candidate conclut à la promotion (p95 candidat de 13,1 ms pour un seuil de 150 ms).
