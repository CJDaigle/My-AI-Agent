# 00 · Hardware

## Reference build

| Part | Reference rig | Notes |
|---|---|---|
| Motherboard | ASUS Prime X299-A II | Update BIOS and Intel ME before installing the OS |
| CPU | Intel i9-10900X (10C/20T) | Runs speech-to-text (Whisper) and the embedding model |
| RAM | 128 GB | Generous; 64 GB is workable |
| GPUs | 2× NVIDIA Titan RTX, 24 GB each (Turing, SM 7.5) | No NVLink; the cards talk over PCIe (`nvidia-smi topo -m` shows `NODE`) |
| OS drive | Samsung 990 EVO 2 TB NVMe | Ubuntu Server 26.04 |
| Data drive | Kingston 1 TB NVMe, mounted at `/data` | Models, Postgres, Hermes data |
| Other | WD Green (Windows 11), Seagate (unused) | Not part of the stack |

## What the hardware decides

- **Model size and context.** Qwen3.6-35B-A3B in 4-bit AWQ, split across both cards
  (`--tensor-parallel-size=2`), fits a 131K context with about 660K tokens of KV cache.
- **Turing limits (Titan RTX, RTX 20xx, Quadro RTX).** vLLM uses its Triton attention
  backend (no FlashAttention 2/3, FlashInfer is gated), fp16 only (no bf16), and no
  FP8 KV cache. Everything in `k8s/10-vllm.yaml` is chosen to work within that.
- **No NVLink.** Tensor parallel runs over PCIe. It works fine for one user. A 3-slot
  Titan RTX NVLink bridge matches the reference rig's slot spacing if you want to add one.
  "GPU unlock" drivers and P2P patches aren't worth it here: the Titan RTX already does
  fp16 with fp32 accumulate at full rate, and the Turing P2P patches are experimental and need Secure Boot off.

## Adapting to other hardware

| Your hardware | What to change |
|---|---|
| **Ampere or newer** (RTX 30xx/40xx/50xx, A-series) | You can drop `--dtype=float16` (bf16 is fine), and vLLM will pick FlashAttention/FlashInfer itself. FP8 KV cache (`--kv-cache-dtype=fp8`) roughly doubles context capacity. |
| **One 24 GB GPU** | Use `--tensor-parallel-size=1`, a smaller model, or a much smaller `--max-model-len`. 35B-A3B AWQ is about 20 GB of weights, which leaves little room for KV cache on one 24 GB card. |
| **One 48 GB+ GPU** | `--tensor-parallel-size=1`; keep everything else. |
| **Different data drive path** | Change `default-local-storage-path` in `host/k3s/config.yaml`. |
| **Fewer CPU cores** | Lower `--threads` in `k8s/20-embed.yaml` and `cpu_threads` in `images/hermes/whisper_stt.py`. |

## Before installing the OS

Update the motherboard BIOS and Intel Management Engine firmware to the latest
versions from the board vendor. In the BIOS, enable **Above 4G Decoding**, and use
UEFI boot. Then install the OS (next doc).
