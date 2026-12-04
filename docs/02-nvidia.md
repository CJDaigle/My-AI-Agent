# 02 · NVIDIA driver, persistence mode, container toolkit

## Driver

The reference rig uses the **595 server open** driver (open kernel modules, which
Turing supports). `--gpgpu` installs the headless compute driver with prebuilt,
signed kernel modules: no DKMS build, and it works with Secure Boot on.

```bash
sudo ubuntu-drivers install --gpgpu nvidia:595-server-open
sudo apt install -y nvidia-utils-595-server
sudo reboot
nvidia-smi                       # both GPUs should be listed
nvidia-smi topo -m               # GPU0<->GPU1 shows NODE without NVLink
```

## Persistence mode

Persistence mode keeps the driver loaded between jobs, which avoids slow GPU
initialisation and odd first-start failures. The packaged `nvidia-persistenced`
unit starts with `--no-persistence-mode` and has no `[Install]` section, so out of
the box it does nothing useful. Install the corrected unit from this repo:

```bash
sudo cp host/systemd/nvidia-persistenced.service /etc/systemd/system/
sudo systemctl daemon-reload
sudo systemctl enable --now nvidia-persistenced
sudo reboot
nvidia-smi -q | grep -i "persistence mode"     # Enabled, for both GPUs
```

## NVIDIA Container Toolkit

This lets containerd (inside k3s) give containers GPU access. k3s detects it at
startup and creates the `nvidia` RuntimeClass automatically, so **install this
before k3s**.

```bash
curl -fsSL https://nvidia.github.io/libnvidia-container/gpgkey \
  | sudo gpg --dearmor -o /usr/share/keyrings/nvidia-container-toolkit-keyring.gpg
curl -fsSL https://nvidia.github.io/libnvidia-container/stable/deb/nvidia-container-toolkit.list \
  | sed 's#deb https://#deb [signed-by=/usr/share/keyrings/nvidia-container-toolkit-keyring.gpg] https://#g' \
  | sudo tee /etc/apt/sources.list.d/nvidia-container-toolkit.list
sudo apt update && sudo apt install -y nvidia-container-toolkit
```

Next: [03 · k3s and Cilium](03-k3s-cilium.md)
