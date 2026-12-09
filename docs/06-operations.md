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

### Upgrading to v1.0.0 (image `2.3.0-1`)

The base image is Hermes v1.0.0, git commit `2e0157dd930767521e3f9ed1a7f61a7b59a0576d`,
pinned by digest. The Kokoro, Whisper, Opus and ffmpeg layers are unchanged.
What the [v1.0.0 release notes](https://github.com/NousResearch/hermes-agent/releases/tag/v1.0.0)
mean for this setup:

| Release note | Effect here |
|---|---|
| Honcho memory plugin: the plugin catalog now pins 1.3.0 | Needs `honcho-ai` 2.5 or later and Honcho server v3.1 or later. The image now bakes `honcho-ai==2.5.1`, which the installed 1.2.0 plugin also accepts; the server is v3.5. The plugin lives on the data volume, so a new image doesn't update it (see below). |
| Config migration 57 removes the subagent step cap: `delegation.max_iterations` goes from 250 to unlimited | This repo doesn't set the key, so delegated subagents lose their 250-step cap and can hold the shared vLLM for longer. To keep the cap, set it after the rollout (the migration deletes a 250 it finds on first start): `H 'hermes config set delegation.max_iterations 250'`. `apply_config.py` only writes `model`, `memory`, `stt` and `tts`, so it keeps the setting. Command-type TTS/STT providers work as before. |
| Slash commands merged: `/reload-mcp` and `/reload-skills` became `/reload mcp` and `/reload skills`; `/heartbeat` moved into `/loop` | Use the new names in Discord. Nothing in this repo calls the old ones. |
| Feishu/Lark, Weixin, QQ Bot, DingTalk, WeCom, Yuanbao, ByteRover and RetainDB moved out of core into plugins | Not used. Discord is still in the image. On first start, though, the image downloads its default plugins from GitHub into the data volume and enables them: `google`, `hermes-mobile-app-connector`, `qqbot` and `weixin`. None of them has credentials here, so they stay idle. To turn them off for good (Hermes remembers the choice across updates), run `H 'hermes plugins disable <name>'` for each, then restart the pod. |
| Generic webhooks: the old body-only `X-Webhook-Signature` header is rejected with 401 | No webhook platform is enabled. If you add one, senders must use `X-Webhook-Signature-V2` plus `X-Webhook-Timestamp`. |
| Unattended turns (cron, webhook, Kanban wake) refuse merges, releases, GitHub API writes and pushes to `main`/`master` | No effect today: the pod has no GitHub credentials and no scheduled jobs. Any future automated job must open a PR instead of pushing to `main`. Don't turn on `/yolo` to get around it. |
| `dashboard.sessions` defaults to the gateway; new installs start at login | Not used: the pod runs `gateway run` with no dashboard. Docker installs are unchanged. |

After the rollout, check that Hermes still loads the memory plugin:

```bash
kubectl -n ai logs deploy/hermes --since=10m | grep -iE "honcho|memory|voice|error"
```

The logs don't prove voice works, so test it live: join a voice channel, run `/voice join`,
say something, and wait for the spoken reply. Then run `/voice leave`. If the join times out,
see [troubleshooting](troubleshooting.md).

Once you've decided to keep v1.0.0, update the Honcho plugin. The update rewrites
`honcho.json`, and the older images can't load plugin 1.3.0 (it needs `honcho-ai` 2.5; they
have 2.2.0), so back up the plugin, its installer record and `honcho.json` first. The backup
stops at the first error, and refuses to run if a backup already exists, so a retry can't overwrite
the 1.2.0 copy. Then check whether the profile opted out of saving messages:

```bash
H 'set -e; B=/opt/data/honcho-1.2.0-backup; test ! -e $B; T=$(mktemp -d /opt/data/.honcho-backup.XXXXXX)
cp -a /opt/data/plugins/honcho $T/plugin
cp -a /opt/data/honcho.json $T/honcho.json
/opt/hermes/.venv/bin/python -c "import json, pathlib; m = json.loads(pathlib.Path(\"/opt/data/plugins/.install-metadata.json\").read_text()); pathlib.Path(\"$T/record.json\").write_text(json.dumps(m[\"honcho\"]))"
mv $T $B; echo backup OK'
H 'test -r /opt/data/honcho.json && { grep saveMessages /opt/data/honcho.json || echo "saveMessages not set"; }'
```

Continue only if the first command prints `backup OK` and the second prints a result. A failed
backup leaves only a temporary `/opt/data/.honcho-backup.*` directory; delete it before retrying.

Plugin 1.3.0 removes `saveMessages`, so a profile with `"saveMessages": false` starts saving
every message to Honcho. If it's set to `false` and you want to keep that, don't update.

`update` installs whatever the live catalog pins now, which can be newer than the 1.3.0 reviewed
here. This block updates and restarts only if the `Latest` column for `honcho` shows
`b36280b3f83aa12b53b81b04dd66c95a4e7a2143`:

```bash
if H 'COLUMNS=200 hermes plugins check-updates' | grep honcho \
    | grep -q b36280b3f83aa12b53b81b04dd66c95a4e7a2143; then
  H 'hermes plugins update honcho' && kubectl -n ai rollout restart deploy/hermes \
    && kubectl -n ai rollout status deploy/hermes --timeout=5m
else
  echo "The catalog pin changed: don't update"
fi
```

Once the rollout finishes, `H 'hermes plugins list' | grep honcho` must show 1.3.0 (before that, `H` can still reach the old pod). If it doesn't,
restore the backup (below).

1.3.0 doesn't upload `MEMORY.md`, `USER.md` or `SOUL.md` again. It marks an existing install
as already uploaded and only uploads them for a new profile.

