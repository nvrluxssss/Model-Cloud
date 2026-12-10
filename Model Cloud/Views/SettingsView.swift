import SwiftUI
import UIKit

struct SettingsView: View {
    @Environment(AppState.self) private var state
    @State private var runtimeTokenDraft = ""
    @State private var tailscaleKeyDraft = ""
    @State private var ngrokTokenDraft = ""
    @State private var cloudflareTokenDraft = ""
    @State private var showDeviceHelp = false
    @State private var runnerToken: String?
    @State private var showRunnerToken = false
    @State private var appeared = false

    var body: some View {
        NavigationStack {
            Form {
                githubSection
                repositorySection
                connectionSection
                runtimeSection
                environmentSection
                generationSection
                runnerSection
                aboutSection
            }
            .navigationTitle("Settings")
            .disabled(state.isGitHubBusy && !appeared)
            .onAppear {
                if !appeared {
                    runtimeTokenDraft = state.runtimeToken
                    tailscaleKeyDraft = state.tailscaleAuthKey
                    ngrokTokenDraft = state.ngrokToken
                    cloudflareTokenDraft = state.cloudflareToken
                    appeared = true
                }
            }
            .sheet(isPresented: $showDeviceHelp) { deviceHelp }
            .alert("Self-hosted runner token (shown once)", isPresented: $showRunnerToken) {
                Button("Copy") { if let t = runnerToken { UIPasteboard.general.string = t } }
                Button("Done", role: .cancel) {}
            } message: {
                Text(runnerToken ?? "")
            }
        }
    }

