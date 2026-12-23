# Pipeline CI/CD (GitHub Actions)

Les workflows sont dans `.github/workflows/`.

## Déclenchement
Seul `ci.yml` écoute les événements. Les 4 autres workflows sont appelés par lui.

- `push` sur `main`
- `pull_request` vers `main`
- lancement manuel (`workflow_dispatch`)

Un push sur une autre branche sans Pull Request ne déclenche rien.
Une nouvelle exécution sur la même branche annule la précédente (`concurrency`).

## Enchaînement

```
preparation ──> quality (tests JUnit + Sonar) ──> audit ──┐
                                                          ├──> docker
security (en parallèle, dès le départ) ───────────────────┘
```

Si un job échoue, ceux qui en dépendent ne se lancent pas.

## Projet Maven
Le `pom.xml` racine est le parent des 6 services. Un seul `./mvnw verify` à la
racine construit et teste tout. Java 21 (Temurin), cache Maven activé.

## 1. Source & Preparation (`ci.yml`)
Checkout, Java 21, affichage des versions, puis `./mvnw -DskipTests package`
pour vérifier que les 6 services compilent.

## 2. Security (`security.yml`), 4 jobs en parallèle

| Job | Rôle | Bloquant |
|---|---|---|
| Gitleaks | Cherche des secrets, avec l'historique Git complet | Oui |
| CodeQL | Analyse statique du code Java, résultats dans l'onglet Security | Le job n'échoue pas sur une simple alerte |
| Trivy | Scan des fichiers du dépôt (détail ci-dessous) | Oui |
| Zizmor | Audite la sécurité des workflows eux-mêmes | Oui |

Étapes Trivy :
1. Rapport JSON complet, non bloquant, conservé 30 jours
2. Échec sur les vulnérabilités HIGH/CRITICAL corrigeables
3. Échec dès MEDIUM (dépendances du `pom.xml`, secrets, mauvaises
   configurations, licences)

## 3. Quality (`quality.yml`)
Un seul job, en deux temps :
1. **Tests JUnit** : `./mvnw verify` lance les tests des 6 services (Surefire)
   et JaCoCo mesure la couverture. Les rapports de tests sont conservés 7 jours.
2. **SonarQube Cloud** : seulement sur `main` ou sur une PR venant du même
   dépôt (pas les forks). Il réutilise les classes et rapports déjà générés,
   puis attend le Quality Gate (5 minutes maximum). **Bloquant** : un scan en
   échec ou un Quality Gate non respecté fait échouer le job.

Les classes `*Application.java` (méthode `main`) sont exclues du calcul de
couverture.

Les résultats d'une PR apparaissent dans l'onglet *Pull Requests* de SonarQube
Cloud. La vue `main` ne change qu'après le merge.

## 4. Audit (`audit.yml`)
- **Dependency Review** : seulement sur PR, échec si la PR ajoute une dépendance
  vulnérable HIGH ou plus. Nécessite le *Dependency graph* activé sur le dépôt.

Maven n'a pas d'équivalent à `npm audit` : l'audit des dépendances existantes est
fait par Trivy dans `security.yml`.

Hors PR, ce workflow est ignoré (skipped). Le job `docker` accepte un job
ignoré mais refuse tout échec.

## 5. Docker (`docker.yml`)
Attend `security`, `quality` et `audit`. Une image par service, construites
en parallèle (`matrix`, `fail-fast: false`). La matrix associe chaque service à
son port (le même que son `server.port`). Pour chaque service :

1. Calcul du nom de l'image : `<utilisateur>/roa-<service>`
2. Construction de l'image, gardée sur le runner (tags `latest` et SHA du commit)
3. **Smoke test** : lancement du conteneur sur son port, puis appel de
   `/actuator/health` jusqu'à obtenir `"status":"UP"` (environ 60 secondes
   maximum), et vérification que le conteneur tourne toujours
4. Affichage des logs du conteneur (même en cas d'échec) et nettoyage
5. Scan Trivy de l'image : échec sur HIGH/CRITICAL corrigeables
6. Connexion à Docker Hub, **seulement sur `main`**
7. Publication des deux tags, **seulement sur `main`**

Sur une PR, les images sont construites, testées et scannées mais pas publiées.
Un service qui plante au démarrage, ou dont la santé n'est pas `UP`, fait
échouer son job. Aucun déploiement n'est effectué.

Quand tu ajoutes un service : nouveau module dans le `pom.xml` racine, nouvelle
entrée (service + port) dans la matrix de `docker.yml`, et dépendance Actuator
dans son `pom.xml`.

## Secrets et variables (Settings → Secrets and variables → Actions)

| Nom | Type | Utilisation |
|---|---|---|
| `SONAR_TOKEN` | Secret | Scan SonarQube Cloud |
| `DOCKERHUB_TOKEN` | Secret | Connexion Docker Hub (droit Read & Write) |
| `DOCKERHUB_USERNAME` | Variable | Identifiant Docker Hub |
| `GITHUB_TOKEN` | Automatique | Gitleaks, Zizmor |

Les workflows appelés ne reçoivent pas les secrets automatiquement : `ci.yml`
les transmet explicitement avec `secrets:`.

## Configuration SonarQube Cloud
- Projet : `val59roger_ROA-Collector-shop` (clé définie dans le `pom.xml` racine)
- *Automatic Analysis* désactivée dans SonarQube Cloud, sinon elle entre en
  conflit avec le scan de la pipeline

## Protection de la branche `main`
Un ruleset (*Settings → Rules → Rulesets*) cible la branche par défaut :
- une Pull Request est obligatoire, pas de push direct sur `main`
- les contrôles de la pipeline doivent réussir avant de pouvoir fusionner :
  `Source & Preparation`, `Quality Analysis`, les 4 jobs `Security Analysis`,
  `Dependency Audit` et les 6 jobs `Docker Build & Scan`

Workflow de travail : branche → push → PR → pipeline verte → merge → la
pipeline tourne sur `main` et publie les images.

## Lancer les mêmes contrôles en local
```bash
./mvnw -B verify          # build + tests JUnit + couverture JaCoCo
```
Rapports : `<service>/target/surefire-reports/` (tests) et
`<service>/target/site/jacoco/jacoco.xml` (couverture).

## En cas d'échec
| Job rouge | Où regarder |
|---|---|
| Source & Preparation | Erreur de compilation Maven dans les logs |
| JUnit Tests | Rapport `junit-reports` (artefact du run) |
| SonarQube Cloud | Ligne `ERROR` du scan, ou Quality Gate dans SonarQube Cloud |
| Trivy / Dependency Review | Tableau : paquet, CVE, version corrigée |
| Docker - `<service>` | Étape en échec : build, smoke test (logs du conteneur), scan Trivy ou publication |