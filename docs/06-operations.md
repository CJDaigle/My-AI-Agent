# 06 · Operations

## Health at a glance

```bash
kubectl -n ai get pods
nvidia-smi
kubectl -n ai logs deploy/hermes --since=10m | grep -ivE "api_server|install out of sync"
```

## Benchmarks (reference rig, baseline)

vLLM v0.34.0, Qwen3.6-35B-A3B-AWQ, TP=2 over PCIe, default MoE kernel config
(no tuned config exists for `TITAN_RTX` yet):

| Test | Result |
|---|---|
| Single stream decode | about **101 tok/s** (TPOT 9.87 ms) |
| Time to first token, 1K-token prompt | **0.86 s** |
| 4 concurrent streams | **166 tok/s** total |
| KV cache at 131K context | 663,616 tokens (5.06× concurrency) |

Reproduce with vLLM's benchmark client from inside the vLLM pod:

```bash
kubectl -n ai exec deploy/vllm -- vllm bench serve --backend openai-chat \
  --base-url http://127.0.0.1:8000 --endpoint /v1/chat/completions \
  --model qwen3.6-35b --tokenizer QuantTrio/Qwen3.6-35B-A3B-AWQ \
  --dataset-name random --random-input-len 1024 --random-output-len 256 \
  --num-prompts 16 --max-concurrency 1
```

## Updating Hermes

1. Change the base image digest in `images/hermes/Containerfile`. Pin the digest;
   don't track `:stable`.
2. `scripts/build-hermes-image.sh <new-tag>`
3. Update `image:` in `k8s/40-hermes.yaml`, then `kubectl apply -f k8s/40-hermes.yaml`.
4. Keep the previous tag in k3s for rollback. Prune older ones with
   `sudo k3s ctr images rm localhost/hermes-agent-honcho:<old-tag>`.

The startup warning `install out of sync (pnpm: not installed or outdated)` is harmless.
So is the API-server warning about a "local (unsandboxed)" terminal backend: the pod
*is* the sandbox here (user namespace, no sudo, no Kubernetes token, network fence).

## Honcho memory notes

- The deriver processes conversations in batches, so new facts appear in memory after
  a short delay. `H 'hermes memory status'` shows the state.
- Database counts:
  ```bash
  kubectl -n ai exec statefulset/postgres -- psql -U honcho -d honcho -c \
    "select (select count(*) from messages) messages, (select count(*) from documents) documents;"
  ```

## Backups

Everything stateful is under `/data/k3s-storage` (local-path-retain PVs):
`hermes-data` (agent config, sessions, skills), `postgres` (memory), `models` and
`embed-models` (re-downloadable). Back up at least the Postgres and Hermes volumes:

```bash
kubectl -n ai exec statefulset/postgres -- pg_dump -U honcho -Fc honcho > honcho-$(date +%F).dump
```

## Roadmap / ideas

- **Qwen4-35B-A3B on llama.cpp:** on trial, see [07](07-qwen4-llamacpp.md).
- **Faster voice:** turn off Qwen's thinking for voice replies.
- **Network policies for the rest of the stack:** vLLM accepts traffic from Hermes and
  Honcho only, with no egress. Postgres, Redis and embed accept traffic from Honcho only.
- **MoE kernel tuning** for `TITAN_RTX`, then re-benchmark.
- **Monitoring:** Prometheus + Grafana + DCGM exporter.
- **NVLink bridge** (3-slot, Titan RTX) to speed up tensor-parallel.
