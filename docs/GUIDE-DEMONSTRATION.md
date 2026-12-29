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

Le fichier `VERSION` identifie la version livrée et `demo/scenario.env` sélectionne les comportements à illustrer. Pour chaque étape, créer un commit distinct : l'identifiant SHA devient le lien entre la soumission, Jenkins et les événements de livraison.

1. **V1 — livraison saine.** Garder les paramètres de scénario standards. Lancer « Build with Parameters », confirmer les tests et le contrat, puis soumettre le SHA sur la plateforme. Jenkins attend l'approbation du digest; une fois approuvé, le pipeline poursuit la recette.
2. **V2 — contrat incompatible.** Définir `CONTRAT_SANS_COMMIT=true` dans le scénario ou le paramètre Jenkins. Le test fournisseur échoue parce que le champ `commit` attendu manque; la promotion doit être bloquée. Remettre la valeur à `false` dans le commit suivant.
3. **V3 — candidat d'image.** Fournir un `IMAGE_CANDIDATE` pour illustrer le contrôle de provenance et de digest. Une image dont le digest n'est pas celui du build attesté doit être refusée par `verifier-digest.sh`.

Les scénarios sont versionnés : le commit qui change le scénario est lui-même le SHA suivi par la plateforme. Un paramètre Jenkins renseigné prévaut sur `demo/scenario.env`.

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
