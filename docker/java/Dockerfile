# Java 25 LTS, built with Maven, for example Spring Boot. Copy this file and .dockerignore next to your pom.xml. With one
# module that builds one .jar that runs on its own, nothing has to change. Otherwise, see CHANGE.
# Then: docker/build.sh, which also checks the result.

FROM maven:3.10.3-eclipse-temurin-25-noble AS build
WORKDIR /src
# Only the file that names the packages. As long as it stays the same, Docker takes the downloaded packages from its cache.
# With several modules, copy the pom.xml of each one: COPY api/pom.xml api/
COPY pom.xml .
RUN mvn --batch-mode --no-transfer-progress dependency:go-offline
# A private repository: put its password into a secret, never into ARG or ENV, which stay in the image for everybody to read.
# RUN --mount=type=secret,id=maven,target=/root/.m2/settings.xml mvn --batch-mode dependency:go-offline
# and build with: ./docker/build.sh IMAGE VERSION -- --secret id=maven,src=settings.xml
COPY . .
# The tests belong in the pipeline, before this.
RUN mvn --batch-mode --no-transfer-progress package -DskipTests

# The image that runs has neither the compiler nor the source code.
FROM eclipse-temurin:25.0.5.1_2-jre-noble
# Updates of the system that are newer than this base image.
RUN apt-get update && apt-get upgrade -y && rm -rf /var/lib/apt/lists/*
# What must survive an update goes to /data. A new volume takes over the owner of this folder, so the application may write.
RUN useradd --uid 10001 --user-group --no-create-home --home-dir /tmp app && install -d -o 10001 -g 10001 /data
WORKDIR /app
# CHANGE when target/ has more than one .jar, or belongs to a module: /src/api/target/api.jar
COPY --from=build /src/target/*.jar app.jar
# A number and not the name: Kubernetes cannot tell from a name that it is not root.
USER 10001
# For code that reads them. With HOST=127.0.0.1, nobody outside of the container could reach the application.
ENV HOST=0.0.0.0 DATA_FOLDER=/data
# Spring Boot listens on 8080 already.
EXPOSE 8080
# Asks http://127.0.0.1:8080/health, with Bash because the image has no curl. Another address: change /health. In Spring
# Boot with Actuator it is /actuator/health.
HEALTHCHECK --interval=30s --timeout=5s --start-period=90s --start-interval=2s \
    CMD ["bash", "-c", "exec 3<>/dev/tcp/127.0.0.1/8080 && printf 'GET /health HTTP/1.0\\r\\nHost: localhost\\r\\n\\r\\n' >&3 && read -r _ code _ <&3 && [ \"$code\" = 200 ]"]
# In this form, with brackets, the signal to stop reaches the application. Java takes a quarter of the memory limit for its
# heap if nobody says more. The 25 % that stay are for threads and buffers.
ENTRYPOINT ["java", "-XX:MaxRAMPercentage=75", "-jar", "app.jar"]

# Which version this is, and from which commit. build.sh fills them in.
ARG VERSION="" COMMIT=""
LABEL org.opencontainers.image.version="$VERSION" org.opencontainers.image.revision="$COMMIT"
