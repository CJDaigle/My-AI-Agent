# AI-Rig: a private, local AI agent you talk to on Discord

A production-style, single-node stack that runs a capable open model, an agent with
long-term memory, and **two-way voice**, all on one machine. Nothing goes to a
cloud AI service. The agent runs locked down, with no root, no sudo, and no LAN access.

```
                         Discord (text + voice)
                                  |
                     +------------+-------------------------------+
                     |  Hermes Agent (Nous Research)              |
                     |  gateway mode, user-namespaced,            |
                     |  no sudo, no k8s token,                    |
                     |  network-fenced (Cilium)                   |
                     |                                            |
                     |  STT: faster-whisper (CPU)                 |
                     |  TTS: Kokoro (CPU)                         |
                     +-----+--------------------------+-----------+
                           |                          |
            +--------------v----------+    +----------v------------------+
            | vLLM                    |    | Honcho (memory)             |
            | Qwen3.6-35B-A3B AWQ     |<---+ API + deriver               |
            | TP=2 across 2× Titan RTX|    | Postgres+pgvector, Redis    |
            | 131K context            |    | llama.cpp embeddings        |
            +-------------------------+    | (Qwen3-Embedding-0.6B)      |
                                           +-----------------------------+
              k3s (single node) · Cilium (kube-proxy replacement, Hubble)
                     Ubuntu Server 26.04 · NVIDIA 595 open driver
```

## What's in the stack

| Layer | Choice | Why |
|---|---|---|
| OS | Ubuntu Server 26.04 | |
| Kubernetes | k3s v1.37 (single node) | User namespaces (`hostUsers: false`) are GA, so the agent's root isn't host root |
| Network | Cilium 1.19 with kube-proxy replacement and Hubble | Default-deny policies plus visibility into drops |
| Inference | vLLM v0.34.0 | PagedAttention, continuous batching, prefix caching, chunked prefill, tensor parallel |
| Model | Qwen3.6-35B-A3B (AWQ 4-bit) | MoE, about 3B active parameters: fast, with tool calling and reasoning |
| Agent | Hermes Agent (Nous Research) | Discord gateway, tools, skills, voice |
| Memory | Honcho v3.5 | Long-term user memory; every LLM role runs on the local model |
| Embeddings | llama.cpp + Qwen3-Embedding-0.6B | CPU only, 1024 dims |
| Voice | faster-whisper `small` + Kokoro v1.0 | Fully offline, about 2 s each on CPU |

Reference performance: about **101 tok/s** single-stream and a **0.86 s** time to
first token on 2× Titan RTX ([details](docs/06-operations.md#benchmarks-reference-rig-baseline)).

## Build guide

| Step | Doc |
|---|---|
| 0 | [Hardware, and adapting to yours](docs/00-hardware.md) |
| 1 | [Ubuntu Server and the data drive](docs/01-ubuntu-and-drives.md) |
| 2 | [NVIDIA driver, persistence mode, container toolkit](docs/02-nvidia.md) |
| 3 | [k3s, Cilium, GPUs in Kubernetes](docs/03-k3s-cilium.md) |
| 4 | [Deploy vLLM, embeddings, Honcho, Hermes, Discord](docs/04-deploy.md) |
| 5 | [Voice](docs/05-voice.md) |
| 6 | [Operations, benchmarks, roadmap](docs/06-operations.md) |
| 7 | [Model update: Qwen4-35B-A3B on llama.cpp (trial)](docs/07-qwen4-llamacpp.md) |
| | [Troubleshooting: every problem hit while building this](docs/troubleshooting.md) |

Lines marked `ADAPT` in the files are the ones to change for different hardware.

## Security model

The agent can run tools, so it is treated as untrusted:

- **No host root, no sudo.** Hermes runs in a user namespace (`hostUsers: false`), so
  root inside the container maps to an unprivileged UID on the host. Agent work runs
  as an unprivileged `hermes` user; all capabilities are dropped except the few the
  image's init needs; `allowPrivilegeEscalation: false`; seccomp `RuntimeDefault`.
- **No cluster access.** No service-account token is mounted.
- **Network fence** (`k8s/41-hermes-netpol.yaml`, default-deny). Hermes can reach
  DNS, vLLM (or the `qwen4-test` trial server), the Honcho API, and the **public**
  internet on the ports Discord needs: TCP 80, 443, 2053, 2083, 2087, 2096, 8443 and
  UDP 1024–65535.
  It can't reach the Kubernetes API, Postgres, Redis, or anything on your LAN.
- **No secrets in git.** Tokens and passwords live in Kubernetes Secrets created by
  `scripts/create-secrets.sh`.
- **Only allow-listed Discord users** can talk to the agent (`DISCORD_ALLOWED_USERS`).
- **Pinned versions.** Images are pinned by digest and the vLLM model by revision.

## Repo layout

```
host/        files that go on the host (/etc/...)
k8s/         manifests, applied in numeric order
images/      the Hermes image (Containerfile + voice scripts)
config/      Hermes config (honcho.json example, config applier)
scripts/     build/import, secrets, config, shell helpers
docs/        the build guide
```

## Credits

Built on [vLLM](https://github.com/vllm-project/vllm),
[Qwen](https://huggingface.co/Qwen),
[Hermes Agent](https://github.com/NousResearch/hermes-agent),
[Honcho](https://github.com/plastic-labs/honcho),
[llama.cpp](https://github.com/ggml-org/llama.cpp),
[faster-whisper](https://github.com/SYSTRAN/faster-whisper),
[kokoro-onnx](https://github.com/thewh1teagle/kokoro-onnx),
[k3s](https://k3s.io) and [Cilium](https://cilium.io).
Each has its own license; check them before redistributing models or images.
