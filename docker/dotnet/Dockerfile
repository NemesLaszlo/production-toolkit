# syntax=docker/dockerfile:1.29
# ASP.NET Core 10. Copy this file and .dockerignore into the folder of your solution, or of the project when there is no
# solution, and change the two lines below CHANGE. Then: docker/build.sh, which also checks the result.

FROM mcr.microsoft.com/dotnet/sdk:10.0.405-noble AS build
# CHANGE: the project that starts, as seen from this folder, for example src/MyApp/MyApp.csproj
ARG PROJECT=MyApp.csproj
WORKDIR /src

# Only the files that name the packages. As long as they stay the same, Docker takes the restored packages from its cache.
COPY --parents **/*.csproj **/packages.lock.json **/Directory.*.props **/global.json **/[Nn]u[Gg]et.[Cc]onfig ./
# With a packages.lock.json, a package that differs from it stops the build. Without one, this option does nothing.
RUN dotnet restore "$PROJECT" --locked-mode
# A private feed: put its password into a secret, never into ARG or ENV, which stay in the image for everybody to read.
# RUN --mount=type=secret,id=nugetconfig,target=/root/.nuget/NuGet/NuGet.Config dotnet restore "$PROJECT" --locked-mode
# and build with: ./docker/build.sh IMAGE VERSION -- --secret id=nugetconfig,src=nuget.private.config

COPY . .
RUN dotnet publish "$PROJECT" --no-restore --configuration Release --output /app -p:UseAppHost=false

# The image that runs has neither the SDK nor the source code.
FROM mcr.microsoft.com/dotnet/aspnet:10.0.16-noble
# Updates of the system that are newer than this base image.
RUN apt-get update && apt-get upgrade -y && rm -rf /var/lib/apt/lists/*
# What must survive an update goes to /data. A new volume takes over the owner of this folder, so the application may write.
# Keep the keys of ASP.NET Core there too, or every update signs all users out:
#   builder.Services.AddDataProtection().PersistKeysToFileSystem(new DirectoryInfo("/data/keys"));
RUN install -d -o 1654 -g 1654 /data
WORKDIR /app
COPY --from=build /app .
# The user "app" of this image, as a number: Kubernetes cannot tell from a name that it is not root.
USER 1654
# ASP.NET Core in this image listens on 8080 already (ASPNETCORE_HTTP_PORTS).
# Where the data goes, for code that reads this variable
ENV DATA_FOLDER=/data
EXPOSE 8080
# Asks http://127.0.0.1:8080/health, with Bash because the image has no curl. Another address: change /health.
# In the application: builder.Services.AddHealthChecks(); app.MapHealthChecks("/health");
HEALTHCHECK --interval=30s --timeout=5s --start-period=60s --start-interval=2s \
    CMD ["bash", "-c", "exec 3<>/dev/tcp/127.0.0.1/8080 && printf 'GET /health HTTP/1.0\\r\\nHost: localhost\\r\\n\\r\\n' >&3 && read -r _ code _ <&3 && [ \"$code\" = 200 ]"]
# CHANGE: the name of the project with .dll. In this form, with brackets, the signal to stop reaches the application.
ENTRYPOINT ["dotnet", "MyApp.dll"]

# Which version this is, and from which commit. build.sh fills them in.
ARG VERSION="" COMMIT=""
LABEL org.opencontainers.image.version="$VERSION" org.opencontainers.image.revision="$COMMIT"
