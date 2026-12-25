# A small Linux machine for the tests: systemd as process 1, and a Docker engine of its own.
ARG BASE=ubuntu:24.04
FROM ${BASE}
COPY setup.sh /setup.sh
RUN sh /setup.sh && rm /setup.sh
ENV container=docker
STOPSIGNAL SIGRTMIN+3
# Docker cannot stack its layers on those of this container.
VOLUME /var/lib/docker /var/lib/containerd
CMD ["/sbin/init"]
