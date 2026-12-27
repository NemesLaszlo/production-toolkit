# Python 3.14. Copy this file and .dockerignore next to your requirements.txt, and change the line below CHANGE.
# Then: docker/build.sh, which also checks the result.

FROM python:3.14.11-slim-trixie AS build
RUN python -m venv --without-pip /venv
ENV PIP_PYTHON=/venv/bin/python PIP_NO_CACHE_DIR=1 PIP_DISABLE_PIP_VERSION_CHECK=1
# A package without a finished build for Linux needs a compiler. It stays in this stage and does not reach the server:
# RUN apt-get update && apt-get install -y --no-install-recommends build-essential
# Only the file that names the packages. As long as it stays the same, Docker takes the installed packages from its cache.
COPY requirements.txt .
# requirements.txt has to name every package with its version, also those that others need. It comes from
#   pip freeze > requirements.txt      or      uv export --no-dev --no-emit-project -o requirements.txt
# When one is missing, "pip check" says which, and the build stops. Hashes in the file (uv writes them) are checked too.
RUN pip install --no-deps -r requirements.txt && pip check
# A private index: put its password into a secret, never into ARG or ENV, which stay in the image for everybody to read.
# RUN --mount=type=secret,id=pipconf,target=/etc/pip.conf pip install --no-deps -r requirements.txt && pip check
# and build with: ./docker/build.sh IMAGE VERSION -- --secret id=pipconf,src=pip.conf

FROM python:3.14.11-slim-trixie
# Updates of the system that are newer than this base image.
RUN apt-get update && apt-get upgrade -y && rm -rf /var/lib/apt/lists/*
# The application does not need pip to run, and neither does somebody who breaks in.
RUN rm -rf /usr/local/lib/python3.14/site-packages/pip* /usr/local/bin/pip*
# What must survive an update goes to /data. A new volume takes over the owner of this folder, so the application may write.
RUN useradd --uid 10001 --user-group --no-create-home --home-dir /tmp app && install -d -o 10001 -g 10001 /data
# Unbuffered: a line of the log appears at once, and the last ones before a crash are not lost. No .pyc files: the file
# system is read-only.
ENV PATH=/venv/bin:$PATH PYTHONUNBUFFERED=1 PYTHONDONTWRITEBYTECODE=1
WORKDIR /app
COPY --from=build /venv /venv
COPY . .
# A number and not the name: Kubernetes cannot tell from a name that it is not root.
USER 10001
# Where the data goes, for code that reads this variable
ENV DATA_FOLDER=/data
EXPOSE 8080
# Asks http://127.0.0.1:8080/health, with Python because the image has no curl. Another address: change /health.
HEALTHCHECK --interval=30s --timeout=5s --start-period=60s --start-interval=2s \
    CMD ["python", "-c", "import urllib.request as r; r.urlopen('http://127.0.0.1:8080/health', timeout=4)"]
# CHANGE: main:app is the object "app" in main.py, for FastAPI, Starlette and other ASGI applications. For Flask or Django:
#   ENTRYPOINT ["gunicorn", "--bind", "0.0.0.0:8080", "main:app"]          (Django: "mysite.wsgi")
# uvicorn or gunicorn has to be in requirements.txt. In this form, with brackets, the signal to stop reaches the application.
# It then gets 8 seconds to finish open requests: Docker kills it after 10.
ENTRYPOINT ["python", "-m", "uvicorn", "main:app", "--host", "0.0.0.0", "--port", "8080", "--timeout-graceful-shutdown", "8"]

# Which version this is, and from which commit. build.sh fills them in.
ARG VERSION="" COMMIT=""
LABEL org.opencontainers.image.version="$VERSION" org.opencontainers.image.revision="$COMMIT"
