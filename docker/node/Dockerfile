# Node.js 26, the current LTS. Copy this file and .dockerignore next to your package.json, and change the line below
# CHANGE. Then: docker/build.sh, which also checks the result.
#
# As the first process of a container, Node.js does not end on SIGTERM by itself. Your application needs these lines, or
# every stop takes until Docker or Kubernetes kills it:
#   process.on('SIGTERM', () => server.close(() => process.exit(0)));

FROM node:26.15.1-trixie-slim AS build
WORKDIR /app
# Only the files that name the packages. As long as they stay the same, Docker takes the installed packages from its cache.
COPY package.json package-lock.json ./
# "npm ci" installs exactly what package-lock.json says, and fails when it does not fit to package.json.
RUN npm ci
# A private registry: put its password into a secret, never into ARG or ENV, which stay in the image for everybody to read.
# RUN --mount=type=secret,id=npmrc,target=/root/.npmrc npm ci
# and build with: ./docker/build.sh IMAGE VERSION -- --secret id=npmrc,src=.npmrc
COPY . .
# Runs the script "build" of package.json when there is one, for example TypeScript. Then the tools for it go.
RUN npm run build --if-present && npm prune --omit=dev

FROM node:26.15.1-trixie-slim
# Updates of the system that are newer than this base image.
RUN apt-get update && apt-get upgrade -y && rm -rf /var/lib/apt/lists/*
# The application does not need npm to run, and most findings of a scanner in this image are in the packages of npm.
RUN rm -rf /usr/local/lib/node_modules /usr/local/bin/npm /usr/local/bin/npx /usr/local/bin/corepack /opt/yarn-* \
    /usr/local/bin/yarn /usr/local/bin/yarnpkg && install -d -o 1000 -g 1000 /data
# For code that reads them. With HOST=127.0.0.1, nobody outside of the container could reach the application.
ENV NODE_ENV=production HOST=0.0.0.0 PORT=8080 DATA_FOLDER=/data
WORKDIR /app
# The files belong to root, so the application cannot change itself. What must survive an update goes to /data. A new volume
# takes over the owner of that folder, so the application may write.
COPY --from=build /app .
# The user "node" of this image, as a number: Kubernetes cannot tell from a name that it is not root.
USER 1000
EXPOSE 8080
# Asks http://127.0.0.1:8080/health, with Node.js because the image has no curl. Another address: change /health.
HEALTHCHECK --interval=30s --timeout=5s --start-period=60s --start-interval=2s \
    CMD ["node", "-e", "fetch('http://127.0.0.1:8080/health').then(r => process.exit(r.ok ? 0 : 1), () => process.exit(1))"]
# CHANGE: the file that starts, for example dist/server.js. Not "npm start": npm would stand between Docker and the
# application, and the signal to stop would not arrive. The application has to listen on 0.0.0.0, not on localhost.
ENTRYPOINT ["node", "server.js"]

# Which version this is, and from which commit. build.sh fills them in.
ARG VERSION="" COMMIT=""
LABEL org.opencontainers.image.version="$VERSION" org.opencontainers.image.revision="$COMMIT"
