# 01 · Ubuntu Server and the data drive

## Install Ubuntu Server 26.04

Install Ubuntu Server 26.04 LTS on the OS drive with the default options, and
enable **OpenSSH server** during setup. After first boot:

```bash
sudo apt update && sudo apt full-upgrade -y
sudo reboot
```

## Prepare the data drive (`/data`)

Everything persistent goes here: model weights, Postgres, Hermes data.

**1. Find the right drive by model name.** NVMe device names can reorder when
you add drives, so never trust `nvme0n1` by itself:

```bash
lsblk -o NAME,SIZE,MODEL,FSTYPE,MOUNTPOINTS
```

**2. Partition and format** (this **erases** the drive; replace `nvmeXn1` with yours):

```bash
DISK=/dev/nvmeXn1
sudo parted -s $DISK mklabel gpt mkpart data ext4 0% 100%
sudo mkfs.ext4 -L data ${DISK}p1
sudo tune2fs -m 1 ${DISK}p1     # 1% reserved blocks instead of 5%
```

**3. Mount it by UUID** (see `host/fstab.example`):

```bash
sudo mkdir -p /data
sudo blkid ${DISK}p1            # copy the UUID
echo 'UUID=<uuid>  /data  ext4  defaults,noatime,nofail  0  2' | sudo tee -a /etc/fstab
sudo systemctl daemon-reload
sudo mount -a && df -h /data
sudo mkdir -p /data/k3s-storage
```

Next: [02 · NVIDIA](02-nvidia.md)
