# Everything that docker/check.sh has to find. Do not copy this one: docker/ has the right ones.
FROM busybox:1.38.0
ARG NPM_TOKEN
RUN echo "packages would come here"
ENV DATABASE_PASSWORD=secret-value
EXPOSE 8080
ENTRYPOINT mkdir -p /var/cache/app && echo ok > /var/cache/app/health.txt && httpd -f -p 8080 -h /var/cache/app; echo ended
