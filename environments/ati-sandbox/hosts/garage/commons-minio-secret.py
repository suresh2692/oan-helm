#!/usr/bin/env python3
"""Print Secret commons/commons-minio (JSON) for the Garage keys, to pipe straight into kubectl. Never print it to a
terminal or save it. Run as root on oan-sandbox-01 (Garage and Kubernetes on the same VM):

  ssh garage-1 'sudo python3 -I /root/openg2p-garage/commons-minio-secret.py' \
    | ssh <cp-node> 'sudo kubectl apply --server-side --field-manager=ati-setup -f -'

Same Secret and keys that openg2p-commons-base 2.3.4's Garage init job writes (templates/garage/init-job.yaml):
root-user / root-password = garage-key (read-write on all buckets), readonly-user / readonly-password =
garage-readonly-key. commons-services' credentials sync copies it into the registry namespaces.
The keys are read by this process itself (no secret on a command line).
"""
import json
import subprocess


def key(name):
    out = subprocess.run(["garage", "-c", "/etc/garage.toml", "key", "info", name, "--show-secret"],
                         capture_output=True, text=True, check=True).stdout
    fields = {}
    for line in out.splitlines():
        if ":" in line:
            k, v = line.split(":", 1)
            fields[k.strip()] = v.strip()
    kid, secret = fields.get("Key ID", ""), fields.get("Secret key", "")
    if not kid.startswith("GK") or len(secret) < 32:
        raise SystemExit(f"key {name}: unexpected `garage key info` output")
    return kid, secret


rw_id, rw_secret = key("garage-key")
ro_id, ro_secret = key("garage-readonly-key")
print(json.dumps({
    "apiVersion": "v1", "kind": "Secret", "type": "Opaque",
    "metadata": {
        "name": "commons-minio", "namespace": "commons",
        "labels": {"app.kubernetes.io/name": "garage", "openg2p.org/external": "true"},
        "annotations": {"field.cattle.io/description":
                        "Garage S3 keys (Garage on oan-sandbox-01, ATI sandbox): root-* = garage-key (read-write), readonly-* = "
                        "garage-readonly-key. Written from Garage by hosts/garage/commons-minio-secret.py; never edit by hand."},
    },
    "stringData": {"root-user": rw_id, "root-password": rw_secret,
                   "readonly-user": ro_id, "readonly-password": ro_secret},
}))
