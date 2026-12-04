#!/usr/bin/env bash
# Build the Hermes image with buildah and import it into k3s' containerd.
# Usage: scripts/build-hermes-image.sh <tag>      e.g. 2.2.0-5
set -euo pipefail

TAG="${1:?usage: $0 <tag>   (e.g. 2.2.0-5)}"
IMG="localhost/hermes-agent-honcho:${TAG}"
DIR="$(cd "$(dirname "$0")/../images/hermes" && pwd)"
TAR="/tmp/hermes-agent-honcho-${TAG}.tar"

# --network host: buildah's own bridge networking (netavark) can fail to create
# its veth pair on a host running Cilium ("Netlink error: Invalid argument").
sudo buildah bud --network host -f "$DIR/Containerfile" -t "$IMG" "$DIR"

sudo buildah push "$IMG" "oci-archive:${TAR}"

# --index-name is REQUIRED: without it, `ctr images import` of a buildah
# oci-archive exits 0 but registers no image (pod then fails with ErrImageNeverPull).
sudo k3s ctr images import --index-name "$IMG" "$TAR"
sudo rm -f "$TAR"

if sudo k3s ctr images ls -q | grep -qxF "$IMG"; then
  echo "OK: imported $IMG"
  echo "Next: set 'image: $IMG' in k8s/40-hermes.yaml and kubectl apply -f k8s/40-hermes.yaml"
else
  echo "ERROR: $IMG not found in k3s after import" >&2
  exit 1
fi
