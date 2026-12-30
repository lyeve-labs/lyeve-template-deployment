#!/bin/bash
# Paste this into the "user data" or "cloud-init" field when you create an
# Ubuntu 24.04 server. The server installs LyEve on its first start. Open
# ports 80 and 443 in the provider's firewall.
#
# Every line is optional. ./setup.sh in vm/ explains each value.
export LYEVE_DOMAIN=''
export LYEVE_RUN='console'
export DATABASE_URL=''

set -euo pipefail
export DEBIAN_FRONTEND=noninteractive
apt-get update -q
apt-get install -yq curl openssl docker.io docker-compose-v2
mkdir -p /opt/lyeve
curl -fsSL https://github.com/lyeve-labs/lyeve-template-deployment/archive/refs/heads/main.tar.gz |
  tar -xz -C /opt/lyeve --strip-components=1
/opt/lyeve/vm/setup.sh
