# Model Cloud — Architecture

Exported from the iOS app's provisioning templates (single source of truth: `Model Cloud/Core/ProvisionTemplates.swift` + `ProvisionRuntimeTemplates.swift`). When the app provisions a user's repo it writes exactly these files.

## The honest constraint

GitHub-hosted Actions runners are **ephemeral**: 4 vCPU, 16 GB RAM, ~14 GB free disk, gone when the job ends (max 5h50m per job), Actions cache capped at 10 GB per repo. Model Cloud is designed around that, in two modes:

- **Mode A — hosted session jobs.** `install-model.yml` downloads a model (allow-listed weight/config files only), SHA-256-verifies it, records it in `models/registry.json`, and commits the registry back so the app can verify. `start-model.yml` then runs the authenticated runtime for a chosen duration (5–330 min) and publishes its URL to `status/endpoint.json`. Reachability is selectable in app Settings → Connection:
  - **Tailscale (default):** the runner installs Tailscale, joins your tailnet with the `TS_AUTHKEY` repo secret (ephemeral node, per-run hostname), and publishes `http://100.x.x.x:8000` (kernel mode) or an `https://…ts.net` serve URL (userspace fallback). The iPhone reaches it over the Tailscale app's VPN on the same tailnet.
  - **ngrok:** `NGROK_AUTHTOKEN` secret → public https tunnel URL.
  - **Cloudflare Tunnel:** `CF_TUNNEL_TOKEN` secret → quick-tunnel trycloudflare URL.
  - **Direct:** no tunnel; for self-hosted runners on a LAN.
  Provider credentials are entered in Settings (Keychain on device) and pushed to the repo as Actions secrets using libsodium sealed-box encryption implemented in `Core/GitHubSecrets.swift` — never passed as workflow inputs. Stopping cancels the run via the API.
- **Mode B — persistent self-hosted runner.** Settings creates a one-time runner registration token (1h). The user runs a GitHub self-hosted runner on their own Linux box with label `model-cloud`, edits `runs-on` in `start-model.yml`, and points the app at that machine (LAN or tunnel). Sessions persist there.

## iOS app (SwiftUI, iOS 26)

- `Core/AppModels.swift` — catalog/installed/job/activity types, environment profiles.
- `Core/ModelCatalogService.swift` — live Hugging Face Hub API (no hardcoded catalog).
- `Core/CompatibilityEngine.swift` — fits model vs RAM/disk/ephemeral limits per quantization; recommends smaller quants; flags restrictive licenses and gated repos.
- `Core/GitHubService.swift` — GitHub REST: device-flow OAuth (no client secret on device), repo create/provision, workflow dispatch, run/step polling, runner tokens. Tokens in the iOS Keychain.
- `Core/RuntimeService.swift` — authenticated `/health` + OpenAI-compatible streaming `/v1/chat/completions` (SSE).
- `Core/AppState.swift` — orchestration + JSON persistence; progress comes from real Actions step states.
- `Views/` — Discover, ModelDetail, MyModels, Chat (streaming, markdown, code blocks, stop/regenerate/copy), Activity, Settings.

## Runtime (Python, in user's repo)

- `runtime/server.py` — FastAPI, bearer-token auth on every inference/management route (`/healthz` liveness only), llama.cpp for GGUF, Transformers for Safetensors, OpenAI-compatible streaming, `/system/resources`, `/logs`.
- `runtime/model_manager.py` — HF download with allow-listed patterns (never repo scripts), SHA-256 manifest in the registry, disk checks.

## Security invariants

No OAuth client secret in the app (device flow), no tokens in logs/UI, least-privilege scopes (`repo workflow`), authenticated runtime (503 if no token configured), model files treated as untrusted data.

## Setup (see SETUP.md)