    private var githubSection: some View {
        Section {
            if let user = state.githubUser {
                HStack(spacing: 12) {
                    AsyncImage(url: URL(string: user.avatarURL ?? "")) { phase in
                        if let img = phase.image { img.resizable().scaledToFill() } else { Image(systemName: "person.circle.fill").resizable() }
                    }
                    .frame(width: 44, height: 44).clipShape(Circle()).foregroundStyle(.secondary)
                    VStack(alignment: .leading) {
                        Text(user.name ?? user.login).font(.headline)
                        Text("@\(user.login)").font(.subheadline).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Label("Connected", systemImage: "checkmark.circle.fill").foregroundStyle(.green).font(.subheadline.weight(.semibold))
                }
                Button("Disconnect GitHub", role: .destructive) { state.disconnectGitHub() }
            } else {
                TextField("GitHub OAuth App Client ID", text: Binding(
                    get: { state.githubClientID }, set: { state.githubClientID = $0; state.save() }))
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                Text("Device-flow sign-in needs your own GitHub OAuth App (github.com → Settings → Developer settings → OAuth Apps; callback not needed for device flow). Your Client ID is public and stored only on this device. The client secret never leaves a server — device flow doesn't need one.")
                    .font(.caption).foregroundStyle(.secondary)
                Button {
                    showDeviceHelp = true
                    Task { await state.connectDeviceFlow() }
                } label: {
                    if state.isGitHubBusy { Label("Waiting for authorization…", systemImage: "hourglass") }
                    else { Label("Continue with GitHub (device flow)", systemImage: "person.crop.circle.badge.checkmark") }
                }
                .buttonStyle(.borderedProminent).disabled(state.githubClientID.trimmingCharacters(in: .whitespaces).isEmpty || state.isGitHubBusy)
                if let code = state.deviceUserCode {
                    LabeledContent("Your code", value: code).font(.body.monospaced().weight(.bold))
                    if let url = state.deviceVerificationURL { Link("Open github.com/login/device", destination: URL(string: url)!) }
                }
                Divider()
                LabeledContent("Personal token (alternative)") {
                    Text(ApiKeyManager.shared.has(key: "GITHUB_TOKEN") ? "Added" : "Not added").foregroundStyle(.secondary)
                }
                Text("Fine-grained token with Contents + Actions + Workflows write on your model-cloud repo, or a classic token with repo + workflow scopes. Entered via the app's secure key store — never shown in the UI or logs.")
                    .font(.caption).foregroundStyle(.secondary)
                Button("Connect with personal token") { Task { await state.connectWithPAT() } }
                    .disabled(!ApiKeyManager.shared.has(key: "GITHUB_TOKEN") || state.isGitHubBusy)
            }
            if let err = state.lastGitHubError { Text(err).font(.caption).foregroundStyle(.red) }
            LabeledContent("Hugging Face token (gated models)") {
                Text(ApiKeyManager.shared.has(key: "HF_TOKEN") ? "Added" : "Not added").foregroundStyle(.secondary)
            }
        } header: { Text("GitHub account") }
    }

    private var repositorySection: some View {
        Section {
            LabeledContent("Repository name") {
                TextField("model-cloud", text: Binding(get: { state.repoName }, set: { state.repoName = $0; state.save() }))
                    .multilineTextAlignment(.trailing).textInputAutocapitalization(.never).autocorrectionDisabled()
            }
            if let repo = state.repoFullName {
                LabeledContent("Connected repository") { Text(repo).foregroundStyle(.secondary) }
                if let u = URL(string: "https://github.com/\(repo)") { Link("Open on GitHub", destination: u) }
                Button(state.isProvisioning ? "Provisioning…" : "Re-provision workflows & runtime") { Task { await state.provisionRepository() } }
                    .disabled(state.isProvisioning)
            } else {
                Text("Creates (or reuses) a private repository, writes the Actions workflows + Python runtime, sets up cache and model registry.")
                    .font(.caption).foregroundStyle(.secondary)
                Button(state.isProvisioning ? "Provisioning…" : "Provision my model cloud") { Task { await state.provisionRepository() } }
                    .buttonStyle(.borderedProminent)
                    .disabled(!state.isGitHubConnected || state.isProvisioning)
            }
            Text("After provisioning, use the Connection section above to save your provider credential (Tailscale/ngrok/Cloudflare) and runtime token as encrypted GitHub secrets — or add TS_AUTHKEY / NGROK_AUTHTOKEN / CF_TUNNEL_TOKEN manually in GitHub repo Settings → Secrets → Actions. HF_TOKEN for gated models can be added manually there too.")
                .font(.caption).foregroundStyle(.secondary)
        } header: { Text("Connected repository") }
    }

    private var connectionSection: some View {
        Section {
            Picker("Connection method", selection: Binding(
                get: { state.connectionMethod }, set: { state.connectionMethod = $0; state.save() })) {
                ForEach(ConnectionMethod.allCases) { m in
                    Label(m.title, systemImage: m.symbol).tag(m)
                }
            }
            Text(state.connectionMethod.credentialHelp)
                .font(.caption).foregroundStyle(.secondary)

            switch state.connectionMethod {
            case .tailscale:
                SecureField("Tailscale auth key (tskey-…)", text: $tailscaleKeyDraft)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .onChange(of: tailscaleKeyDraft) { _, v in state.tailscaleAuthKey = v }
                TextField("Node hostname (optional)", text: Binding(
                    get: { state.tailscaleHostname }, set: { state.tailscaleHostname = $0; state.save() }))
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                Text("Tip: create an ephemeral, tagged auth key (tag:github-actions) so runner nodes auto-cleanup. The phone reaches the session over your tailnet — keep the Tailscale iOS app connected.")
                    .font(.caption).foregroundStyle(.secondary)
                LabeledContent("Stored on device") {
                    Text(state.tailscaleAuthKey.isEmpty ? "—" : "Keychain").foregroundStyle(.secondary)
                }
            case .ngrok:
                SecureField("ngrok authtoken", text: $ngrokTokenDraft)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .onChange(of: ngrokTokenDraft) { _, v in state.ngrokToken = v }
            case .cloudflare:
                SecureField("Cloudflare tunnel token", text: $cloudflareTokenDraft)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .onChange(of: cloudflareTokenDraft) { _, v in state.cloudflareToken = v }
            case .direct:
                Text("No provider credential. Start a session on a self-hosted runner and set its LAN/tailnet URL in the Runtime section below.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            if state.connectionMethod != .direct {
                Button {
                    Task { await state.saveProviderSecrets() }
                } label: {
                    if state.isSavingSecrets { Label("Saving to GitHub secrets…", systemImage: "hourglass") }
                    else { Label("Save to GitHub repo secrets", systemImage: "lock.fill") }
                }
                .buttonStyle(.borderedProminent)
                .disabled(state.isSavingSecrets || state.repoFullName == nil
                          || (state.providerCredential.trimmingCharacters(in: .whitespaces).isEmpty && state.runtimeToken.isEmpty))
                Text("Encrypts \(state.connectionMethod.secretName ?? "")\(state.runtimeToken.isEmpty ? "" : " + MODEL_CLOUD_RUNTIME_TOKEN") with your repo's public key (sealed box) and stores it as an Actions secret — Actions reads it at runtime, the value is never passed as a workflow input or printed in logs. Requires the repo to be provisioned first.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let status = state.lastSecretsStatus {
                Text(status).font(.caption).foregroundStyle(.secondary)
            }
        } header: { Text("Connection") }
    }

    private var runtimeSection: some View {
        Section {
            TextField("Runtime URL (tunnel or LAN)", text: Binding(
                get: { state.runtimeBaseURL }, set: { state.runtimeBaseURL = $0; state.save() }))
                .textInputAutocapitalization(.never).autocorrectionDisabled()
            SecureField("Runtime bearer token", text: $runtimeTokenDraft)
                .onChange(of: runtimeTokenDraft) { _, v in
                    state.runtimeToken = v
                }
            Text("The same long random token you set as the MODEL_CLOUD_RUNTIME_TOKEN secret. Stored in the iOS Keychain on this device. The runtime refuses unauthenticated requests.")
                .font(.caption).foregroundStyle(.secondary)
            Stepper("Session length: \(state.sessionMinutes) min", value: Binding(
                get: { state.sessionMinutes }, set: { state.sessionMinutes = $0; state.save() }), in: 5...330, step: 5)
            Text("Hosted sessions stop at job end (max ~5h50m). The app reads the tunnel URL from status/endpoint.json after a start.")
                .font(.caption).foregroundStyle(.secondary)
            Button { Task { await state.refreshRuntimeHealth() } } label: {
                if state.isCheckingRuntime { Label("Checking…", systemImage: "hourglass") } else { Label("Check runtime health", systemImage: "heart.text.square") }
            }.disabled(state.isCheckingRuntime || state.runtimeBaseURL.isEmpty)
            if let h = state.runtimeHealth {
                LabeledContent("Status", value: h.status ?? "ok")
                if let m = h.model { LabeledContent("Model", value: m) }
                LabeledContent("Loaded", value: h.loaded == true ? "Yes" : "No")
                if let r = h.resources {
                    if let cpu = r.cpuPercent { LabeledContent("CPU", value: String(format: "%.0f%%", cpu)) }
                    if let mem = r.memoryUsedGB, let tot = r.memoryTotalGB { LabeledContent("Memory", value: String(format: "%.1f / %.1f GB", mem, tot)) }
                }
            } else if let err = state.runtimeHealthError {
                Text(err).font(.caption).foregroundStyle(.red)
            }
            Button("Run diagnostics workflow") { Task { await state.runDiagnostics() } }
        } header: { Text("Runtime & sessions") }
    }

    private var environmentSection: some View {
        Section {
            Toggle("Use my Linux machine profile", isOn: Binding(
                get: { state.useCustomEnvironment }, set: { state.useCustomEnvironment = $0; state.save() }))
            if state.useCustomEnvironment {
                stepperRow("RAM (GB)", value: Binding(get: { state.customEnvironment.ramGB }, set: { state.customEnvironment.ramGB = $0; state.save() }), range: 2...512, step: 2, format: "%.0f")
                stepperRow("Free disk (GB)", value: Binding(get: { state.customEnvironment.diskFreeGB }, set: { state.customEnvironment.diskFreeGB = $0; state.save() }), range: 5...4000, step: 5, format: "%.0f")
                Stepper("CPU cores: \(state.customEnvironment.cpuCores)", value: Binding(get: { state.customEnvironment.cpuCores }, set: { state.customEnvironment.cpuCores = $0; state.save() }), in: 1...128)
                Toggle("Has NVIDIA GPU", isOn: Binding(get: { state.customEnvironment.hasGPU }, set: { state.customEnvironment.hasGPU = $0; state.save() }))
            } else {
                Text("GitHub-hosted defaults used for compatibility: 16 GB RAM, 4 vCPU, ~14 GB free disk, no GPU, ephemeral (cache capped at 10 GB/repo). Switch to your machine's real specs for honest sizing.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        } header: { Text("Infrastructure") }
    }
    private func stepperRow(_ title: String, value: Binding<Double>, range: ClosedRange<Double>, step: Double, format: String) -> some View {
        Stepper(value: value, in: range, step: step) {
            HStack { Text(title); Spacer(); Text(String(format: format, value.wrappedValue)).foregroundStyle(.secondary) }
        }
    }

    private var generationSection: some View {
        Section {
            LabeledContent("Temperature \(String(format: "%.1f", state.temperature))") {
                Slider(value: Binding(get: { state.temperature }, set: { state.temperature = $0; state.save() }), in: 0...1.5, step: 0.1).frame(width: 150)
            }
            Stepper("Max tokens: \(state.maxTokens)", value: Binding(get: { state.maxTokens }, set: { state.maxTokens = $0; state.save() }), in: 64...2048, step: 64)
        } header: { Text("Generation defaults") }
    }

    private var runnerSection: some View {
        Section {
            Text("For persistent sessions, run a GitHub self-hosted runner on your own Linux machine (labels: model-cloud), edit start-model.yml runs-on to [self-hosted, model-cloud], and point the runtime URL at that machine (LAN or your tunnel).")
                .font(.caption).foregroundStyle(.secondary)
            Button("Create one-time runner token (1h)") {
                Task {
                    if let t = await state.makeRunnerRegistrationToken() { runnerToken = t; showRunnerToken = true }
                }
            }.disabled(state.repoFullName == nil)
            Text("Never share this token. It is shown once by GitHub and only used to register your runner while you run ./config.sh on your machine.")
                .font(.caption).foregroundStyle(.secondary)
        } header: { Text("Persistent runner (Mode B)") }
    }

    private var aboutSection: some View {
        Section {
            Text("iPhone = control center. GitHub Actions + your Linux runtime do the heavy lifting. Model Cloud never claims a model is running unless the runtime's /health confirms it, and never calls a model 'free for commercial use' without checking its license.")
                .font(.caption).foregroundStyle(.secondary)
            LabeledContent("Version", value: "1.0")
            Text("Privacy: GitHub tokens live in the iOS Keychain. Chat only goes to the runtime URL you configure. Hugging Face metadata is fetched live from huggingface.co.")
                .font(.caption).foregroundStyle(.secondary)
        } header: { Text("About & privacy") }
    }

    private var deviceHelp: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text("1. Create a GitHub OAuth App").font(.headline)
                    Text("github.com → your avatar → Settings → Developer settings → OAuth Apps → New OAuth App. Homepage can be anything; the device flow doesn't need a callback URL. Copy the Client ID into Settings.")
                    Text("2. Tap Continue with GitHub").font(.headline)
                    if let code = state.deviceUserCode { Text("Enter code **\(code)** at github.com/login/device.").font(.body.monospaced()) }
                    Text("Approve with the requested repo/workflow scopes, then return — the app completes sign-in automatically. No client secret is stored in the app.")
                    Text("Alternative: a fine-grained personal token (Contents + Actions + Workflows write) added via the app's key store works too.")
                        .font(.subheadline).foregroundStyle(.secondary)
                }.padding(20)
            }
            .navigationTitle("GitHub device sign-in")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { showDeviceHelp = false } } }
        }
        .presentationDetents([.large])
    }
}
