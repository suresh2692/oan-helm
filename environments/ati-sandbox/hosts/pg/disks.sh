#!/bin/sh
# PostgreSQL data volume on an ATI DB VM. Run as root: sh disks.sh /dev/vdX [/dev/vdY ...]
# The disks (must be blank) -> LVM vg_pgdata (linear) -> lv_pgdata (all of it), XFS, mounted at /var/lib/postgresql
# (fstab by UUID, noatime). Used for commons-db (10.1.165.206); registry-db-pri/-rep were done the same way by hand.
# Later growth: pvcreate <disk>; vgextend vg_pgdata <disk>; lvextend -l +100%FREE vg_pgdata/lv_pgdata; xfs_growfs /var/lib/postgresql
set -eu
[ $# -ge 1 ] || { echo "usage: $0 /dev/vdX ..."; exit 2; }
if vgs vg_pgdata >/dev/null 2>&1; then echo "vg_pgdata exists already"; else
  for d in "$@"; do [ -b "$d" ] && [ -z "$(wipefs -n "$d" | tail -n +2)" ] || { echo "$d missing or not blank, stop"; exit 1; }; done
  pvcreate -q "$@"; vgcreate -q vg_pgdata "$@"; lvcreate -q -n lv_pgdata -l 100%FREE vg_pgdata
  mkfs.xfs -q -L pgdata /dev/vg_pgdata/lv_pgdata
fi
mkdir -p /var/lib/postgresql
test -f /etc/fstab.bak-pgdata || cp -a /etc/fstab /etc/fstab.bak-pgdata
uuid=$(blkid -s UUID -o value /dev/vg_pgdata/lv_pgdata)
grep -q "$uuid" /etc/fstab || echo "UUID=$uuid /var/lib/postgresql xfs defaults,noatime 0 0   # LVM vg_pgdata/lv_pgdata, PostgreSQL data" >> /etc/fstab
systemctl daemon-reload
mountpoint -q /var/lib/postgresql || mount /var/lib/postgresql
findmnt -no SOURCE,FSTYPE,SIZE /var/lib/postgresql
