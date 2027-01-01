# Rapport technique — plateforme Code 212 Projets

**Dépôt :** [MOHAMED-ZARHANE/plateforme-code212](https://github.com/MOHAMED-ZARHANE/plateforme-code212)<br>
**Objet :** suivre une version Java depuis son commit Git jusqu'à sa recette, avec des contrôles vérifiables et une démonstration reproductible.

## Résumé

Le projet met en place une chaîne de livraison pour le service Code 212. Une soumission est rattachée à un SHA Git; Maven exécute les contrôles; Jenkins publie les résultats, construit une image identifiée par digest et enregistre les mesures. Le digest doit être approuvé par l'encadrant avant la recette. Les chapitres 04 et 05 ajoutent une configuration de recette versionnée et une comparaison contrôlée de deux conteneurs.

L'application est volontairement légère : serveur HTTP Java, persistance PostgreSQL avec Flyway, contrats Pact et image Docker. Les manifestes Kubernetes et Argo CD documentent la cible GitOps. Les scripts de recette et de canary offrent un mode local pour la démonstration sans cluster.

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

## 02 — Contrat du résultat de build

Le contrat Pact vérifie l'échange entre le consommateur Jenkins et l'API qui enregistre un résultat de build. Le test consommateur produit le contrat; le test fournisseur vérifie que l'API le respecte. Le pipeline lance les tests unitaires avec Surefire et les tests d'intégration avec Failsafe. Le scénario `CONTRAT_SANS_COMMIT=true` retire volontairement le commit du résultat afin de montrer qu'un contrat incompatible bloque la livraison.

## 03 — Image, digest, SBOM et provenance

Après `mvn clean verify`, Jenkins construit l'image à partir du JAR testé. Le commit et le numéro de build sont inscrits dans les métadonnées OCI et les variables d'exécution. `image-publier.sh` pousse les tags au registre et relève le digest immuable. Maven génère la SBOM CycloneDX; `provenance.sh` produit la provenance; `verifier-digest.sh` vérifie la provenance et refuse une image candidate dont le digest ne correspond pas au build attesté.

## 04 — Recette déclarée dans Git et retour arrière

Les ressources de recette sont dans `deploy/recette/`: un Deployment, son Service et une Kustomization qui fixe l'image par digest. `argocd/application.yaml` relie le dépôt à ce chemin et crée le namespace de recette. La synchronisation Argo CD est manuelle afin que le contrôle d'approbation Jenkins précède toute mise en recette.

`gitops-maj-digest.sh` remplace le digest dans l'espace de travail Jenkins et archive le patch sous `target/gitops/recette.patch`; il ne pousse pas de commit. `approbation.sh` interroge uniquement `GET /api/approbations/{digest}`; un digest non autorisé bloque la suite, y compris lorsqu'il est déjà présent dans Git. `recette-locale.sh` lit le digest de `deploy/recette/kustomization.yaml`, lance cette image sur le port 18080 (configurable par `RECETTE_PORT`), puis vérifie que le digest réellement lancé est celui déclaré et approuvé et que `/health` répond. Le résultat détaillé est écrit dans `target/recette/resultat.txt`. Pour qu'Argo CD lise une nouvelle version, un opérateur doit intégrer le patch approuvé dans un commit du dépôt surveillé, puis synchroniser l'application.

Pour revenir à une version précédente, rétablir dans `deploy/recette/kustomization.yaml` son digest approuvé dans un nouveau commit, ou utiliser `git revert` sur le commit de promotion. Après approbation, synchroniser l'application Argo CD. L'historique Git conserve les deux versions et le changement de retour arrière.

Le digest initial du manifeste est une valeur d'amorçage nulle, pas une image livrable. Il doit être remplacé par `scripts/gitops-maj-digest.sh` avec le digest réellement construit et approuvé avant toute synchronisation.

## 05 — Version dégradée simulée

`canary-comparer.sh` démarre deux conteneurs depuis le même digest : la version stable avec `DELAI_MS=0` et la candidate avec le délai configuré (250 ms par défaut). Il envoie 200 requêtes à `/api/soumissions` pour chaque version et calcule le p95. Si le p95 candidat dépasse 150 ms, la candidate est arrêtée et la stable reste disponible; sinon, la candidate respecte le seuil. Les mesures sont écrites dans `target/canary/mesures-stable.csv` et `target/canary/mesures-candidate.csv`; `target/canary/decision.md` contient les p50, p95 et la décision.

`deploy/rollout/rollout.yaml` décrit le routage stable/canary d'Argo Rollouts; la révision candidate fixe `DELAI_MS=250` tandis que le ReplicaSet stable conserve son template antérieur. `analysis-template.yaml` vérifie la valeur `delaiMs` exposée par `/version`. Ces manifestes illustrent le contrôle côté cluster; ils ne sont pas appliqués par le pipeline sans installation d'Argo Rollouts. Comme pour la recette, remplacer le digest d'amorçage avant application.

## 06 — Mesures de livraison

`MesureLivraison` calcule les délais entre commit et livraison ainsi que la fréquence de livraison à partir du journal des événements. Le pipeline ajoute les événements de chaque run et archive le CSV, le rapport et les mesures Maven. L'API expose également les agrégats via `GET /api/metriques`.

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

## Exécuté / simulé

| Élément | Mode et preuve |
|---|---|
| Build, tests Java, Pact et intégration PostgreSQL | `mvn -B verify` compile; les 15 tests unitaires et le test fournisseur Pact passent. `DepotJdbcIT` ne démarre pas, car l'API Docker de l'environnement renvoie un moteur sans informations valides; la vérification complète reste à refaire sur l'agent Docker de l'équipe. |
| Image, SBOM et provenance | Le pipeline les construit avec Docker et un registre accessibles. La SBOM a été produite pendant `mvn -B verify`; la construction et la publication de l'image n'ont pas été lancées ici, car le registre `localhost:5000` ne répond pas. |
| Approbation de recette | Le contrôle interroge l'API de la plateforme et n'accepte que le digest autorisé. Il n'a pas été exécuté ici : l'API de la plateforme n'est pas démarrée. |
| Recette sans cluster | Le script lance l'image déclarée par digest, compare l'identité de l'image du conteneur et vérifie `/health`. Le scénario n'a pas été exécuté ici faute d'image publiée et approuvée. |
| Synchronisation Argo CD | Décrite par les manifestes, à exécuter dans un cluster configuré; synchronisation manuelle après approbation. |
| Comparaison stable/candidate | Le script envoie 200 requêtes par version et décide d'après le p95 (seuil 150 ms). Il produit deux CSV de mesures et `target/canary/decision.md`. La comparaison n'a pas été lancée ici, faute d'image publiée. |
| Rollout Argo | Manifeste et analyse fournis; ils ne sont pas appliqués. La comparaison locale ne nécessite pas de cluster. |

`bash -n scripts/*.sh` passe dans WSL. La vérification Maven complète doit être relancée dans un environnement où Testcontainers peut joindre un moteur Docker fonctionnel. Les captures de démonstration sont à joindre après exécution; aucune capture d'écran de run n'est incluse tant qu'elle n'a pas été produite.

## Captures à joindre après démonstration

1. `01-build-pact.png` — build Jenkins vert et rapports de tests/Pact.
2. `02-image-digest.png` — digest, SBOM et provenance archivés.
3. `03-approbation.png` — approbation du digest sur la plateforme.
4. `04-recette-gitops.png` — digest déclaré dans Git et recette saine.
5. `05-canary.png` — `decision.md` et CSV stable/candidate archivés, avec le p95 et le seuil de 150 ms.
6. `06-mesures.png` — rapport des mesures de livraison.
