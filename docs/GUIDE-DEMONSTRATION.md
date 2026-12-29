# Guide de démonstration

Ce parcours montre le passage commit → build → image → approbation → recette, puis la version dégradée simulée et les mesures. Les commandes shell nécessitent Bash (Linux, macOS ou WSL), Git, Java 17, Maven, Docker et `curl`. La plateforme locale et le registre doivent être démarrés pour exécuter Jenkins de bout en bout.

## Préparation

1. Se placer sur la branche de démonstration et vérifier qu'elle contient le code attendu :

   ```bash
   git status --short --branch
   git log --oneline -5
   ```

2. Lancer les contrôles Java :

   ```bash
   mvn -B clean verify
   ```

3. Démarrer la plateforme locale (après le build, qui produit le JAR utilisé par l'image) :

   ```bash
   docker compose up --build -d
   curl -fsS http://localhost:8090/health
   ```

4. Dans Jenkins, sélectionner le dépôt et vérifier que le registre Docker `localhost:5000` est disponible depuis l'agent. Le pipeline utilise `http://host.docker.internal:8090` pour joindre la plateforme.

## Parcours V1 → V2 → V3

Le fichier `VERSION` identifie la version livrée et `demo/scenario.env` sélectionne les comportements à illustrer. Chaque étape est un commit distinct : son SHA relie la soumission sur la plateforme, le build Jenkins et les événements de livraison. Un paramètre Jenkins renseigné prévaut sur `demo/scenario.env`.

Le parcours ci-dessous a été exécuté le 29/12/2026 sur le job Jenkins `plateforme-code212` (builds 1 à 14). Les résultats indiqués sont ceux des journaux de ces builds.

### Les trois versions

| Version | Commit | Changement | Build | Résultat |
|---|---|---|---|---|
| V1 | `0cfafa5` | `Reservation.chevauche` traite deux réservations adjacentes comme un chevauchement | #2 | Échec des tests : `ServiceReservationsTest.creneauxAdjacentsSontAutorises` lève « Créneau déjà occupé ». Image non construite, promotion bloquée. |
| V2 | `1a2f573` | Correction de la comparaison des créneaux | #3 | Tests et contrat verts, digest `sha256:d7e652c4…` autorisé par l'encadrant, mais `/health` injoignable pendant la recette (DEPLOY_FAILED). La cause était le script de recette, corrigé ensuite par la PR #9. |
| V2 | `f49d64d` | Nouvelle livraison de V2 après la correction de la recette | #5 | Build, contrat, digest `sha256:1ac633df…` autorisé, recette saine. Délai commit → recette : 2 min. |
| V3 | `609aff0` | Route de santé renommée de `/health` en `/sante` | #6 | Tests verts et digest `sha256:766a1bd1…` autorisé, mais la recette échoue : `/health` ne répond plus. |

### Recette depuis Git et retour arrière (Ch04)

Avec `RECETTE_DEPUIS_GIT=true`, la recette lance le digest déclaré dans `deploy/recette/kustomization.yaml`, après avoir vérifié qu'il est autorisé.

| Commit | Digest déclaré dans Git | Build | Résultat |
|---|---|---|---|
| `93cec47` : la recette déclare V2 | `sha256:1ac633df…` (V2) | #7 | Recette saine |
| `84673c1` : la recette déclare V3 | `sha256:766a1bd1…` (V3) | #8 | Recette en échec : `/health` ne répond pas |
| `d7afe2d` : `git revert` de `84673c1` | `sha256:1ac633df…` (V2) | #9 | Recette saine : retour à V2 |

Le retour arrière est un nouveau commit : l'historique Git garde la promotion de V3 et son annulation.

### Contrat cassé puis réparé (Ch02)

| Commit | Scénario | Build | Résultat |
|---|---|---|---|
| `1ab69a8` | `CONTRAT_SANS_COMMIT=true` : le fournisseur retire le champ `commit` | #10 | `ResultatBuildFournisseurPactIT` échoue (corps de réponse non conforme). Image non construite, promotion bloquée. |
| `36d7afc` | `CONTRAT_SANS_COMMIT=false` | #11 | Contrat vérifié, build vert |

### Version dégradée simulée (Ch05)

Chaque build réussi compare la version stable (`DELAI_MS=0`) et une candidate sur 200 requêtes `GET /api/soumissions`, avec un seuil p95 ≤ 150 ms.

| Build | Délai candidate | p95 stable | p95 candidate | Décision |
|---|---|---|---|---|
| #5 (V2) | 250 ms | 11,6 ms | 273,4 ms | INTERRUPTION : la candidate est arrêtée, la stable reste saine |
| #14 (`3a574c1`) | 0 ms | 11,8 ms | 12,7 ms | PROMOTION : la candidate respecte le seuil |

Les builds #7, #9, #11, #12 et #13, lancés avec le délai de 250 ms, aboutissent aussi à INTERRUPTION.

### Effet du cache Maven (Ch06)

| Commit | Cache | Build | Durée Maven | Durée totale du build |
|---|---|---|---|---|
| `9368fc2` | froid : dépendances téléchargées | #12 | 1 min 39 s | 182 s |
| `7452345` | chaud | #13 | 23,8 s | 142 s |

Le cache chaud réduit la phase Maven d'environ 75 s.

## Ch04 — Recette depuis Git

1. Après un build accepté et l'approbation de l'encadrant, Jenkins appelle `scripts/gitops-maj-digest.sh` avec le digest du build. Le script modifie sa copie de `deploy/recette/kustomization.yaml` et archive `target/gitops/recette.patch`; il ne pousse pas le changement.
2. Avec `RECETTE_DEPUIS_GIT=true`, Jenkins lit le digest déjà déclaré. `scripts/approbation.sh exiger` revalide ce digest contre `GET /api/approbations/{digest}`.
3. `scripts/recette-locale.sh` démarre sur le port 18080 l'image au digest déclaré dans Git, compare le digest réellement lancé au digest déclaré et approuvé, puis contrôle `/health`. Le résultat complet est dans `target/recette/resultat.txt`.
4. Pour que GitOps voie le nouveau digest, récupérer le patch archivé, l'intégrer dans un commit du dépôt surveillé, puis examiner l'application `code212-recette` et lancer une synchronisation manuelle après l'approbation. La synchronisation automatique reste désactivée pour empêcher un digest non approuvé d'être appliqué avant Jenkins.
5. Pour le retour arrière, créer un nouveau commit qui restaure le digest antérieur approuvé, ou utiliser `git revert` sur le commit de promotion. Vérifier le nouveau digest et l'approbation, puis synchroniser de nouveau.

La Kustomization du dépôt contient un digest d'amorçage nul. Remplacer cette valeur par le digest réel avant la première synchronisation; ne pas tenter de déployer la valeur d'amorçage.

## Ch05 — Version dégradée

Jenkins fournit `DELAI_CANDIDATE_MS` à `scripts/canary-comparer.sh` (250 ms par défaut dans `demo/scenario.env`). Le script démarre deux conteneurs du même digest, utilise `DELAI_MS=0` sur la stable et le délai demandé sur la candidate, puis envoie 200 requêtes à `/api/soumissions` pour chacune. La décision repose sur le p95 candidat : p95 ≤ 150 ms, la candidate respecte le seuil; p95 > 150 ms, elle est arrêtée et la stable reste disponible. Les résultats sont `target/canary/mesures-stable.csv`, `target/canary/mesures-candidate.csv` et `target/canary/decision.md`.

Les fichiers `deploy/rollout/rollout.yaml` et `analysis-template.yaml` montrent une alternative Argo Rollouts pour un cluster muni du contrôleur. L'analyse lit `/version` et vérifie le délai déclaré de la candidate. Remplacer le digest d'amorçage par un digest d'image réel avant application. Le pipeline actuel exécute la comparaison Docker locale; il ne déploie pas le Rollout.

## Ch06 — Mesures et captures

Jenkins archive les événements du run et calcule le rapport de livraison. Pour compléter le rapport, capturer après exécution :

| Nom de capture | Écran ou preuve à montrer |
|---|---|
| `01-build-pact.png` | Résultat Jenkins et rapports Maven/Pact |
| `02-image-digest.png` | Digest, SBOM et provenance archivés |
| `03-approbation.png` | Digest autorisé dans l'interface de la plateforme |
| `04-recette-gitops.png` | Référence par digest et état de santé de la recette |
| `05-canary.png` | `decision.md`, p95 et les deux CSV de latences |
| `06-mesures.png` | Rapport des mesures et événements du run |

Les captures doivent correspondre à des exécutions réelles de votre instance. Ne pas présenter les manifestes ou les exemples comme preuves d'un déploiement cluster effectué.

## Vérifications rapides

```bash
bash -n scripts/*.sh
mvn -B verify
```

Arrêter les services locaux après la démonstration :

```bash
docker compose down
```
