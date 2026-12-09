# 04 · Deploy the stack

Run from the repo root on the node. Apply the files in numeric order.

```bash
cat scripts/bashrc-snippet.sh >> ~/.bashrc && source ~/.bashrc
kubectl apply -f k8s/00-base.yaml
```

## 1. vLLM (the model)

The first start downloads about 20 GB, so allow downloads once:

```bash
sed -i '/HF_HUB_OFFLINE/{n;s/"1"/"0"/}' k8s/10-vllm.yaml
kubectl apply -f k8s/10-vllm.yaml
kubectl -n ai logs -f deploy/vllm        # wait for "Application startup complete"
```

The first start takes a while: download, then weight loading, then kernel and
CUDA-graph compilation (cached on the PVC for later starts). Once it's up, switch
back to offline mode:

```bash
sed -i '/HF_HUB_OFFLINE/{n;s/"0"/"1"/}' k8s/10-vllm.yaml
kubectl apply -f k8s/10-vllm.yaml
```

Test:

```bash
kubectl -n ai run curl --rm -i --restart=Never --image=curlimages/curl -- \
  -s http://vllm:8000/v1/chat/completions -H 'Content-Type: application/json' \
  -d '{"model":"qwen3.6-35b","messages":[{"role":"user","content":"Say OK"}],"max_tokens":200}'
```

Look for this line in the startup log; it shows how many tokens fit in the KV cache:

```
GPU KV cache size: 663,616 tokens ... Maximum concurrency for 131,072 tokens per request: 5.06x
```

## 2. Embedding server

```bash
kubectl apply -f k8s/20-embed.yaml
kubectl -n ai rollout status deploy/embed
kubectl -n ai run curl --rm -i --restart=Never --image=curlimages/curl -- \
  -s http://embed:8080/v1/embeddings -H 'Content-Type: application/json' \
  -d '{"input":"hello","model":"qwen3-embedding"}' | head -c 300; echo
```

## 3. Secrets

Create a Discord application first (section 6 below) so you have the bot token.

```bash
DISCORD_BOT_TOKEN='...' DISCORD_ALLOWED_USERS='<your numeric user id>' scripts/create-secrets.sh
```

## 4. Honcho (memory)

```bash
kubectl apply -f k8s/30-honcho-data.yaml
kubectl -n ai rollout status statefulset/postgres
kubectl apply -f k8s/31-honcho-config.yaml
kubectl apply -f k8s/32-honcho-bootstrap.yaml
kubectl -n ai logs -f job/honcho-bootstrap      # ends with: BOOTSTRAP_OK
kubectl apply -f k8s/33-honcho.yaml
kubectl -n ai rollout status deploy/honcho-api
kubectl -n ai rollout status deploy/honcho-deriver
```

> **`32-honcho-bootstrap.yaml`: fresh installs only.** Do not re-run on a working system without a database backup. The Job is one-time, and `configure_embeddings.py` rewrites the stored vector columns.

Confirm that no role still points at a cloud model:

```bash
kubectl -n ai get cm honcho-env -o yaml | grep -iE "gpt|gemini|claude" || echo "all local"
```

## 5. Hermes (the agent)

```bash
scripts/build-hermes-image.sh 2.3.0-1
kubectl apply -f k8s/40-hermes.yaml -f k8s/41-hermes-netpol.yaml
kubectl -n ai rollout status deploy/hermes
```

On first start the data volume is world-writable, and Hermes refuses to run its
control files from it (`unsafe_control_permissions`). Lock it down once:

```bash
kubectl -n ai exec deploy/hermes -- sh -c 'chown hermes:hermes /opt/data && chmod 0750 /opt/data'
```

Point Hermes at vLLM, Honcho, and the local voice tools:

```bash
cp config/hermes/honcho.json.example config/hermes/honcho.json   # set peerName to your name
scripts/hermes-apply-config.sh
H 'hermes memory status'
```

Check the confinement:

```bash
H 'id; sudo -n true 2>&1 | head -1'                         # uid=10000(hermes); no sudo
kubectl -n ai exec deploy/hermes -- cat /proc/self/uid_map  # container root maps to a high host UID
kubectl -n ai exec deploy/hermes -- sh -c 'ls /var/run/secrets/kubernetes.io 2>&1'   # no token
```

## 6. Discord

1. At https://discord.com/developers/applications, create an application, then go
   to **Bot**: copy the token and turn on the **Message Content Intent**.
   **Never screenshot the Bot or OAuth2 pages unblurred**, because the token and
   client secret are shown there.
2. Invite the bot with voice permissions (replace `<CLIENT_ID>`):
   ```
   https://discord.com/oauth2/authorize?client_id=<CLIENT_ID>&scope=bot+applications.commands&permissions=309240908864
   ```
3. In a server text channel:
   - `/sethome`: makes this the bot's home channel (a private `#hermes` channel works well)
   - `/voice tts`: posts spoken replies as voice clips in text chat
   - Join a voice channel, then `/voice join`: live voice conversation (see [05 · Voice](05-voice.md))

Next: [05 · Voice](05-voice.md)
