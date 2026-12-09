# Model Cloud — Setup

## 1. Build & install the iOS app
Open the project in FreeMilk/Xcode, build, and run on the simulator or your iPhone (Run button). No secrets are compiled in.

## 2. Connect GitHub (pick one)
- **Device flow (recommended):** create a GitHub OAuth App at github.com → Settings → Developer settings → OAuth Apps (homepage arbitrary; device flow needs no callback). Paste its **Client ID** in app Settings → “Continue with GitHub”, enter the shown code at github.com/login/device, approve `repo workflow` scopes. Device flow needs no client secret, so nothing sensitive ships in the app.
- **Personal token (alternative):** fine-grained token with Contents + Actions + Workflows write on the repos you provision (or classic `repo` + `workflow`). Add it via the app's secure key store prompt (“GitHub Token”), then tap “Connect with personal token”.

## 3. Provision your environment
Settings → “Provision my model cloud”. Creates private repo `model-cloud` (name editable) with workflows + runtime, then runs `provision.yml`. 

## 4. Connection method & secrets
In app Settings → **Connection**, pick how the phone reaches the runtime:
- **Tailscale (default):** create an auth key at login.tailscale.com/admin/settings/keys (ephemeral + tagged `github-actions` recommended), paste it into Settings, optionally set a node hostname. Install the Tailscale iOS app and sign in to the same tailnet — hosted sessions appear as ephemeral nodes for their duration only.
- **ngrok:** paste your authtoken. **Cloudflare Tunnel:** paste a tunnel token. **Direct:** no credential (self-hosted LAN).

Then tap **Save to GitHub repo secrets**: the app encrypts the credential (and your runtime token) with your repo's public key (sealed box) and stores it as an Actions secret (`TS_AUTHKEY` / `NGROK_AUTHTOKEN` / `CF_TUNNEL_TOKEN` + `MODEL_CLOUD_RUNTIME_TOKEN`). Equivalently, add those secrets manually at github.com/<you>/model-cloud/settings/secrets/actions. `HF_TOKEN` (gated models) is added manually there.

## 5. Install & chat
Discover → pick a model → choose a quantization that the compatibility engine accepts → Install (real `install-model.yml` dispatch; watch steps in My Models/Activity) → Start (session workflow; URL appears in Settings/endpoint file) → Chat.

## Limits to respect
Hosted runners: 16 GB RAM, ~14 GB free disk, 10 GB Actions cache/repo, 5h50m job cap, ephemeral. Billing/usage limits apply — Model Cloud never tries to evade them. For always-on chat, use a self-hosted runner (Settings → Persistent runner) on your own Linux machine.

## Tests
`Model CloudTests` cover parameter parsing, compatibility decisions (huge model rejected with a smaller-quant recommendation, ephemeral warning), license flagging, and quantization inference.
