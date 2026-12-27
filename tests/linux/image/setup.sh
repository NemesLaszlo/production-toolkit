#!/bin/sh
# Installs what the tests need on a Debian or a Red Hat family image.
set -e
if command -v apt-get > /dev/null; then
    export DEBIAN_FRONTEND=noninteractive
    apt-get update -q
    # Debian and Ubuntu name the Compose plugin differently.
    compose=docker-compose-v2
    apt-cache show "$compose" > /dev/null 2>&1 || compose=docker-compose
    apt-get install -yq --no-install-recommends systemd systemd-sysv dbus curl ca-certificates python3 iptables iproute2 nginx apache2 openssl openssh-server docker.io docker-cli "$compose" ||
        apt-get install -yq --no-install-recommends systemd systemd-sysv dbus curl ca-certificates python3 iptables iproute2 nginx apache2 openssl openssh-server docker.io "$compose"
    rm -rf /var/lib/apt/lists/*
else
    dnf install -yq systemd python3 iproute util-linux procps-ng findutils iptables-nft nginx httpd mod_ssl openssl openssh-server dnf-automatic dnf-plugins-core shadow-utils
    dnf config-manager --add-repo https://download.docker.com/linux/rhel/docker-ce.repo
    dnf install -yq docker-ce docker-ce-cli containerd.io docker-compose-plugin
    dnf clean all
fi
systemctl enable docker
systemctl disable ssh.socket ssh sshd 2> /dev/null || true # one test starts it
systemctl disable nginx # one test starts it, and another one Apache
if command -v apt-get > /dev/null; then systemctl disable apache2; else systemctl disable httpd; fi
systemctl mask systemd-resolved systemd-networkd-wait-online NetworkManager-wait-online getty.target console-getty 2> /dev/null || true
