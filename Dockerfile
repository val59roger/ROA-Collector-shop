# Une seule Dockerfile pour les 6 services :
# docker build --build-arg SERVICE=Article -t roa-article .

# ---------- 1. Build ----------
FROM eclipse-temurin:21-jdk-alpine AS build
ARG SERVICE
WORKDIR /workspace

COPY . .

# Construit uniquement le service demandé (et ses modules parents)
RUN ./mvnw -B -ntp -pl "${SERVICE}" -am -DskipTests package

# ---------- 2. Runtime ----------
FROM eclipse-temurin:21-jre-alpine AS runtime
ARG SERVICE

# Mise à jour des paquets système + utilisateur sans privilèges
RUN apk upgrade --no-cache \
    && addgroup -S app \
    && adduser -S app -G app

WORKDIR /app

# Le jar exécutable (le .jar.original n'est pas copié)
COPY --from=build /workspace/${SERVICE}/target/*.jar /app/app.jar

USER app

ENTRYPOINT ["java", "-jar", "/app/app.jar"]