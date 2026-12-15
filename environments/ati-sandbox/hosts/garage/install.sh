#!/bin/sh
# Garage v2.2.0 on oan-sandbox-01 (10.1.165.208), single node. Run as root from a copy of this folder: sh install.sh
# Adapted from oan-helm ati-onprem environments/ati/hosts/garage/{disks,install}.sh (prod: 4 VMs, 3 copies). Differences:
#   - volumes are LVs in the sandbox's existing VG `data` (meta 10G, data 60G, XFS), not a VG of their own;
#   - no ufw changes: the sandbox's rules already admit 10.0.0.0/8 (pods + ATI) and SSH only from the bastion.
#     (prod's install.sh runs `ufw allow 22/tcp`, which here would open SSH to the public NAT address.)
# Idempotent. Secrets: secrets.sh generate (same script as prod), then this starts Garage.
set -eu
cd "$(dirname "$0")"
VERSION=v2.2.0
# = the binary inside dxflrs/amd64_garage:v2.2.0 (what OpenG2P commons-base 2.3.4 runs); Garage publishes no checksum file
SHA256=ec761bb996e8453e86fe68ccc1cf222c73bb1ef05ae0b540bd4827e7d1931aab
URL=https://garagehq.deuxfleurs.fr/_releases/$VERSION/x86_64-unknown-linux-musl/garage
META_SIZE=10G
DATA_SIZE=60G

# volumes
for part in meta data; do
  size=$META_SIZE; [ $part = data ] && size=$DATA_SIZE
  lv=/dev/data/garage-$part
  if [ ! -b $lv ]; then
    lvcreate -q -y -L $size -n garage-$part data
    mkfs.xfs -q -L garage-$part $lv
  fi
  mkdir -p /var/lib/garage/$part
  uuid=$(blkid -s UUID -o value $lv)
  grep -q "$uuid" /etc/fstab || echo "UUID=$uuid /var/lib/garage/$part xfs defaults,noatime,nofail,x-systemd.device-timeout=30s 0 0" >> /etc/fstab
done
systemctl daemon-reload
mountpoint -q /var/lib/garage/meta || mount /var/lib/garage/meta
mountpoint -q /var/lib/garage/data || mount /var/lib/garage/data

# binary, pinned by checksum
if [ "$(sha256sum /usr/local/bin/garage 2>/dev/null | cut -d' ' -f1)" != "$SHA256" ]; then
  t=$(mktemp); curl -fsSL -o "$t" "$URL"
  echo "$SHA256  $t" | sha256sum -c --quiet - || { rm -f "$t"; echo "checksum mismatch, stop"; exit 1; }
  install -o root -g root -m 755 "$t" /usr/local/bin/garage; rm -f "$t"
fi
echo "binary: $(/usr/local/bin/garage --version 2>/dev/null | head -1)"

# user, directories, config, unit
id garage >/dev/null 2>&1 || useradd --system --no-create-home --home-dir /var/lib/garage --shell /usr/sbin/nologin garage
chown garage:garage /var/lib/garage/meta /var/lib/garage/data
chmod 750 /var/lib/garage/meta /var/lib/garage/data
install -d -o root -g garage -m 750 /etc/garage
install -o root -g garage -m 640 garage.toml /etc/garage.toml
install -o root -g root -m 644 garage.service /etc/systemd/system/garage.service
systemctl daemon-reload

if [ -s /etc/garage/rpc_secret ] && [ -s /etc/garage/admin_token ] && [ -s /etc/garage/metrics_token ]; then
  systemctl enable --now garage 2>&1 | grep -v '^Created symlink' || true
  systemctl restart garage
  echo "garage: $(systemctl is-active garage)"
else
  systemctl enable garage 2>&1 | grep -v '^Created symlink' || true
  echo "garage: installed, NOT started (secrets missing: run secrets.sh generate)"
fi