To undo the plugin update (before an image rollback, or if 1.3.0 misbehaves), restore the backups.
First set `RESTORE` in your shell:

```bash
RESTORE='set -e; B=/opt/data/honcho-1.2.0-backup; P=/opt/data/plugins/.install-metadata.json
test -d $B/plugin; test -f $B/honcho.json; test -f $B/record.json
/opt/hermes/.venv/bin/python -c "import json, pathlib; p = pathlib.Path(\"$P\"); m = json.loads(p.read_text()); m[\"honcho\"] = json.loads(pathlib.Path(\"$B/record.json\").read_text()); pathlib.Path(\"$P.tmp\").write_text(json.dumps(m, indent=2))"
rm -rf /opt/data/honcho-plugin.restore; cp -a $B/plugin /opt/data/honcho-plugin.restore
cp -a $B/honcho.json /opt/data/honcho.json.restore
rm -rf /opt/data/plugins/honcho; mv /opt/data/honcho-plugin.restore /opt/data/plugins/honcho
mv /opt/data/honcho.json.restore /opt/data/honcho.json; mv $P.tmp $P
echo restore OK'
```

The restore checks and stages every file before it replaces anything, and it only replaces
Honcho's entry in the installer record, so the other plugins keep theirs.

If the Hermes pod is running, restore through it and restart:

```bash
H "$RESTORE" && kubectl -n ai rollout restart deploy/hermes \
  && kubectl -n ai rollout status deploy/hermes --timeout=5m
```

If the pod won't start (for example, 1.3.0 crashes it), `H` has nothing to exec into. Stop
Hermes and run the restore in a temporary pod that mounts the same volume. It runs as the
`hermes` user (UID 10000, the owner of `/opt/data`), with the same user namespace and
seccomp profile as the Deployment, no capabilities, and `sleep` instead of the gateway:

```bash
kubectl -n ai scale deploy/hermes --replicas=0
kubectl -n ai wait --for=delete pod -l app=hermes --timeout=2m
kubectl -n ai run hermes-restore --restart=Never --image=localhost/hermes-agent-honcho:2.3.0-1 \
  --overrides='{"spec":{"hostUsers":false,"automountServiceAccountToken":false,"enableServiceLinks":false,
    "securityContext":{"runAsUser":10000,"runAsGroup":10000,"seccompProfile":{"type":"RuntimeDefault"}},
    "containers":[{"name":"hermes-restore","image":"localhost/hermes-agent-honcho:2.3.0-1",
      "imagePullPolicy":"Never","command":["sleep","3600"],
      "securityContext":{"allowPrivilegeEscalation":false,"capabilities":{"drop":["ALL"]}},
      "volumeMounts":[{"name":"data","mountPath":"/opt/data"}]}],
    "volumes":[{"name":"data","persistentVolumeClaim":{"claimName":"hermes-data"}}]}}'
kubectl -n ai wait --for=condition=Ready pod/hermes-restore --timeout=2m
kubectl -n ai exec hermes-restore -- sh -c "$RESTORE"
kubectl -n ai delete pod hermes-restore --wait
kubectl -n ai scale deploy/hermes --replicas=1
kubectl -n ai rollout status deploy/hermes --timeout=5m
```

Scale Hermes back up only after `restore OK`. If the restore fails, the live files are
unchanged, so fix the cause before you start Hermes again.

**Rollback** to the v0.23.6 image. Before upgrading, note the tag the running pod uses and
check that k3s still has it (the Deployment uses `imagePullPolicy: Never`, so a pruned tag
can't come back):

```bash
kubectl -n ai get pods -l app=hermes -o jsonpath='{.items[*].spec.containers[0].image}{"\n"}'
kubectl get nodes -o jsonpath='{.items[*].status.images[*].names}' | tr ' ' '\n' \
  | grep -o 'localhost/hermes-agent-honcho:[^",]*' | sort -u
```

If the second list still has the running tag, roll back to it: use it in place of `2.2.0-5` in
the commands below. If it's gone, rebuild `2.2.0-5`, the last image built before this upgrade, and
roll back to that. The build script builds whatever Containerfile is next to it, so build from
the last commit before this upgrade, not from your current checkout, and check the version:

```bash
SRC=$(mktemp -d)
curl -fsSL -o "$SRC/src.tar.gz" \
  https://github.com/CJDaigle/My-AI-Agent/archive/82c7029f83b124d063885380304b89fbacd9c977.tar.gz \
  && tar -xzf "$SRC/src.tar.gz" -C "$SRC" \
  && "$SRC/My-AI-Agent-82c7029f83b124d063885380304b89fbacd9c977/scripts/build-hermes-image.sh" 2.2.0-5
sudo k3s ctr run --rm localhost/hermes-agent-honcho:2.2.0-5 vercheck \
  /opt/hermes/.venv/bin/hermes --version
```

The version must be v0.23.6. If you updated the Honcho plugin to 1.3.0, restore the 1.2.0 backup first
(see above): the older image's `honcho-ai` 2.2.0 can't load 1.3.0.

```bash
kubectl -n ai set image deploy/hermes hermes=localhost/hermes-agent-honcho:2.2.0-5
kubectl -n ai rollout status deploy/hermes
```

The general form is `kubectl -n ai set image deploy/hermes hermes=<registry>/hermes:2.2.0-5`.
This rig builds images locally, so `<registry>/hermes` is `localhost/hermes-agent-honcho`.
Also set `image:` in `k8s/40-hermes.yaml` to the tag you rolled back to (`2.2.0-5`, or the
retained tag you used instead), or the next apply rolls forward again.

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
