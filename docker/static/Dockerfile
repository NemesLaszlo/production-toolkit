# A static site, or a single page application (React, Vue, Angular), served by nginx. Copy this file, nginx.conf and
# .dockerignore next to your package.json, and look at the line below CHANGE, and at the one in nginx.conf.
# Then: docker/build.sh, which also checks the result.
#
# A site that needs no build: delete the first stage, and write "COPY public/ /usr/share/nginx/html/" in the second one.

FROM node:26.15.1-trixie-slim AS build
WORKDIR /src
# Only the files that name the packages. As long as they stay the same, Docker takes the installed packages from its cache.
COPY package.json package-lock.json ./
RUN npm ci
# A private registry: put its password into a secret, never into ARG or ENV, which stay in the image for everybody to read.
# RUN --mount=type=secret,id=npmrc,target=/root/.npmrc npm ci
# and build with: ./docker/build.sh IMAGE VERSION -- --secret id=npmrc,src=.npmrc
COPY . .
RUN npm run build

# This nginx, from the makers of nginx, runs as the user 101, listens on 8080 and keeps its temporary files in /tmp. Everything that the build wrote
# is public: a key for an API in a JavaScript file is one that everybody has.
FROM nginx/nginx-unprivileged:1.30.9-alpine
# Updates of the system that are newer than this base image. Only root may install them.
USER root
RUN apk upgrade --no-cache
COPY nginx.conf /etc/nginx/conf.d/default.conf
# CHANGE: the folder that "npm run build" writes. Vite: dist, Create React App: build, Angular: dist/my-app/browser
COPY --from=build /src/dist/ /usr/share/nginx/html/
# The user of this image, as a number: Kubernetes cannot tell from a name that it is not root.
USER 101
EXPOSE 8080
# /health comes from nginx.conf.
HEALTHCHECK --interval=30s --timeout=5s --start-period=10s --start-interval=1s \
    CMD ["wget", "-q", "-O", "/dev/null", "http://127.0.0.1:8080/health"]

# Which version this is, and from which commit. build.sh fills them in.
ARG VERSION="" COMMIT=""
LABEL org.opencontainers.image.version="$VERSION" org.opencontainers.image.revision="$COMMIT"
