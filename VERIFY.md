# VERIFY: checklist before the first push

This repo was written from the build history of the reference rig (`AI-Rig`), not
copied from its disk. Before publishing, check it against the live machine.
Delete this file once everything is ticked.

## 1. File map: repo file vs. live source on AI-Rig

| Repo file | Live source | Diff with |
|---|---|---|
| `host/k3s/config.yaml` | `/etc/rancher/k3s/config.yaml` | `diff` |
| `host/apparmor/cri-containerd.apparmor.d` | `/etc/apparmor.d/cri-containerd.apparmor.d` | `diff` (comments differ; rules must match) |
| `host/systemd/nvidia-persistenced.service` | `/etc/systemd/system/nvidia-persistenced.service` | `diff` |
| `k8s/00-base.yaml` | namespace from `~/k8s/vllm.yaml`, StorageClass from `~/k8s/embed.yaml` | compare objects |
| `k8s/10-vllm.yaml` | `~/k8s/vllm.yaml` | args, env, mounts, probes |
| `k8s/20-embed.yaml` | `~/k8s/embed.yaml` | args, image digest |
| `k8s/30-honcho-data.yaml` | `~/k8s/honcho-data.yaml` | |
| `k8s/31-honcho-config.yaml` | ConfigMap `honcho-env` in `~/k8s/honcho.yaml` | **every key name** |
| `k8s/32-honcho-bootstrap.yaml` | `~/k8s/honcho-bootstrap.yaml` | **command line** |
| `k8s/33-honcho.yaml` | Deployments and Service in `~/k8s/honcho.yaml` | |
| `k8s/40-hermes.yaml` | `~/k8s/hermes.yaml` | |
| `k8s/41-hermes-netpol.yaml` | `kubectl -n ai get cnp hermes -o yaml` (live object) | rules |
| `images/hermes/Containerfile` | `~/k8s/images/hermes/Containerfile` | see intended changes |
| `images/hermes/kokoro_say.py` | `~/k8s/images/hermes/kokoro_say.py` | behaviour |
| `images/hermes/whisper_stt.py` | `~/k8s/images/hermes/whisper_stt.py` (ffmpeg version) | |
| `config/hermes/apply_config.py` | `H 'cat /opt/data/config.yaml'` | resulting `model`/`memory`/`stt`/`tts` sections |
| `config/hermes/honcho.json.example` | `~/k8s/hermes-honcho.json` | `peerName` is a placeholder on purpose |

Useful commands:

```bash
kubectl -n ai get deploy,sts,job,cm,svc,pvc,cnp -o yaml > /tmp/live.yaml
helm -n kube-system get values cilium; helm -n nvidia-device-plugin list
k3s --version; cilium version; nvidia-smi --query-gpu=driver_version --format=csv
```

## 2. Intended differences from the live rig (don't "fix" these)

- **Files renumbered and split**, so a fresh install applies in order:
  - the namespace and the `local-path-retain` StorageClass moved to `00-base.yaml`
  - the Honcho ConfigMap moved to `31-honcho-config.yaml`
- **The `models` PVC uses `local-path-retain`.** Live, it is `local-path` with the PV
  patched to Retain afterwards.
- **`embed` has a readinessProbe on `/health`,** and **`postgres` has a `pg_isready`
  probe.** These are new; check that both pass.
- **Image tag `2.2.0-5`.** Live runs `2.2.0-4`, with the working STT script at
  `/opt/data/whisper_stt.py`. The repo's Containerfile bakes the ffmpeg version of
  `whisper_stt.py` into `/opt/whisper/` with `chmod -R a+rX /opt/whisper`, and adds a
  TTS-to-STT round-trip check at build time. After building `-5`, re-run
  `scripts/hermes-apply-config.sh`: the STT command path moves to
  `/opt/whisper/whisper_stt.py`.
- **The build script** uses `--network host` and `--index-name`, the two fixes found
  the hard way.
- **The `hermes-hf` secret** (the old NeuTTS Hugging Face token) is not part of the
  stack. Delete it on the live rig: `kubectl -n ai delete secret hermes-hf`.

## 3. Reconstructed; confirm exact values

- [ ] k3s version string (`v1.37.2+k3s1`?) in `docs/03-k3s-cilium.md`
- [ ] Cilium install flags (`helm -n kube-system get values cilium`), especially `k8sServiceHost` and the pod CIDR (`10.42.0.0/16`)
- [ ] NVIDIA device plugin release/namespace names and chart version
- [ ] Driver package names (`nvidia-driver-595-server-open`, `nvidia-utils-595-server`)
- [ ] The `nvidia/cuda` test image tag in `docs/03-k3s-cilium.md`
- [ ] Honcho env key spelling, especially `DIALECTIC_LEVELS__<level>__MODEL_CONFIG__*` (lowercase level names?) and `DREAM_*`
- [ ] The bootstrap command (`python -m alembic upgrade head`?)
- [ ] Secret key names: `hermes-api` → `API_SERVER_KEY`, `honcho-db` → `POSTGRES_PASSWORD`
- [ ] vLLM probe settings (readiness/liveness periods) vs. live
- [ ] The full AppArmor profile body vs. live (only the two `ADDED` rules were changed by us)
- [ ] `vllm bench serve` flags in `docs/06-operations.md` and the Postgres table names in the memory-count query
- [ ] Upstream repo URLs in the README credits
- [ ] The Hermes config keys `model.provider/base_url/default` and `memory.provider` vs. live `config.yaml`

## 4. Secrets and personal data scan

Nothing secret should be in the repo. Check before pushing:

```bash
grep -rnE "token|secret|password|api[_-]?key" --include='*' . | grep -viE "secretKeyRef|secretRef|create-secrets|DISCORD_BOT_TOKEN:?\?|POSTGRES_PASSWORD|API_SERVER_KEY|VERIFY.md|troubleshooting|README|docs/"
gitleaks detect --source . --no-git   # if available
```

Make sure no Discord IDs, client IDs, tokens, IP addresses, or the real `honcho.json`
(gitignored) are committed.

## 5. Dry-run validation

```bash
for f in k8s/*.yaml; do kubectl apply --dry-run=server -f "$f" >/dev/null && echo "OK $f"; done
bash -n scripts/*.sh && python3 -m py_compile images/hermes/*.py config/hermes/*.py
```
