#!/bin/sh
# Installs what the tests need on a Debian or a Red Hat family image.
set -e
if command -v apt-get > /dev/null; then
    export DEBIAN_FRONTEND=noninteractive
    apt-get update -q
    # Debian and Ubuntu name the Compose plugin differently.
    compose=docker-compose-v2
    apt-cache show "$compose" > /dev/null 2>&1 || compose=docker-compose
    apt-get install -yq --no-install-recommends systemd systemd-sysv dbus curl ca-certificates python3 iptables docker.io docker-cli "$compose" ||
        apt-get install -yq --no-install-recommends systemd systemd-sysv dbus curl ca-certificates python3 iptables docker.io "$compose"
    rm -rf /var/lib/apt/lists/*
else
    dnf install -yq systemd python3 util-linux procps-ng findutils iptables-nft dnf-plugins-core shadow-utils
    dnf config-manager --add-repo https://download.docker.com/linux/rhel/docker-ce.repo
    dnf install -yq docker-ce docker-ce-cli containerd.io docker-compose-plugin
    dnf clean all
fi
systemctl enable docker
systemctl mask systemd-resolved systemd-networkd-wait-online NetworkManager-wait-online getty.target console-getty 2> /dev/null || true
