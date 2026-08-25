# syntax=docker/dockerfile:1
# Baut identisch mit Podman und Docker:
#   podman build -t kanban:dev .
#   docker build -t kanban:dev .

# ---------- Stage 1: Build ----------
FROM eclipse-temurin:25-jdk AS build
WORKDIR /build

# Wrapper und POM zuerst: solange sich pom.xml nicht aendert, bleibt der
# Dependency-Download im Cache und wird nicht bei jeder Codeaenderung wiederholt.
COPY .mvn/ .mvn/
COPY mvnw pom.xml ./
RUN chmod +x mvnw && ./mvnw -B -q dependency:go-offline

COPY src/ src/
# Tests laufen in der CI als eigener Schritt, nicht hier drin.
RUN ./mvnw -B -q clean package -DskipTests

# Layered Jar aufsplitten. Ergibt vier Verzeichnisse, die sich im Runtime-Image
# zu /app/app.jar + /app/lib/ ueberlagern.
RUN cp target/*.jar app.jar && \
    java -Djarmode=tools -jar app.jar extract --layers --destination extracted

# ---------- Stage 2: Runtime ----------
FROM eclipse-temurin:25-jre
WORKDIR /app

# curl nur fuer den HEALTHCHECK (das JRE-Image bringt weder curl noch wget mit).
RUN apt-get update \
 && apt-get install -y --no-install-recommends curl \
 && rm -rf /var/lib/apt/lists/* \
 && groupadd -r spring && useradd -r -g spring -u 1001 spring

# Reihenfolge nach Aenderungshaeufigkeit: selten zuerst, haeufig zuletzt.
# Ein Codechange invalidiert so nur den letzten, kleinsten Layer.
COPY --from=build --chown=spring:spring /build/extracted/dependencies/ ./
COPY --from=build --chown=spring:spring /build/extracted/spring-boot-loader/ ./
COPY --from=build --chown=spring:spring /build/extracted/snapshot-dependencies/ ./
COPY --from=build --chown=spring:spring /build/extracted/application/ ./

USER spring
EXPOSE 8080

HEALTHCHECK --interval=15s --timeout=5s --start-period=40s --retries=5 \
    CMD curl -fsS http://localhost:8080/actuator/health || exit 1

# MaxRAMPercentage statt fixem -Xmx: die JVM richtet sich nach dem Container-Limit.
ENTRYPOINT ["java", "-XX:MaxRAMPercentage=75.0", "-jar", "app.jar"]
