# Docker images: build one that is ready for production

A folder here holds a Dockerfile to copy into your application. Two scripts build the image and tell whether it can run the
strict way: not as root, with a read-only file system, without special rights. An image that passes runs unchanged on a
server with this toolkit, and in a Kubernetes namespace with the "restricted" standard.

| Your application | Folder | Change |
|---|---|---|
| ASP.NET Core 10 | [`dotnet/`](dotnet) | Two lines: the project, and the name of its `.dll` |
| Node.js 26 LTS | [`node/`](node) | One line: the file that starts. The application has to react to SIGTERM, the file shows how |
| Python 3.14, with FastAPI, Flask or Django | [`python/`](python) | One line: the module that starts |
| Java 25 LTS with Maven, such as Spring Boot | [`java/`](java) | Nothing for one module that builds one `.jar` |
| A static site, or a single page application such as React, Vue or Angular | [`static/`](static) | The folder of the build, and one line in `nginx.conf` for a site of single pages |

The scripts need Bash 4.4 or later. Every Linux since 2018 has it, and so has Git Bash on Windows. On macOS:
`brew install bash`.

## Three steps

**1. Copy** the files of the folder next to your project. The one that begins with a dot counts too:

```bash
cp docker/node/{Dockerfile,.dockerignore} ~/my-app/
```

Then look for `CHANGE` in the Dockerfile.

**2. Build.** This also checks the image, and changes nothing outside of this computer:

```bash
./docker/build.sh ghcr.io/me/my-app 1.2.3 --context ~/my-app
```

**3. Publish**, when nothing is left to fix. `--scan` looks for known security holes first. A version that is in the registry
already is never replaced:

```bash
docker login ghcr.io
./docker/build.sh ghcr.io/me/my-app 1.2.3 --context ~/my-app --scan --push
```

The very first version of a new name needs `--first-push` in addition: some registries, such as `ghcr.io`, answer "denied" when
a name does not exist yet, and the script cannot tell this from missing rights.

At the end it prints the digest, and the command that brings this version to a server or into a cluster.

## Check an image that exists

`check.sh` also works for images that somebody else has built:

```bash
./docker/check.sh ghcr.io/me/my-app:1.2.3
./docker/check.sh nginx/nginx-unprivileged:1.30.9-alpine --health /
```

It starts the image in containers of its own, removes them, and says `ok`, `FIX` or `LOOK` for each point, with the line that
repairs it. An application that needs a variable or its database gets them with `--env` and `--network`. All options:
`./docker/check.sh --help`.

## What it checks, and why

| Point | Why |
|---|---|
| The tag names a version | With `latest`, nobody can tell what runs, and there is no way back |
| Its user is a number other than 0 | Root in a container is root on the server as soon as there is a way out. Kubernetes cannot tell from a name that it is not root |
| It starts with a read-only file system | Nobody can change the program or leave one behind |
| It starts without special rights | An application behind a proxy needs none of the rights of root |
| One address answers | The installer, Docker and Kubernetes ask it whether the application works |
| It has a `HEALTHCHECK` | An update waits until the new version is healthy, and brings the old one back when it is not |
| Its user may write to `/data` | What must survive an update goes there. Everything else in a container is lost at every stop |
| It writes its log to its output | The journal or Kubernetes keeps it. A file in the container is lost |
| It ends when it is asked to | Otherwise every stop takes 10 seconds and cuts off open requests |
| No secrets in variables or build arguments | Everybody who can download the image can read them |
| Its size | Every server has to download it |

An application that accepts only certain host names, with `AllowedHosts` or `ALLOWED_HOSTS`, has to accept `localhost` too:
the `HEALTHCHECK` calls it by this name or as `127.0.0.1`.

## Versions of the base images

They are fixed, down to the last number, so that nobody gets another version of the language by surprise. The updates of the
system are installed on top, at every build that does not come from the cache. So two builds of the same code are not the same
image: build once, and bring this one image to every server. Let Dependabot or Renovate propose new versions in your
repository, with the ecosystem `docker`. Dependabot only compares versions with the same words behind them: `1.30.9-alpine` gets
`1.30.10-alpine`, but `1.30.9-alpine3.24` gets nothing any more as soon as the image moves to Alpine 3.25. So the tags here name no
number of the system.

The tag of Maven also names a version of Java. Dependabot proposed one with Java 26, while the image that runs the application had 25, and
a program built with 26 does not start there. Let it ignore `maven`, as `.github/dependabot.yml` does here, and change both `FROM` lines together.

`tests/docker-images.sh` builds each Dockerfile with a small application, checks it, writes data and stops it.
