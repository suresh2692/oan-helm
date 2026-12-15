#!/bin/sh
# Publish a chart of charts/ (ati-platform, garage-ui) into environments/ati-sandbox/repository/, the Helm repository Rancher reads (RANCHER.md):
#   https://raw.githubusercontent.com/suresh2692/oan-helm/ati-onprem/environments/ati-sandbox/repository
#
#   environments/ati-sandbox/install/publish-chart.sh [chart]           # package the current version (if new), rebuild index.yaml
#   CHECK=1 environments/ati-sandbox/install/publish-chart.sh [chart]   # only check: the source equals the published package
# chart: the folder name under charts/, ati-platform when not given.
#
# A published version never changes. If repository/<chart>-<version>.tgz exists and the chart source differs
# from it, this stops: bump `version` in charts/<chart>/Chart.yaml. Commit and push repository/ afterwards
# (Rancher sees it once it is on GitHub; Apps → Repositories → Refresh).
set -eu
cd "$(dirname "$0")/.."                      # environments/ati-sandbox
c=${1:-ati-platform}
chart=charts/$c
[ -f "$chart/Chart.yaml" ] || { echo "no chart $chart" >&2; exit 2; }
version=$(awk '/^version:/{print $2; exit}' "$chart/Chart.yaml")
name=$c-$version.tgz
pkg=repository/$name
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
COPYFILE_DISABLE=1 helm package "$chart" -d "$tmp" >/dev/null

# Packages are not byte-reproducible (timestamps), so compare their unpacked contents.
same() { mkdir -p "$tmp/a" "$tmp/b"; tar -xzf "$1" -C "$tmp/a"; tar -xzf "$2" -C "$tmp/b"; diff -rq "$tmp/a" "$tmp/b" >/dev/null; }

if [ -f "$pkg" ]; then
  same "$tmp/$name" "$pkg" || { echo "$chart differs from the published $pkg: bump the chart version" \
                                    "in Chart.yaml, then run install/publish-chart.sh" >&2; exit 1; }
  [ "${CHECK:-0}" = 1 ] && { echo "$pkg matches the chart source"; exit 0; }
  echo "$pkg already published, unchanged"
else
  [ "${CHECK:-0}" = 1 ] && { echo "$pkg is not published: run install/publish-chart.sh and commit" >&2; exit 1; }
  mkdir -p repository
  cp "$tmp/$name" "$pkg"
  echo "published $pkg"
fi
# Relative chart URLs (as in the repository's top-level index), so the index works wherever it is served.
if [ -f repository/index.yaml ]; then helm repo index repository --merge repository/index.yaml; else helm repo index repository; fi
echo "repository/index.yaml lists: $(awk '/^  [a-z]/{n=$1} /^    version:/{printf "%s%s ", n, $2}' repository/index.yaml)"
