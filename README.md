# plateforme-code212

Plateforme de suivi des versions soumises au Centre Code 212. Chaque soumission indique un projet et
le SHA exact d'un commit ; Jenkins relie ce commit au résultat des tests, à l'image déployée (par son
digest) et au Product Label.

Routes : `/` (présentation publique), `/health`, `/version`, `/api/soumissions`, `/api/evenements(.csv)`,
`/api/metriques`, `/auth/…`, et les routes du TP `/materiels`, `/reservations`.

## Site et comptes

| Page | Accès |
|---|---|
| `/` présentation, `/connexion.html` (se connecter ou s'inscrire, Google) | public |
| `/accueil.html`, `/versions.html`, `/version.html?id=…`, `/mesures.html` | connecté |
| `/encadrant.html` (autoriser une image, attribuer le label) | encadrant |

Trois acteurs, chacun avec sa propre preuve. Aucune preuve n'en remplace une autre :

| Acteur | Preuve | Actions permises |
|---|---|---|
| Équipe | session d'un compte `@uca.ac.ma` | déposer une version (SHA complet) |
| Jenkins | en-tête `X-Cle-Api` = `CLE_API_JENKINS` | publier le build, l'image attestée, la recette |
| Encadrant (aussi validateur) | session d'un compte `@uca.ma` | autoriser l'image attestée, attribuer le Product Label |

Sans preuve : 401. Avec une preuve qui n'a pas ce droit (une équipe qui autorise, la clé de Jenkins
qui labellise, une session qui publie un build) : 403 ou 401. Sans `CLE_API_JENKINS` configurée,
aucun résultat de Jenkins n'est accepté (503). Les lectures de l'API restent ouvertes (barrière de
recette, canary). Chaque événement garde son acteur : adresse de l'équipe ou de l'encadrant, ou
`jenkins` (migration V4).

Le rôle vient du domaine de l'adresse : personne ne le choisit. La plateforme n'envoie pas de
courriel de vérification, donc un compte encadrant avec mot de passe n'est accepté que pour une
adresse déclarée par le labo (`ENCADRANTS`). Avec Google, l'adresse est vérifiée par Google ; si
`ENCADRANTS` est renseignée, elle s'applique aussi. Les mots de passe sont stockés en empreinte
PBKDF2 salée (table `utilisateur`, migration V3), la session est un cookie `HttpOnly` de 8 h, cinq
échecs en dix minutes bloquent une adresse.

Règles métier vérifiées par `ServiceSoumissions`, testées dans `ServiceSoumissionsTest` :

- une révision (SHA complet de 40 caractères) et un numéro de version ne sont soumis qu'une fois par projet ;
- un build ne concerne que le SHA soumis, et un numéro de build n'appartient qu'à une révision ;
- l'encadrant n'autorise que l'image attestée par Jenkins pour ce build (étape 03), et un digest
  n'est autorisé que pour une seule version ;
- la recette compare le digest lancé au digest autorisé ; le label n'est attribué qu'à une version
  READY, une seule fois.

Configuration dans `.env`, jamais commité (voir `.env.exemple`) :

- `CLE_API_JENKINS` : clé de Jenkins. La même valeur est enregistrée dans Jenkins comme credential
  « Secret text » `code212-plateforme` ; le Jenkinsfile la passe à `scripts/plateforme.sh`
  (fonction `avecCleApi`), masquée dans les journaux. **Clé de Jenkins** : générer une valeur aléatoire,
  l'écrire dans `.env`, puis créer dans Jenkins le credential « Secret text » `code212-plateforme`
  avec la même valeur.
- `ENCADRANTS` : adresses `@uca.ma` autorisées à créer un compte encadrant avec un mot de passe,
  séparées par des virgules.
- `GOOGLE_CLIENT_ID` / `GOOGLE_CLIENT_SECRET` : bouton « Continuer avec Google » (ID client OAuth
  « Application Web », redirection `http://localhost:8090/auth/google/retour`). Le compte est créé à la
  première connexion avec le rôle de son domaine. Sans ces valeurs, le bouton l'indique.
