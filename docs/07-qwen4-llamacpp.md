# 07 · Model update: Qwen4-35B-A3B on llama.cpp

> **Status: trial (started 2026-12-05).** Qwen4 is running as the agent's model on the
> reference rig, from test manifests. It is **not yet** the default in `k8s/`. See
> [Before making it permanent](#before-making-it-permanent).

## Why change, and why not vLLM

Qwen released **Qwen4-35B-A3B** on 2026-12-04: the first open-weight Qwen4 model, under
Apache-2.0, in the same size class as Qwen3.6-35B-A3B (35B total, about 3B active per token),
with a native 1M-token context.

vLLM can't serve it on this hardware yet:

- vLLM's day-0 Qwen4 support covers Hopper and Blackwell (and AMD MI350X/MI355X),
  not Turing.
- The official checkpoints are BF16 and FP8. Turing has no bf16 or FP8 support, and BF16
  doesn't fit 2×24 GB.
- Community W4A16 (AWQ/GPTQ-style) builds exist, but vLLM's Qwen4 kernels don't support
  Turing yet, even for those.

**llama.cpp** has supported the architecture since PR #33626 (merged 2026-12-03). Its CUDA
build runs on compute capability 7.5, and Unsloth publishes 4-bit GGUF builds. The
embedding server already runs on llama.cpp, so it isn't a new dependency.

## What changes

| | Before | After |
|---|---|---|
| Model | Qwen3.6-35B-A3B (AWQ 4-bit) | **Qwen4-35B-A3B (Unsloth UD-Q4_K_XL GGUF)** |
| Engine | vLLM v0.34.0 | **llama.cpp `server-cuda`** |
| Served name | `qwen3.6-35b` | `qwen4-35b` |
| Context per conversation | 131K | **262K** |
| Parallel requests | up to 8 | **2 slots** |
| Speculative decoding | none | **MTP** (built into the model file) |

## Architecture notes that matter for serving

- **Hybrid attention:** 10 repeats of 3 Gated DeltaNet (linear) layers plus 1 Qwen
  Sparse Attention layer. Only the 10 sparse-attention layers keep a growing KV cache,
  so long context is cheap in GPU memory.
- **N-gram ("engram") embedding table:** about 20B extra parameters, shipped as a
  **separate 11 GB file**. It is a lookup table, so it stays in **system RAM**
  (`-ot per_layer_token_embd=CPU`), not on the GPUs.
- **MTP head:** built into the first GGUF file. It loads only when speculative
  decoding is enabled (otherwise the log shows harmless `unused tensor blk.40.*` warnings).
- **Multimodal, but text-only here:** the model accepts image and video input, but this
  setup doesn't serve vision — no `mmproj` GGUF is downloaded or mounted.

## Model files

`unsloth/Qwen4-35B-A3B-GGUF`, quant **UD-Q4_K_XL** (36 GB download):

| File | Size | Lives in |
|---|---|---|
| `Qwen4-35B-A3B-UD-Q4_K_XL-00001-of-00002.gguf` | 24.7 GB | GPUs (model and MTP head) |
| `Qwen4-35B-A3B-UD-Q4_K_XL-00002-of-00002.gguf` | 11.5 GB | system RAM (n-gram table) |

Downloaded by a one-off Job ([`k8s/test/qwen4-download.yaml`](../k8s/test/qwen4-download.yaml))
into a separate `qwen4-models` PVC (`local-path-retain`, 100Gi). The download needs no
downtime:

```bash
kubectl apply -f k8s/test/qwen4-download.yaml
kubectl -n ai wait --for=condition=complete job/qwen4-download --timeout=2h
```

The Job runs:

```bash
hf download unsloth/Qwen4-35B-A3B-GGUF --include "*UD-Q4_K_XL*" \
  --revision 85a51187d937d87d799be9a10fa30732ee31432c \
  --local-dir /models/unsloth-Qwen4-35B-A3B-GGUF
```

## Server configuration (trial)

Image `ghcr.io/ggml-org/llama.cpp:server-cuda` (**not yet pinned by digest**), 2 GPUs,
`runtimeClassName: nvidia`, in [`k8s/test/qwen4-llamacpp.yaml`](../k8s/test/qwen4-llamacpp.yaml).
The arguments:

| Flag | Value | Why |
|---|---|---|
| `-m` | first GGUF file | llama.cpp finds the second file by its name |
| `--alias` | `qwen4-35b` | the model name clients use |
| `-ngl` | `99` | every layer on the GPUs |
| `--split-mode` | `layer` | layers split across both cards (PCIe, no NVLink) |
| `-fa` | `on` | flash attention; also required for a quantized V cache |
| `--jinja` | | the model's own chat template: tool calls and thinking |
| `-c` / `--parallel` | `524288` / `2` | 2 slots × **262K** each |
| `-ctk` / `-ctv` | `q8_0` | 8-bit KV cache: twice the context at about the same memory |
| `-b` / `-ub` | `4096` / `2048` | bigger prompt chunks: prefill went from 949 to about 3,100 tok/s (repetitive text; see finding 3) |
| `--spec-type` / `--spec-draft-n-max` | `draft-mtp` / `2` | MTP speculative decoding: +21% generation speed |
| `--load-mode` / `--lazy-mode` | `mmap` / `off` | load everything at startup, not on first use |
| `-ot` | `per_layer_token_embd=CPU` | keep the n-gram table in system RAM |
| `--temp` `--top-p` `--top-k` `--min-p` | `1.0` `0.95` `20` `0.0` | Qwen's recommended thinking-mode sampling |
| `--metrics` | | Prometheus metrics at `/metrics` |

GPU memory with these settings: **GPU0 about 18.1 GB, GPU1 about 22.6 GB** of 24 GB. That's
tight on GPU1 but fixed: llama.cpp reserves everything at startup, so usage doesn't grow
with conversation length.

## Results (reference rig, 2× Titan RTX)

| Test | Qwen3.6 on vLLM | **Qwen4 on llama.cpp** |
|---|---|---|
| Generation, single stream | about 101 tok/s | **98–101 tok/s** (MTP on; 83–84 without) |
| Prefill, 9.2K tokens (repetitive text) | n/a | 3,100 tok/s (3.0 s) |
| Prefill, 66K tokens (varied text) | n/a | **2,098 tok/s (31 s)** |
| Hermes first message (41K-token prompt), warm | n/a | about 20 s (estimated from the 66K run) |
| Hermes follow-up turn | n/a | 0.7 s prefill (prompt cache hit) |
| Tool calling (`get_weather` test) | ✅ | ✅ correct call, `finish_reason: tool_calls` |
| MTP draft acceptance | n/a | 52–61% (mean 2.1 tokens per step) |

## Findings and gotchas

1. **The n-gram file must be in RAM.** With the file cold on disk, Hermes's first
   41K-token prompt took **111 s (368 tok/s)**. With the file in the page cache, varied text
   prefills at **about 2,100 tok/s**. After a reboot, warm it up:

   ```bash
   sudo sh -c 'cat /data/k3s-storage/*qwen4-models*/unsloth-Qwen4-35B-A3B-GGUF/UD-Q4_K_XL/*00002-of-00002.gguf > /dev/null'
   ```

   (`sudo fincore <file>` from `util-linux-extra` shows how much is cached.)
2. **The first requests after a start are slow** while lazy-loaded pieces and GPU kernels
   warm up. `--lazy-mode off` moves most of that into startup.
3. **Repetitive benchmark text overstates prefill:** 3,100 tok/s on one repeated sentence,
   versus 2,100 tok/s on varied text. Benchmark with real text.
4. **Hermes's prompt is about 41K tokens** (system prompt, tool definitions, 44 skills, memory).
   Each new conversation pays for it once; trimming unused skills and toolsets shortens
   the first-message wait.
5. **MTP:** at 52–61% acceptance, `--spec-draft-n-max 2` beats 3.
6. **Hermes model switch:** `/model <name>` alone doesn't persist; use
   **`/model qwen4-35b --global`**, which saves to `config.yaml`. Re-run it after changing
   the server's context size so Hermes picks up the new limit.
7. **The network policy matches pod labels, not Services.** Pointing the `vllm` Service at
   a new pod also needs a Hermes egress rule for that pod's label.

## Trial switch-over (as done on the reference rig)

The existing `vllm` Service is pointed at the new server, so Hermes and Honcho keep the
same address (`http://vllm:8000/v1`) and only the model name changes.

The download Job under [Model files](#model-files) must have completed first.

```bash
# vLLM off, Qwen4 server on
kubectl -n ai scale deploy/vllm --replicas=0
kubectl apply -f k8s/test/qwen4-llamacpp.yaml

# Wait for the Qwen4 pod. If this fails, run the rollback below instead of continuing.
kubectl -n ai rollout status deploy/qwen4-test --timeout=15m
```

Next, let Hermes reach the new pod. Pick one of these, depending on your live policy:

- **Live policy is a stock version of this repo's policy** (the reference rig; no rules added or
  edited by hand): the checked-in policy allows `app: qwen4-test`, so apply it:

  ```bash
  kubectl apply -f k8s/41-hermes-netpol.yaml
  ```

- **Live policy has rules you added or edited by hand:** don't apply the file. `kubectl apply`
  replaces the policy's whole egress list and would undo those changes. Append just the trial rule
  instead, once (running it again adds a duplicate rule):

  ```bash
  kubectl -n ai patch cnp hermes --type=json -p '[{"op":"add","path":"/spec/egress/-","value":{"toEndpoints":[{"matchLabels":{"app":"qwen4-test"}}],"toPorts":[{"ports":[{"port":"8000","protocol":"TCP"}]}]}}]'
  ```

Then route the `vllm` Service and Honcho to the new server. The chain stops at the first failure,
including when no live egress rule allows `app: qwen4-test` on TCP 8000 or Hermes can't actually
reach the trial server's `/health`. In that case fix the policy step, or run the rollback:

```bash
# One line per egress rule: its app labels, then its ports, e.g. "vllm qwen4-test ports=8000/TCP"
kubectl -n ai get cnp hermes \
    -o jsonpath='{range .spec.egress[*]}{.toEndpoints[*].matchLabels.app}{" ports="}{range .toPorts[*].ports[*]}{.port}/{.protocol}{" "}{end}{"\n"}{end}' \
    | grep -Eq '(^| )qwen4-test( [^=]*)? ports=(.* )?8000/TCP ' \
  && for try in 1 2 3 4 5 6; do   # up to 30 s for Cilium to enforce a just-changed policy
       kubectl -n ai exec deploy/hermes -- /opt/hermes/.venv/bin/python -c \
         "import urllib.request as u; u.urlopen('http://qwen4-test:8000/health', timeout=5)" && break
       sleep 5; false
     done \
  && kubectl -n ai patch svc vllm -p '{"spec":{"selector":{"app":"qwen4-test"}}}' \
  && kubectl -n ai get cm honcho-env -o yaml | sed 's/qwen3\.6-35b/qwen4-35b/g' | kubectl apply -f - \
  && kubectl -n ai rollout restart deploy/honcho-api \
  && kubectl -n ai rollout restart deploy/honcho-deriver \
  || { echo "Stopped: Hermes can't reach qwen4-test, or a routing step failed"; false; }
```

The first `patch` routes the `vllm` Service to the Qwen4 pod; the rest point every Honcho role at
`qwen4-35b`.

Then, in Discord: `/model qwen4-35b --global`.

**While the trial runs,** don't re-apply `k8s/31-honcho-config.yaml`, and don't run
`scripts/hermes-apply-config.sh`. Each one sends Honcho or Hermes back to `qwen3.6-35b`. If you
must run one, redo the matching step above (and `/model qwen4-35b --global`) right after.
Re-applying `k8s/41-hermes-netpol.yaml` is safe as long as the live policy matches git: it allows
both `app: vllm` and `app: qwen4-test`.

**Rollback to Qwen3.6:**

```bash
kubectl -n ai patch svc vllm -p '{"spec":{"selector":{"app":"vllm"}}}'
kubectl -n ai get cm honcho-env -o yaml | sed 's/qwen4-35b/qwen3.6-35b/g' | kubectl apply -f -
kubectl -n ai delete deploy qwen4-test
kubectl -n ai scale deploy/vllm --replicas=1 && kubectl -n ai rollout status deploy/vllm
kubectl -n ai rollout restart deploy/honcho-api
kubectl -n ai rollout restart deploy/honcho-deriver
```

Then `/model qwen3.6-35b --global` in Discord. The `app: qwen4-test` egress rule in
`k8s/41-hermes-netpol.yaml` can stay: with no `qwen4-test` pod it matches nothing. If you appended
the rule with the patch instead, remove it from the live policy after the trial
(`kubectl -n ai edit cnp hermes`, delete the egress entry whose only endpoint is `app: qwen4-test` and whose only port is
TCP 8000).

## Before making it permanent

- [ ] Decide after real use: answer quality, tool use, voice latency, memory
- [ ] New `k8s/10-llm.yaml` (llama.cpp) replacing `k8s/10-vllm.yaml`; keep the vLLM file in
      `k8s/archive/` for when vLLM supports Turing
- [ ] Pin `llama.cpp:server-cuda` and the download Job's `python` image by digest
      (the model revision and `huggingface_hub` version are already pinned in
      `k8s/test/qwen4-download.yaml`)
- [ ] Startup/liveness probes like `k8s/10-vllm.yaml` (the trial Deployment has only a
      readiness probe)
- [ ] **Init container that reads the n-gram file into the page cache** at every pod start
- [ ] Rename the Service and labels properly (no `qwen4-test`; no re-pointed `vllm` Service)
- [ ] Hermes network policy: replace the `app: qwen4-test` rule in `k8s/41-hermes-netpol.yaml` with the final label
- [ ] `k8s/31-honcho-config.yaml`: model names → `qwen4-35b`
- [ ] `config/hermes/apply_config.py`: `model.default` → `qwen4-35b`
- [ ] Consider more slots (`--parallel 3–4`) if Hermes and Honcho queue behind each other
- [ ] Trim Hermes skills/toolsets to shrink the 41K-token prompt
- [ ] Update the README stack table, `docs/00-hardware.md` (Turing notes) and `docs/06-operations.md` benchmarks

## References

- [Model card](https://huggingface.co/Qwen/Qwen4-35B-A3B)
- [vLLM day-0 support (Hopper/Blackwell)](https://vllm.ai/blog/2026-12-04-qwen4-35b-a3b)
- [Unsloth run guide (GGUF, engram, MTP)](https://unsloth.ai/docs/models/qwen4)
- [Community 2× RTX 3090 vLLM recipe (Ampere, W4A16)](https://github.com/lulakien/qwen4-35b-a3b-2x3090)
- [llama.cpp Qwen4 support (PR #33626)](https://github.com/ggml-org/llama.cpp/pull/33626)
