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

```bash
sudo mkdir -p /etc/rancher/k3s
sudo cp host/k3s/config.yaml /etc/rancher/k3s/config.yaml
sudo cp host/k3s/resolv.conf /etc/rancher/k3s/resolv.conf   # public DNS for pods (see config.yaml)
curl -sfL https://get.k3s.io | INSTALL_K3S_VERSION="v1.37.2+k3s1" sh -
echo 'export KUBECONFIG=/etc/rancher/k3s/k3s.yaml' >> ~/.bashrc && source ~/.bashrc
kubectl get nodes        # NotReady is expected until Cilium is installed
kubectl get runtimeclass # should include "nvidia"
```

On a cluster that is already running, keep your existing `/etc/rancher/k3s/config.yaml`: add only
the `resolv-conf` line from `host/k3s/config.yaml` to it. Then copy `resolv.conf` and restart k3s
and CoreDNS so pods that resolve through CoreDNS (all pods in this repo) pick up the new upstream
DNS. Pods with `dnsPolicy: Default` must be recreated:

```bash
sudo cp host/k3s/resolv.conf /etc/rancher/k3s/resolv.conf
sudo systemctl restart k3s
kubectl -n kube-system rollout restart deploy/coredns
```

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
  && sudo tar xzvfC hubble-linux-amd64.tar.gz /usr/local/bin )

hubble version     # hubble v1.20.4...
hubble status -P   # Healthcheck (via Relay): Ok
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
