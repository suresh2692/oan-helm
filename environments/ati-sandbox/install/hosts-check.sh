#!/bin/sh
# Reads a release's rendered manifests on stdin (helm template) and stops when a web address under
# global.baseDomain is not <hostPrefix><name><hostSuffix>.<baseDomain> (values/domain.yaml; hostPrefix optional, SANDBOX): a chart value that
# values/hosts/<release>.yaml does not rename yet (re-run tools/hosts-values.rb). Prints only the host names.
#
#   helm template ... | install/hosts-check.sh [allowed name ...]
# Allowed names: hosts a chart's templates fix and values cannot change (the caller says why).
set -eu
cd "$(dirname "$0")/.."                       # environments/ati-sandbox
get() { awk -v k="$1" '$1 == k":" {v=$2; gsub(/["'"'"']/, "", v); print v; exit}' values/domain.yaml; }
domain=$(get baseDomain) suffix=$(get hostSuffix) prefix=$(get hostPrefix)   # hostPrefix: SANDBOX ("sandbox-"), empty on prod
[ -n "$domain" ] && [ -n "$suffix" ] || { echo "global.baseDomain / global.hostSuffix not set in values/domain.yaml" >&2; exit 1; }
re=$(printf '%s' "$domain" | sed 's/\./\\./g')
input=$(cat)
[ -n "$input" ] || { echo "STOP: nothing rendered (helm template failed?)" >&2; exit 1; }
bad=$(printf '%s\n' "$input" | grep -oE "[a-z0-9.-]*\.$re" | sed "s/\.$re\$//" | awk -v s="$suffix" -v p="$prefix" -v ok=" $* " '
  $0 == "" { next }                                       # .<domain> (cookie domain), *.<domain>
  index($0, ".") || substr($0, length($0) - length(s) + 1) != s || substr($0, 1, length(p)) != p { if (!index(ok, " " $0 " ")) print }' | sort -u || true)
if [ -n "$bad" ]; then
  echo "STOP: web addresses not $prefix<name>$suffix (values/hosts/ is not up to date with the chart: tools/hosts-values.rb):" >&2
  printf '%s\n' "$bad" | sed "s/\$/.$domain/; s/^/  /" >&2
  exit 1
fi
echo "   hosts: every web address is $prefix<name>$suffix.$domain${1:+ (allowed: $*)}"
