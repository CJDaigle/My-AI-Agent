# 03 · k3s, Cilium, and GPUs in Kubernetes

Single-node k3s, with Cilium as the CNI, kube-proxy replacement and network-policy
engine, and Hubble for seeing traffic.

## 1. AppArmor fix (Ubuntu 26.04), before anything runs

On Ubuntu 26.04, containerd's default AppArmor profile blocks signals between
container processes (`kill: Permission denied`, exit 139 in the Cilium
connectivity test). Install the fixed profile so it loads at boot:

```bash
sudo cp host/apparmor/cri-containerd.apparmor.d /etc/apparmor.d/
sudo apparmor_parser -r /etc/apparmor.d/cri-containerd.apparmor.d
```

## 2. k3s

If your network only allows DNS through its own resolver, or pods need private DNS names that only
your router serves, remove the `resolv-conf` line from `host/k3s/config.yaml` and skip the
`resolv.conf` copy below (see the `ADAPT` note in that file).

```bash
sudo mkdir -p /etc/rancher/k3s \
  && sudo cp host/k3s/config.yaml /etc/rancher/k3s/config.yaml \
  && sudo cp --remove-destination host/k3s/resolv.conf /etc/rancher/k3s/resolv.conf \
  && curl -sfL https://get.k3s.io | INSTALL_K3S_VERSION="v1.37.2+k3s1" sh -   # resolv.conf: public DNS for pods (see config.yaml)
echo 'export KUBECONFIG=/etc/rancher/k3s/k3s.yaml' >> ~/.bashrc && source ~/.bashrc
kubectl get nodes        # NotReady is expected until Cilium is installed
kubectl get runtimeclass # should include "nvidia"
```

On a cluster that is already running, this change is optional. Skip it if pods need private DNS
names that only your router or site resolver serves (see the `ADAPT` note in
`host/k3s/config.yaml`), because after the switch CoreDNS forwards only to the public resolvers.

Otherwise, first make sure nothing else sets the resolver or moves the config file. k3s applies
`--resolv-conf` flags and files in `config.yaml.d/` after `config.yaml`, so either one overrides it,
and `--config`/`-c` or `K3S_CONFIG_FILE` (in the unit or its environment) makes k3s read a different
file instead:

```bash
systemctl cat k3s | grep -nE -- '--resolv-conf|--config|(^|[^[:alnum:]-])-c([^[:alnum:]-]|$)|K3S_CONFIG_FILE|K3S_RESOLV_CONF'   # expect no output
# the running service's environment, from every EnvironmentFile= and Environment= line:
sudo cat /proc/"$(systemctl show -p MainPID --value k3s)"/environ | tr '\0' '\n' | grep -E 'K3S_CONFIG_FILE|K3S_RESOLV_CONF'   # expect no output
sudo grep -rn resolv-conf /etc/rancher/k3s/config.yaml.d/ 2>/dev/null     # expect no output
```

If a `--resolv-conf`, `K3S_RESOLV_CONF` or `config.yaml.d/` match appears, remove that setting or
point it at `/etc/rancher/k3s/resolv.conf`. If a `--config`, `-c` or `K3S_CONFIG_FILE` match
appears, leave it in place: it names your active config file, so make the `config.yaml` edit below
in that file instead, and run the `config.yaml.d/` check on its `.d/` directory. After editing the
unit or one of its drop-ins, run `sudo systemctl daemon-reload` before the restart below.

Keep your existing `/etc/rancher/k3s/config.yaml`: add only the `resolv-conf` line from
`host/k3s/config.yaml` to it (if it already has a `resolv-conf` key, change that line instead of
adding a second one). Then back up any resolver file already at that path, copy the new one, and
restart k3s and CoreDNS so pods that resolve through CoreDNS (all pods in this repo) pick up the new
upstream DNS. Pods with `dnsPolicy: Default` must be recreated:

```bash
# Keeps the first backup on a retry. -L backs up the contents even if the path is a symlink;
# --remove-destination replaces the link instead of writing through it (to /etc/resolv.conf, say).
# Each step runs only if the previous one succeeded.
R=/etc/rancher/k3s/resolv.conf
{ [ ! -e "$R" ] || [ -e "$R.bak" ] || sudo cp -L "$R" "$R.bak"; } \
  && sudo cp --remove-destination host/k3s/resolv.conf "$R" \
  && sudo systemctl restart k3s \
  && kubectl -n kube-system rollout restart deploy/coredns \
  && kubectl -n kube-system rollout status deploy/coredns --timeout=2m \
  && kubectl -n ai exec deploy/hermes -- /opt/hermes/.venv/bin/python -c \
    "import socket; print(socket.getaddrinfo('discord.com', 443)[0][4])"
```

