#!/bin/sh
# Install the helm CLI, pinned version and sha256, on the control-plane node where install/*.sh run helm (their
# HELM=...). Rancher replaces nodes (all 8 on 2026-12-07) and the binary goes with the old node: run this on the new one.
# Idempotent: nothing happens when that version is already there.
#
#   REMOTE="ssh <cp-node>" environments/ati-sandbox/install/helm-cli.sh
# The node downloads the archive from get.helm.sh and installs it only if it matches the sha256 below (the one
# get.helm.sh publishes for it, checked 2026-12-07).
set -eu
V=v3.22.1
SHA256=896cf63684a42a723d61c980369d6e588330927deb13676ca0d85006dd6da0ea   # helm-v3.22.1-linux-amd64.tar.gz
[ -n "${REMOTE:-}" ] || { sed -n '2,8p' "$0" >&2; exit 2; }
$REMOTE "set -eu
if [ \"\$(/usr/local/bin/helm version --template '{{.Version}}' 2>/dev/null || true)\" = $V ]; then echo 'helm $V already installed'; exit 0; fi
t=\$(mktemp -d); trap 'rm -rf \"\$t\"' EXIT
curl -fsSL --retry 3 -o \"\$t/helm.tgz\" https://get.helm.sh/helm-$V-linux-amd64.tar.gz
echo '$SHA256  '\"\$t/helm.tgz\" | sha256sum -c --quiet - || { echo 'helm archive does not match its pinned sha256: nothing installed' >&2; exit 1; }
tar -xzf \"\$t/helm.tgz\" -C \"\$t\" linux-amd64/helm
sudo install -o root -g root -m 0755 \"\$t/linux-amd64/helm\" /usr/local/bin/helm
echo \"installed: \$(/usr/local/bin/helm version --short)\""
