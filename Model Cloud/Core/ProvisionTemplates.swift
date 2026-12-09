import Foundation

/// Files written into the user's provisioned GitHub repository (model-cloud/).
/// These are the real workflows and runtime the app dispatches and talks to.
enum ProvisionTemplates {

    static var files: [String: String] {
        var d = workflows
        d.merge(runtimeFiles) { _, new in new }
        return d
    }

    static let workflows: [String: String] = [
        ".github/workflows/provision.yml": #"""
        name: Provision Model Cloud
        on:
          workflow_dispatch:
        permissions:
          contents: write
        jobs:
          provision:
            runs-on: ubuntu-latest
            timeout-minutes: 20
            steps:
              - uses: actions/checkout@v4
              - uses: actions/setup-python@v5
                with: { python-version: "3.12" }
              - name: Install core dependencies
                run: pip install -r runtime/requirements-core.txt
              - name: Validate runtime code
                run: python -m compileall -q runtime scripts
              - name: Environment report
                run: |
                  mkdir -p status
                  python3 - <<'PY'
                  import json, platform, shutil, os
                  disk = shutil.disk_usage(".")
                  report = {
                    "provisioned": True,
                    "python": platform.python_version(),
                    "cpu": os.cpu_count(),
                    "disk_free_gb": round(disk.free/1e9, 2),
                    "runner": "github-hosted (ephemeral)",
                  }
                  open("status/provision.json","w").write(json.dumps(report, indent=2))
                  print(json.dumps(report, indent=2))
                  PY
                  cat status/provision.json >> "$GITHUB_STEP_SUMMARY"
              - name: Commit provision status
                run: |
                  git config user.name "model-cloud-bot"
                  git config user.email "bot@model-cloud.invalid"
                  git add status/provision.json || true
                  git diff --cached --quiet || git commit -m "Model Cloud: provision status"
                  git push || true
        """#,

        ".github/workflows/install-model.yml": #"""
        name: Install Model
        on:
          workflow_dispatch:
            inputs:
              model_id: { description: "Hugging Face model id", required: true, type: string }
              quantization: { description: "Quantization label", required: true, type: string, default: "Q4_K_M" }
              format: { description: "GGUF or Safetensors", required: true, type: string, default: "GGUF" }
        permissions:
          contents: write
        jobs:
          install:
            runs-on: ubuntu-latest
            timeout-minutes: 120
            steps:
              - uses: actions/checkout@v4
              - uses: actions/setup-python@v5
                with: { python-version: "3.12" }
              - name: Install downloader
                run: pip install -r runtime/requirements-core.txt
              - name: Restore model cache (10 GB repo cache limit applies)
                uses: actions/cache@v4
                with:
                  path: ~/.cache/huggingface
                  key: hf-${{ inputs.model_id }}-${{ inputs.quantization }}
              - name: Check disk budget
                run: df -h && free -h
              - name: Download and verify model
                env:
                  HF_TOKEN: ${{ secrets.HF_TOKEN }}
                run: |
                  python runtime/model_manager.py install \
                    --model "${{ inputs.model_id }}" \
                    --quantization "${{ inputs.quantization }}" \
                    --format "${{ inputs.format }}"
              - name: Summary
                run: |
                  echo "### Installed ${{ inputs.model_id }} (${{ inputs.quantization }})" >> "$GITHUB_STEP_SUMMARY"
                  echo 'Registry updated in models/registry.json (SHA-256 entries recorded). Model files are cached by Actions cache / present only for this job on hosted runners.' >> "$GITHUB_STEP_SUMMARY"
              - name: Upload install report
                uses: actions/upload-artifact@v4
                if: always()
                with:
                  name: install-report
                  path: |
                    models/registry.json
                    status/install-status.json
                  retention-days: 7
                  if-no-files-found: warn
              - name: Commit registry back to repo
                run: |
                  git config user.name "model-cloud-bot"
                  git config user.email "bot@model-cloud.invalid"
                  git add models/registry.json status/install-status.json || true
                  git diff --cached --quiet || git commit -m "Model Cloud: installed ${{ inputs.model_id }}"
                  git push || true
        """#,

        ".github/workflows/start-model.yml": #"""
        name: Start Model Session
        on:
          workflow_dispatch:
            inputs:
              model_id: { description: "Hugging Face model id", required: true, type: string }
              quantization: { description: "Quantization label", required: true, type: string, default: "Q4_K_M" }
              format: { description: "GGUF or Safetensors", required: true, type: string, default: "GGUF" }
              duration_minutes: { description: "Session length (max 330 on hosted runners)", required: true, type: number, default: 60 }
              connection_method: { description: "tailscale | ngrok | cloudflare | direct", required: false, type: string, default: "tailscale" }
              tailscale_hostname: { description: "Optional Tailscale node hostname (blank = auto)", required: false, type: string, default: "" }
        permissions:
          contents: write
          actions: write
        jobs:
          serve:
            runs-on: ubuntu-latest
            timeout-minutes: 355
            steps:
              - uses: actions/checkout@v4
              - uses: actions/setup-python@v5
                with: { python-version: "3.12" }
              - name: Restore model cache
                uses: actions/cache@v4
                with:
                  path: ~/.cache/huggingface
                  key: hf-${{ inputs.model_id }}-${{ inputs.quantization }}
              - name: Install runtime
                run: |
                  pip install -r runtime/requirements.txt
                  if [ "${{ inputs.format }}" = "Safetensors" ]; then pip install -r runtime/requirements-transformers.txt; fi
              - name: Ensure model present
                env: { HF_TOKEN: "${{ secrets.HF_TOKEN }}" }
                run: |
                  python runtime/model_manager.py install \
                    --model "${{ inputs.model_id }}" \
                    --quantization "${{ inputs.quantization }}" \
                    --format "${{ inputs.format }}"
              - name: Run authenticated runtime session
                env:
                  RUNTIME_TOKEN: ${{ secrets.MODEL_CLOUD_RUNTIME_TOKEN }}
                  NGROK_AUTHTOKEN: ${{ secrets.NGROK_AUTHTOKEN }}
                  TS_AUTHKEY: ${{ secrets.TS_AUTHKEY }}
                  CF_TUNNEL_TOKEN: ${{ secrets.CF_TUNNEL_TOKEN }}
                  CONNECTION_METHOD: ${{ inputs.connection_method }}
                  TS_HOSTNAME: ${{ inputs.tailscale_hostname }}
                  MODEL_ID: ${{ inputs.model_id }}
                  QUANTIZATION: ${{ inputs.quantization }}
                  MODEL_FORMAT: ${{ inputs.format }}
                run: |
                  set -u
                  DURATION=${{ inputs.duration_minutes }}
                  if [ "$DURATION" -gt 330 ]; then DURATION=330; fi
                  if [ "$DURATION" -lt 5 ]; then DURATION=5; fi
                  echo "Session length: $DURATION minutes (hosted runners are ephemeral)"
                  python runtime/server.py > runtime.log 2>&1 &
                  SERVER_PID=$!
                  trap "kill $SERVER_PID 2>/dev/null || true" EXIT
                  for i in $(seq 1 90); do
                    if curl -fsS http://127.0.0.1:8000/healthz >/dev/null 2>&1; then break; fi
                    sleep 2
                  done
                  TUNNEL_URL=""
                  case "${CONNECTION_METHOD:-tailscale}" in
                    tailscale)
                      if [ -n "${TS_AUTHKEY:-}" ]; then
                        echo "Joining tailnet (hostname request: ${TS_HOSTNAME:-auto})..."
                        curl -fsSL https://tailscale.com/install.sh | sh > tailscale-install.log 2>&1 || true
                        HOST_ARG=""
                        if [ -n "${TS_HOSTNAME:-}" ]; then HOST_ARG="--hostname=$TS_HOSTNAME"; fi
                        if ! sudo tailscale up --authkey="$TS_AUTHKEY" $HOST_ARG --accept-dns=false > tailscale-up.log 2>&1; then
                          echo "Kernel-mode tailscale up failed; retrying with userspace networking + serve"
                          sudo tailscale up --authkey="$TS_AUTHKEY" $HOST_ARG --accept-dns=false --tun=userspace-networking >> tailscale-up.log 2>&1 || true
                          sudo tailscale serve --bg --https=443 http://127.0.0.1:8000 >> tailscale-up.log 2>&1 || true
                        fi
                        for i in $(seq 1 30); do
                          DNS_NAME=$(sudo tailscale status --json 2>/dev/null | python3 -c "import sys,json; print((json.load(sys.stdin).get('Self') or {}).get('DNSName','').rstrip('.'))" 2>/dev/null || true)
                          TS_IP=$(sudo tailscale ip -4 2>/dev/null || true)
                          if [ -n "$DNS_NAME" ]; then break; fi
                          sleep 2
                        done
                        if [ -n "$TS_IP" ] && sudo tailscale status >/dev/null 2>&1 && ! sudo tailscale serve status >/dev/null 2>&1; then
                          TUNNEL_URL="http://$TS_IP:8000"
                        elif [ -n "$DNS_NAME" ]; then
                          TUNNEL_URL="https://$DNS_NAME"
                        elif [ -n "$TS_IP" ]; then
                          TUNNEL_URL="http://$TS_IP:8000"
                        fi
                        echo "Tailscale endpoint: ${TUNNEL_URL:-<not connected - see tailscale-up.log artifact>}"
                      else
                        echo "TS_AUTHKEY secret is empty - save it from the app Settings (Connection) or add it manually in repo Settings > Secrets > Actions"
                      fi
                      ;;
                    ngrok)
                      if [ -n "${NGROK_AUTHTOKEN:-}" ]; then
                        curl -fsSL https://bin.equinox.io/c/bNyj1mQyt1d/ngrok-v3-stable-linux-amd64.tgz -o ngrok.tgz || true
                        tar xzf ngrok.tgz && ./ngrok config add-authtoken "$NGROK_AUTHTOKEN" || true
                        ./ngrok http 8000 --log=stdout > ngrok.log 2>&1 &
                        for i in $(seq 1 30); do
                          TUNNEL_URL=$(curl -s http://127.0.0.1:4040/api/tunnels | python3 -c "import sys,json; d=json.load(sys.stdin); print(d['tunnels'][0]['public_url'] if d.get('tunnels') else '')" 2>/dev/null || true)
                          if [ -n "$TUNNEL_URL" ]; then break; fi
                          sleep 2
                        done
                      else
                        echo "NGROK_AUTHTOKEN secret is empty - save it from the app Settings (Connection)"
                      fi
                      ;;
                    cloudflare)
                      if [ -n "${CF_TUNNEL_TOKEN:-}" ]; then
                        curl -fsSL https://github.com/cloudflare/cloudflared/releases/latest/download/cloudflared-linux-amd64 -o cloudflared && chmod +x cloudflared || true
                        ./cloudflared tunnel --no-autoupdate --url http://127.0.0.1:8000 > cloudflared.log 2>&1 &
                        for i in $(seq 1 45); do
                          TUNNEL_URL=$(grep -oE "https://[a-zA-Z0-9.-]+\.trycloudflare\.com" cloudflared.log 2>/dev/null | head -1 || true)
                          if [ -n "$TUNNEL_URL" ]; then break; fi
                          sleep 2
                        done
                        echo "Cloudflare endpoint: ${TUNNEL_URL:-<not connected - see cloudflared.log artifact>}"
                      else
                        echo "CF_TUNNEL_TOKEN secret is empty - save it from the app Settings (Connection)"
                      fi
                      ;;
                    direct)
                      echo "Direct mode: no tunnel. Reach the runtime at the LAN/self-hosted URL configured in the app."
                      ;;
                    *)
                      echo "Unknown connection_method: $CONNECTION_METHOD (expected tailscale|ngrok|cloudflare|direct)"
                      ;;
                  esac
                  mkdir -p status
                  python3 - <<PY
                  import json, datetime
                  data = {"url": "$TUNNEL_URL", "model_id": "$MODEL_ID", "quantization": "$QUANTIZATION",
                          "run_id": "$GITHUB_RUN_ID", "started_at": datetime.datetime.utcnow().isoformat()+"Z",
                          "duration_minutes": $DURATION, "has_tunnel": bool("$TUNNEL_URL"), "method": "$CONNECTION_METHOD"}
                  open("status/endpoint.json","w").write(json.dumps(data, indent=2))
                  print(json.dumps(data, indent=2))
                  PY
                  git config user.name "model-cloud-bot"
                  git config user.email "bot@model-cloud.invalid"
                  git add status/endpoint.json || true
                  git diff --cached --quiet || git commit -m "Model Cloud: session endpoint" || true
                  git push || true
                  echo "### Runtime session" >> "$GITHUB_STEP_SUMMARY"
                  echo "Model: $MODEL_ID ($QUANTIZATION), ${DURATION} min via ${CONNECTION_METHOD:-tailscale}. Endpoint committed to status/endpoint.json (see tailscale-up.log / ngrok.log / cloudflared.log artifacts if empty)." >> "$GITHUB_STEP_SUMMARY"
                  LIMIT=$((DURATION*60))
                  sleep "$LIMIT" &
                  SLEEPER=$!
                  wait $SERVER_PID 2>/dev/null &
                  WAITER=$!
                  # End the session at the requested duration even though the server could run longer.
                  ( sleep "$LIMIT"; kill $SLEEPER 2>/dev/null || true; kill $SERVER_PID 2>/dev/null || true ) &
                  wait $WAITER 2>/dev/null || true
                  exit 0
              - name: Upload session logs
                uses: actions/upload-artifact@v4
                if: always()
                with:
                  name: runtime-logs
                  path: |
                    runtime.log
                    ngrok.log
                    cloudflared.log
                    tailscale-up.log
                    tailscale-install.log
                    status/endpoint.json
                  retention-days: 7
                  if-no-files-found: ignore
        """#,

        ".github/workflows/stop-model.yml": #"""
        name: Stop Model Session
        on:
          workflow_dispatch:
            inputs:
              reason: { description: "Why stopping", required: false, type: string, default: "Stopped from Model Cloud app" }
        permissions:
          contents: write
        jobs:
          stop:
            runs-on: ubuntu-latest
            timeout-minutes: 5
            steps:
              - uses: actions/checkout@v4
              - name: Record stop (prefer cancelling the session run in the app for an immediate stop)
                run: |
                  mkdir -p status
                  python3 - <<'PY'
                  import json, datetime
                  data = {"stopped": True, "at": datetime.datetime.utcnow().isoformat()+"Z",
                          "note": "Cancel the Start Model Session run for an immediate stop; this workflow records intent and diagnostics."}
                  open("status/stopped.json","w").write(json.dumps(data, indent=2))
                  PY
                  git config user.name "model-cloud-bot"
                  git config user.email "bot@model-cloud.invalid"
                  git add status/stopped.json || true
                  git diff --cached --quiet || git commit -m "Model Cloud: stop requested"
                  git push || true
        """#,

        ".github/workflows/diagnostics.yml": #"""
        name: Diagnostics
        on:
          workflow_dispatch:
        permissions:
          contents: write
        jobs:
          diagnostics:
            runs-on: ubuntu-latest
            timeout-minutes: 15
            steps:
              - uses: actions/checkout@v4
              - uses: actions/setup-python@v5
                with: { python-version: "3.12" }
              - name: Collect diagnostics
                run: |
                  mkdir -p status
                  python3 - <<'PY'
                  import json, os, platform, shutil, datetime
                  disk = shutil.disk_usage(".")
                  try:
                      mem = {}
                      for line in open("/proc/meminfo"):
                          if line.startswith("MemTotal:"):
                              mem["mem_total_kb"] = int(line.split()[1])
                          if line.startswith("MemAvailable:"):
                              mem["mem_available_kb"] = int(line.split()[1])
                  except Exception:
                      mem = {}
                  report = {"at": datetime.datetime.utcnow().isoformat()+"Z", "python": platform.python_version(),
                            "cpu_count": os.cpu_count(), "disk_free_gb": round(disk.free/1e9,2),
                            "arch": platform.machine(), **mem,
                            "has_gpu": shutil.which("nvidia-smi") is not None}
                  open("status/diagnostics.json","w").write(json.dumps(report, indent=2))
                  print(json.dumps(report, indent=2))
                  PY
                  cat status/diagnostics.json >> "$GITHUB_STEP_SUMMARY"
              - name: Commit diagnostics
                run: |
                  git config user.name "model-cloud-bot"
                  git config user.email "bot@model-cloud.invalid"
                  git add status/diagnostics.json || true
                  git diff --cached --quiet || git commit -m "Model Cloud: diagnostics"
                  git push || true
        """#,

        "README.md": #"""
        # Model Cloud runtime repository

        Provisioned by the Model Cloud iOS app. This repository is your personal
        model-runtime environment: GitHub Actions workflows install open-weight
        models and run an authenticated inference server, and the iPhone app
        controls everything.

        ## Honest limits (read this)
        - GitHub-hosted runners are **ephemeral**: they are deleted when a job
          ends (job timeout max 5h50m). They are not permanent servers.
        - Actions cache is capped at **10 GB per repository**; hosted runners
          have ~14 GB free disk and 16 GB RAM (4 vCPU, no GPU).
        - A hosted session is reachable from the phone through the connection
          method you pick in the app (Settings > Connection): **Tailscale**
          (default; `TS_AUTHKEY` secret, phone must run the Tailscale app on
          the same tailnet), ngrok (`NGROK_AUTHTOKEN`), Cloudflare Tunnel
          (`CF_TUNNEL_TOKEN`), or direct LAN for self-hosted runners. The app's
          "Save to GitHub secrets" button sets these for you (sealed-box
          encrypted); you can also add them manually.
        - Billing/usage limits apply; never use this to evade GitHub limits.

        ## Secrets (Settings > Secrets and variables > Actions)
        - `MODEL_CLOUD_RUNTIME_TOKEN` (required): bearer token the app sends to the runtime. Use a long random value; set the same value in the app Settings.
        - `TS_AUTHKEY` (Tailscale sessions): auth key from login.tailscale.com/admin/settings/keys. The ephemeral runner joins your tailnet per session.
        - `NGROK_AUTHTOKEN` (ngrok sessions): enables a public tunnel URL for hosted sessions.
        - `CF_TUNNEL_TOKEN` (Cloudflare sessions): enables a trycloudflare.com tunnel URL.
        - `HF_TOKEN` (optional): for gated Hugging Face models you have been granted access to.

        ## Self-hosted runner (persistent)
        In the app: Settings > Self-hosted runner. You get a one-time registration
        token (valid 1 hour). On your Linux machine, download the runner from
        GitHub, then:
        `./config.sh --url https://github.com/<you>/<this-repo> --token <token> --labels model-cloud`
        and start it with `./run.sh`. Point the start workflow at that runner by
        editing `runs-on` to `[self-hosted, model-cloud]`.

        ## Runtime API (authenticated with Bearer MODEL_CLOUD_RUNTIME_TOKEN)
        `GET /health`, `GET /healthz`, `GET /models`, `POST /models/install`,
        `POST /models/start`, `POST /models/stop`, `GET /models/status`,
        `POST /v1/chat/completions` (OpenAI-compatible, streaming SSE), `GET /logs`,
        `GET /system/resources`.
        """#,

        "models/registry.json": #"{\n  \"models\": []\n}\n"#,
        "config/runtime.json": #"""
        {
          "n_ctx": 4096,
          "temperature": 0.7,
          "max_tokens": 512
        }
        """#,
        "runtime/requirements.txt": #"""
        fastapi>=0.115
        uvicorn[standard]>=0.30
        psutil>=6.0
        huggingface_hub>=0.24
        llama-cpp-python>=0.3.0
        pydantic>=2.0
        """#,
        "runtime/requirements-core.txt": #"""
        huggingface_hub>=0.24
        psutil>=6.0
        """#,
        "runtime/requirements-transformers.txt": #"""
        transformers>=4.44
        accelerate>=0.34
        torch>=2.4,<2.7
        """#,
        "scripts/setup.sh": #"""
        #!/usr/bin/env bash
        set -euo pipefail
        python3 -m pip install -r runtime/requirements-core.txt
        python3 -m compileall -q runtime scripts
        echo "Model Cloud core setup complete"
        """#,
        "scripts/install.sh": #"""
        #!/usr/bin/env bash
        set -euo pipefail
        # Usage: scripts/install.sh <model_id> <quantization> <GGUF|Safetensors>
        python3 runtime/model_manager.py install --model "$1" --quantization "${2:-Q4_K_M}" --format "${3:-GGUF}"
        """#,
        "scripts/healthcheck.sh": #"""
        #!/usr/bin/env bash
        set -euo pipefail
        curl -fsS -H "Authorization: Bearer ${MODEL_CLOUD_RUNTIME_TOKEN:-}" http://127.0.0.1:${PORT:-8000}/health || curl -fsS http://127.0.0.1:${PORT:-8000}/healthz
        """#,
    ]
}
