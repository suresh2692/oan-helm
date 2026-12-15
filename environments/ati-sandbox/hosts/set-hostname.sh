#!/bin/sh
# Give an ATI VM a permanent hostname. Run as root on the VM: sh set-hostname.sh <name>
# The ATI images run cloud-init with preserve_hostname: false, which would put the metadata name (oan-minio-01,
# oan-registry-db-01, ...) back at the next boot; the drop-in below stops that. No reboot, no service restart.
set -eu
name=$1
printf '# openg2p ATI: keep the hostname set with hostnamectl (cloud-init would reset it on boot)\npreserve_hostname: true\n' \
  > /etc/cloud/cloud.cfg.d/99-openg2p-preserve-hostname.cfg
hostnamectl set-hostname "$name"
# resolvable locally (sudo and some tools look it up); replace an existing 127.0.1.1 line or add one
if grep -q '^127\.0\.1\.1[[:space:]]' /etc/hosts; then sed -i "s/^127\.0\.1\.1[[:space:]].*/127.0.1.1 $name/" /etc/hosts
else sed -i "1a 127.0.1.1 $name" /etc/hosts; fi
echo "hostname=$(hostname) hosts: $(grep '^127.0.1.1' /etc/hosts)"
