#!/bin/sh
# SANDBOX: run install scripts ON oan-sandbox-01 itself, detached, so a dropped SSH login cannot kill helm mid-install
# (it did, 2026-12-15, during the A2C install). Copy this folder to the VM first, then start it there:
#   tar -cf - environments/ati-sandbox | $HOME/.local/bin/ati-ssh ati 'mkdir -p ~/oan-helm-sandbox && tar -xf - -C ~/oan-helm-sandbox'
#   $HOME/.local/bin/ati-ssh ati 'cd ~/oan-helm-sandbox && setsid nohup sh environments/ati-sandbox/install/run-on-vm.sh a2c grievance </dev/null >/dev/null 2>&1 &'
#   $HOME/.local/bin/ati-ssh ati 'cat ~/oan-helm-sandbox/logs/progress.log'      # "<script> exit=0" per script, then "all done"
# Arguments: install script names, script:argument for one that takes one (ati-platform commons:base commons:services farmer a2c ...). Logs: ~/oan-helm-sandbox/logs/<script>.log.
cd "$(dirname "$0")/../../.."                 # the folder that holds environments/
export HELM="sudo helm --kubeconfig /etc/rancher/rke2/rke2.yaml"
export KUBECTL="sudo /var/lib/rancher/rke2/bin/kubectl --kubeconfig /etc/rancher/rke2/rke2.yaml"
export A2C_STORAGE_CLASS=${A2C_STORAGE_CLASS:-nfs-csi}
mkdir -p logs; chmod 700 logs
for s in "$@"; do                            # script[:argument], e.g. commons:base
  name=${s%%:*} arg=; case $s in *:*) arg=${s#*:};; esac
  echo "$(date -u +%H:%M:%S) start $s" >> logs/progress.log
  environments/ati-sandbox/install/$name.sh $arg > logs/$name${arg:+-$arg}.log 2>&1
  echo "$(date -u +%H:%M:%S) $s exit=$?" >> logs/progress.log
done
echo "$(date -u +%H:%M:%S) all done" >> logs/progress.log