The last step resolves `discord.com` from Hermes through CoreDNS. If it fails with a DNS error (not
because Hermes isn't running: check `kubectl -n ai get pods`), your network probably only allows DNS
through its own resolver. Undo every change from this section: restore the backup (`sudo cp
--remove-destination "$R.bak" "$R"`; if there was no `$R.bak`, the file didn't exist before, so
`sudo rm "$R"`), put back the previous `resolv-conf` value (or remove the line if there wasn't one),
revert any unit, drop-in or environment edit (then `sudo systemctl daemon-reload`), and restart k3s
and CoreDNS as above.

## 3. Cilium (with kube-proxy replacement) and Hubble

Install the [Cilium CLI](https://docs.cilium.io/en/stable/gettingstarted/k8s-install-default/#install-the-cilium-cli), then:

```bash
NODE_IP=$(hostname -I | awk '{print $1}')   # ADAPT if the node has several IPs
cilium install --version 1.19.4 \
  --set kubeProxyReplacement=true \
  --set k8sServiceHost=$NODE_IP --set k8sServicePort=6443 \
  --set ipam.operator.clusterPoolIPv4PodCIDRList=10.42.0.0/16
cilium status --wait
cilium hubble enable
kubectl get nodes        # Ready
```

On the reference rig this runs
`quay.io/cilium/cilium:v1.19.4@sha256:2eb67991eaa9368ba199c2fac2c573cb0ffdeb79184533344f42fc9a7ff6af3c`
(`kubectl -n kube-system get ds cilium -o jsonpath='{.spec.template.spec.containers[0].image}'`).

Install the [Hubble CLI](https://docs.cilium.io/en/stable/observability/hubble/setup/#install-the-hubble-client)
so `hubble observe` works on the host. `cilium hubble enable` also deploys Hubble Relay; `-P`
port-forwards to it for each command:

```bash
HUBBLE_VERSION=v1.20.4
HUBBLE_SHA256=78ed68bd56d244bf2691ae4ba186d78e87e6814df58573d6de6089d0e5d7ddd8   # hubble-linux-amd64.tar.gz
( cd "$(mktemp -d)" \
  && curl -L --fail -O https://github.com/cilium/hubble/releases/download/$HUBBLE_VERSION/hubble-linux-amd64.tar.gz \
  && echo "$HUBBLE_SHA256  hubble-linux-amd64.tar.gz" | sha256sum --check \
  && sudo tar xzvfC hubble-linux-amd64.tar.gz /usr/local/bin ) \
  && hubble version | grep -F "hubble $HUBBLE_VERSION" \
  && hubble status -P \
  || echo "Hubble install or check failed (hubble on PATH: $(command -v hubble))"
# expected: hubble v1.20.4..., then Healthcheck (via Relay): Ok
```

Optional full check (takes about 10 minutes):

```bash
cilium connectivity test
```

A few `Invalid packet` drops in the `no-unexpected-packet-drops` test are harmless
on this setup (likely IPv6 or multicast noise).

## 4. Local storage that survives PVC deletion

The `local-path` provisioner deletes data when a PVC is deleted. The stack uses a
`local-path-retain` StorageClass instead, which is defined in `k8s/00-base.yaml`.

## 5. NVIDIA device plugin

This tells Kubernetes about the GPUs, so pods can request `nvidia.com/gpu`.

```bash
sudo snap install helm --classic          # or your preferred install
helm repo add nvdp https://nvidia.github.io/k8s-device-plugin && helm repo update
helm install nvdp nvdp/nvidia-device-plugin -n nvidia-device-plugin --create-namespace \
  --set runtimeClassName=nvidia
# The DaemonSet only schedules on labelled nodes (DESIRED 0 until you do this):
kubectl label node $(hostname) nvidia.com/gpu.present=true
kubectl get node $(hostname) -o jsonpath='{.status.allocatable.nvidia\.com/gpu}{"\n"}'   # 2
```

GPU smoke test:

```bash
kubectl run gpu-test --rm -it --restart=Never \
  --overrides='{"spec":{"runtimeClassName":"nvidia","containers":[{"name":"gpu-test","image":"nvidia/cuda:12.9.0-base-ubuntu24.04","command":["nvidia-smi"],"resources":{"limits":{"nvidia.com/gpu":2}}}]}}' \
  --image=nvidia/cuda:12.9.0-base-ubuntu24.04
```

## 6. Container builds

The Hermes image is built locally with buildah and imported into k3s:

```bash
sudo apt install -y buildah
```

Next: [04 · Deploy the stack](04-deploy.md)
