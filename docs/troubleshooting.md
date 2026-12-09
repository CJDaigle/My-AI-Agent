# Troubleshooting: problems hit while building this

Every problem below happened on the reference rig, with the fix that worked.

## Host and cluster

| Symptom | Cause | Fix |
|---|---|---|
| `nvidia-smi -q` shows Persistence Mode **Disabled** after enabling it | Packaged unit runs `--no-persistence-mode` and has no `[Install]` | Install `host/systemd/nvidia-persistenced.service` ([02](02-nvidia.md)) |
| Cilium connectivity test: exit 139, `kill: Permission denied`; `apparmor="DENIED"` signal lines in `journalctl` | Ubuntu 26.04 containerd profile vs. stacked AppArmor label | `host/apparmor/cri-containerd.apparmor.d` ([03](03-k3s-cilium.md)) |
| `no-unexpected-packet-drops` test reports a few `Invalid packet` drops | IPv6/multicast noise | Harmless |
| NVIDIA device plugin DaemonSet shows `DESIRED 0` | The chart only schedules on labelled nodes | `kubectl label node $(hostname) nvidia.com/gpu.present=true` |
| `lsblk: unknown column: MOUNTPOINT` | Column is plural | `lsblk -o NAME,SIZE,MODEL,FSTYPE,MOUNTPOINTS` |
| Drive names changed after adding an NVMe | Enumeration order isn't stable | Identify by `MODEL`, mount by UUID |

## vLLM

| Symptom | Cause | Fix |
|---|---|---|
| Crash: `VLLM_PORT ... appears to be a URI` | Kubernetes service links inject `VLLM_PORT=tcp://...` for a Service named `vllm` | `enableServiceLinks: false` |
| `kubectl logs -f` shows the *old* pod right after `apply` | Logs attached before the new pod existed | Run `apply`, wait, then `logs -f` separately |
| Deleting a PVC got it stuck `Terminating`, with model data at risk | Default `local-path` reclaim policy is `Delete` | Use `local-path-retain`; for an existing PV: `kubectl patch pv <pv> -p '{"spec":{"persistentVolumeReclaimPolicy":"Retain"}}'` |

## Embeddings and Honcho

| Symptom | Cause | Fix |
|---|---|---|
| `embed` CrashLoopBackOff: error on `--pooling=last` | llama-server rejects `--flag=value` | Separate args: `--pooling`, `"last"` |
| Two Honcho roles still use `gpt-5.4-mini` | Dream roles have their own model settings | Set `DREAM_DEDUCTION_*` and `DREAM_INDUCTION_*` (in `31-honcho-config.yaml`) |
| `kubectl apply` fails on the Job: `field is immutable` | Jobs can't be changed in place | Bootstrap Job lives in its own file and is for fresh installs only. On a working system, skip `32-honcho-bootstrap.yaml` when re-applying `k8s/` (the Job already ran). On a fresh install, or after a database backup, delete the Job and apply it again |

## Hermes

| Symptom | Cause | Fix |
|---|---|---|
| `CreateContainerConfigError`: secret `hermes-api` not found | Secret not created | `scripts/create-secrets.sh` |
| Dashboard refuses to bind `0.0.0.0` without auth | Safety check | Dashboard not used; only the API (8642), node-only |
| `unsafe_control_permissions` | New PVC directory is `0777` | `chown hermes:hermes /opt/data && chmod 0750 /opt/data` |
| `honcho-ai is required` | Upstream image has no pip/uv for the plugin to install it | Bake `honcho-ai==2.5.1` into the image (the v1.0.0 Honcho plugin needs 2.5 or later) (`images/hermes/Containerfile`) |
| `hermes config set tts.providers...` does nothing ("No TTS provider available") | `config set` ignores nested `providers` keys | `config/hermes/apply_config.py` writes the YAML directly |
| `id` inside the pod shows root; files in `/opt/data` end up root-owned | `kubectl exec` runs as root | Use `H '...'` (runs as `hermes`) |
| Reading `/proc/<pid>/environ` as root in the pod: permission denied | Capabilities are dropped (expected) | Read it as the owning `hermes` user |

## Image builds

| Symptom | Cause | Fix |
|---|---|---|
| `netavark: create veth pair: Netlink error: Invalid argument` | buildah bridge networking conflicts with the Cilium host | `buildah bud --network host` |
| Pod `ErrImageNeverPull` after a "successful" import | `ctr images import` of a buildah oci-archive registers no name (exits 0, prints nothing) | `k3s ctr images import --index-name localhost/hermes-agent-honcho:<tag> <tar>` |
| Build can't find files | Wrong build context | Pass full paths: `-f $PWD/Containerfile ... $PWD` |

## Voice

| Symptom | Cause | Fix |
|---|---|---|
| `Failed to join voice channel:` (empty message), Hubble shows SYN drops to `:2087` | Voice gateway uses TCP 2087, or another Cloudflare HTTPS port next session | Allow TCP 2053, 2083, 2087, 2096, 8443 (public CIDR), not just 2087 |
| Voice join times out after about 60 seconds with an empty `TimeoutError` | Usually the voice endpoint's TCP port is blocked by the Cilium policy (Discord voice WebSockets use Cloudflare's HTTPS ports 2053, 2083, 2087, 2096, 8443, a different one each session) | First run `hubble observe --pod ai/hermes --verdict DROPPED --follow` (add `-P` on the host; Hubble CLI install in [03](03-k3s-cilium.md)) and retry the join while it runs. If it shows TCP drops to one of those ports, allow all of them (public CIDR). If nothing is dropped during the retry, the policy is unlikely to be the cause: check the Hermes logs for whether Discord sent a voice endpoint |
| Join times out; discord.py log stops at IP discovery; Hubble shows UDP drops to `:193xx` | Voice audio uses UDP in the 19000s, not just 50000+ | Allow UDP 1024–65535 (public CIDR) |
| Policy file edited but drops continue | File changed, never applied | `kubectl apply -f k8s/41-hermes-netpol.yaml`; confirm with `kubectl -n ai get cnp hermes -o yaml` |
| `STT provider 'local' configured but unavailable` although faster-whisper imports fine | Hermes' built-in check misfires inside the gateway | Command STT provider `whispercmd` (`whisper_stt.py`) |
| `open() got an unexpected keyword argument 'metadata_errors'` | faster-whisper 1.2.1 vs. newer PyAV | Decode with ffmpeg in `whisper_stt.py` |
| `Ignoring corrupted tree cache file ... Permission denied` | HF cache files written root-only at build | `chmod -R a+rX /opt/whisper` in the Containerfile |
| NeuTTS: `nf4tensor` import error, then 401/403, then 30 s per reply | torchao/torchtune conflict, gated repos, slow on CPU | Replaced with Kokoro |
| Voice clips don't auto-play | Discord has no auto-play for voice messages | Use the live voice channel (`/voice join`) |
| Discord voice close code 4017 | Client without DAVE encryption support (enforced since March 2026) | discord.py ≥ 2.7 with `davey` (already in the Hermes base image) |
