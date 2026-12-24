# Docker

## Principe
Un seul `Dockerfile`, à la racine, sert aux 6 services (Article, Commande,
Dashboard, Message, Moderation, Notification). Le service à construire est
choisi avec l'argument `SERVICE` : chaque service a sa propre image.

Il fonctionne en deux étapes (multi-stage) :
1. **build** (`eclipse-temurin:21-jdk-alpine`) : compile uniquement le service
   demandé avec Maven (`-pl <service> -am`), sans lancer les tests
2. **runtime** (`eclipse-temurin:21-jre-alpine`) : ne contient que le jar
   et un JRE, sans Maven, sans code source, sans JDK

| Instruction | Rôle |
|---|---|
| `ARG SERVICE` | Nom du dossier du service à construire (à déclarer dans chaque étape) |
| `COPY . .` | Copie le dépôt dans l'étape de build (voir `.dockerignore`) |
| `RUN ./mvnw -pl "${SERVICE}" -am -DskipTests package` | Construit le jar du service et de ses modules parents |
| `RUN apk upgrade --no-cache` | Met à jour les paquets système (corrige les failles signalées par Trivy) |
| `addgroup` / `adduser` + `USER app` | Le conteneur tourne sans droits root |
| `COPY --from=build .../target/*.jar` | Récupère le jar exécutable (pas le `.jar.original`) |
| (pas d'`EXPOSE`) | Le port est propre à chaque service, voir le tableau des ports |
| `ENTRYPOINT ["java", "-jar", "/app/app.jar"]` | Lance l'application |

`.dockerignore` exclut `target`, `.git`, `.github`, les fichiers d'IDE et les
rapports du contexte de build.

## Ports des services

Chaque service définit son port dans `src/main/resources/application.properties`
(`server.port`). Il faut mapper ce même port au lancement du conteneur.

| Service | Port | Image |
|---|---|---|
| Article | 8081 | `roa-article` |
| Commande | 8082 | `roa-commande` |
| Dashboard | 8083 | `roa-dashboard` |
| Message | 8084 | `roa-message` |
| Moderation | 8085 | `roa-moderation` |
| Notification | 8086 | `roa-notification` |

Les ports 8080 (Keycloak) et 9092 (Kafka) restent libres pour les futurs composants.

## Point de santé
Chaque service embarque Spring Actuator. Seul `/actuator/health` est exposé :

```bash
curl http://localhost:8081/actuator/health
# {"status":"UP"}
```

La pipeline utilise ce point pour vérifier que chaque conteneur démarre.

## Commandes (à lancer à la racine du projet)

Exemple avec le service Article (adapte le nom et le port, voir le tableau).

| Commande | Action |
|---|---|
| `docker build --pull --build-arg SERVICE=Article -t roa-article .` | Construit l'image |
| `docker images` | Liste les images locales |
| `docker run -d -p 8081:8081 --name roa-article-container roa-article` | Crée et démarre le conteneur en arrière-plan |
| `docker ps -a` | Liste les conteneurs et leur état |
| `docker logs roa-article-container` | Affiche les logs |
| `docker exec -it roa-article-container sh` | Ouvre un terminal dans le conteneur |
| `docker stop roa-article-container` | Arrête le conteneur |
| `docker start roa-article-container` | Redémarre un conteneur arrêté |
| `docker rm roa-article-container` | Supprime le conteneur arrêté |
| `docker rmi roa-article` | Supprime l'image |

### Construire les 6 images d'un coup

PowerShell (Windows) :
```powershell
foreach ($s in "Article","Commande","Dashboard","Message","Moderation","Notification") {
  docker build --pull --build-arg SERVICE=$s -t "roa-$($s.ToLower())" .
}
```

Bash (Linux, macOS, Git Bash) :
```bash
for s in Article Commande Dashboard Message Moderation Notification; do
  docker build --pull --build-arg SERVICE=$s -t "roa-$(echo $s | tr '[:upper:]' '[:lower:]')" .
done
```

### Lancer et vérifier les 6 conteneurs (PowerShell)
```powershell
$ports = @{ Article=8081; Commande=8082; Dashboard=8083; Message=8084; Moderation=8085; Notification=8086 }
foreach ($s in $ports.Keys) {
  $n = $s.ToLower()
  docker run -d -p "$($ports[$s]):$($ports[$s])" --name "roa-$n-container" "roa-$n"
}
# après ~15 secondes
foreach ($p in 8081..8086) { curl.exe -s http://localhost:$p/actuator/health; "" }
# nettoyage
foreach ($s in $ports.Keys) { docker rm -f "roa-$($s.ToLower())-container" }
```

## Communication entre services
Dans Docker, `localhost` désigne le conteneur lui-même, pas le service voisin.
Les adresses entre services doivent donc être configurables par variable
d'environnement (par exemple `CATALOG_SERVICE_URL`) et pointer vers le nom du
service dans un `docker-compose.yml`.

## Après une modification du code
```bash
docker stop roa-article-container
docker rm roa-article-container
docker build --pull --build-arg SERVICE=Article -t roa-article .
docker run -d -p 8081:8081 --name roa-article-container roa-article
```

## Vérifier les failles comme la pipeline
```bash
docker run --rm --entrypoint apk roa-article list --installed busybox
```

## Images publiées (Docker Hub)
La pipeline publie une image par service, uniquement depuis la branche `main` :

```bash
docker pull <utilisateur>/roa-article:latest
docker pull <utilisateur>/roa-article:<sha-du-commit>
```

Le tag `latest` suit `main`. Le tag avec le SHA permet de retrouver la version
exacte d'un commit.

## Si la pipeline échoue sur un service
- **Smoke test** : les logs du conteneur sont affichés dans l'étape
  « Logs et nettoyage ». Causes fréquentes : port de la matrix différent du
  `server.port`, dépendance Actuator manquante, erreur au démarrage de Spring.
- **Trivy** : lis le tableau (paquet, CVE, version installée, version corrigée),
  reconstruis avec `--pull`. En dernier recours, un CVE sans correctif
  applicable peut être justifié dans un fichier `.trivyignore`, avec un
  commentaire qui explique l'exception.