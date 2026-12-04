# Append to ~/.bashrc:   cat scripts/bashrc-snippet.sh >> ~/.bashrc && source ~/.bashrc

export KUBECONFIG=/etc/rancher/k3s/k3s.yaml

# H: run a command inside the Hermes pod as the unprivileged "hermes" user.
# (kubectl exec alone runs as root, which creates root-owned files in /opt/data.)
#   H 'hermes memory status'
H() { kubectl -n ai exec deploy/hermes -- su -s /bin/sh hermes -c "$*"; }

# Watch what the Hermes network fence is dropping.
hermes-drops() {
  kubectl -n kube-system exec ds/cilium -c cilium-agent -- \
    hubble observe --pod ai/hermes --verdict DROPPED -f
}
