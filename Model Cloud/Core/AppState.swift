import Foundation
import Observation

enum AppTab: Int, CaseIterable { case discover, myModels, activity, settings }

@MainActor
@Observable
final class AppState {
    // Catalog
    var featured: [AIModel] = []
    var trending: [AIModel] = []
    var recent: [AIModel] = []
    var catalogLoaded = false
    var catalogError: String?
    var isLoadingCatalog = false

    // Local state (persisted)
    var installed: [InstalledModel] = []
    var jobs: [InstallationJob] = []
    var activity: [ActivityEvent] = []
    var repoName: String = "model-cloud"
    var repoFullName: String?
    var useCustomEnvironment = false
    var customEnvironment = EnvironmentProfile(name: "My Linux machine", ramGB: 32, diskFreeGB: 200, cpuCores: 8, hasGPU: false, isEphemeral: false)
    var runtimeBaseURL: String = ""
    var connectionMethod: ConnectionMethod = .tailscale
    var tailscaleHostname: String = ""
    var lastSecretsStatus: String?
    var isSavingSecrets = false
    var sessionMinutes: Int = 60
    var temperature: Double = 0.7
    var maxTokens: Int = 512
    var githubClientID: String = ""

    // GitHub session
    var githubUser: GHUser?
    var isGitHubBusy = false
    var isProvisioning = false
    var lastGitHubError: String?
    var deviceUserCode: String?
    var deviceVerificationURL: String?

    // Runtime
    var runtimeHealth: RuntimeHealth?
    var runtimeHealthError: String?
    var isCheckingRuntime = false

    var selectedTab: AppTab = .discover

    private let github = GitHubService.shared
    private let catalog = ModelCatalogService.shared
    private var pollTasks: [UUID: Task<Void, Never>] = [:]

    var environment: EnvironmentProfile { useCustomEnvironment ? customEnvironment : .githubHosted }
    var hfToken: String? { ApiKeyManager.shared.get(key: "HF_TOKEN") }
    var patToken: String? { ApiKeyManager.shared.get(key: "GITHUB_TOKEN") }
    var githubToken: String? { github.token(patToken: patToken) }
    var isGitHubConnected: Bool { githubToken != nil || githubUser != nil }
    var runtimeToken: String {
        get { TokenStore.load(service: GitHubService.service, account: "runtime-token") ?? "" }
        set { TokenStore.save(newValue, service: GitHubService.service, account: "runtime-token") }
    }
    var tailscaleAuthKey: String {
        get { TokenStore.load(service: GitHubService.service, account: "tailscale-authkey") ?? "" }
        set { TokenStore.save(newValue, service: GitHubService.service, account: "tailscale-authkey") }
    }
    var ngrokToken: String {
        get { TokenStore.load(service: GitHubService.service, account: "ngrok-authtoken") ?? "" }
        set { TokenStore.save(newValue, service: GitHubService.service, account: "ngrok-authtoken") }
    }
    var cloudflareToken: String {
        get { TokenStore.load(service: GitHubService.service, account: "cf-tunnel-token") ?? "" }
        set { TokenStore.save(newValue, service: GitHubService.service, account: "cf-tunnel-token") }
    }
    var providerCredential: String {
        switch connectionMethod {
        case .tailscale: return tailscaleAuthKey
        case .ngrok: return ngrokToken
        case .cloudflare: return cloudflareToken
        case .direct: return ""
        }
    }
    var runningModel: InstalledModel? { installed.first { $0.status == .running } }

    init() {
        loadPersisted()
        if !githubClientID.isEmpty, let saved = UserDefaults.standard.string(forKey: "mc.githubClientID") { githubClientID = saved }
        Task { await loadCatalog() }
        Task { await refreshGitHubUserIfPossible() }
    }

    // MARK: Persistence (JSON in Application Support)

    private struct Persisted: Codable {
        var installed: [InstalledModel]; var jobs: [InstallationJob]; var activity: [ActivityEvent]
        var repoName: String; var repoFullName: String?; var useCustomEnvironment: Bool
        var customEnvironment: EnvironmentProfile; var runtimeBaseURL: String
        var sessionMinutes: Int; var temperature: Double; var maxTokens: Int
        var connectionMethod: String?; var tailscaleHostname: String?
    }
    private var stateFile: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("modelcloud-state.json")
    }
    private func loadPersisted() {
        guard let data = try? Data(contentsOf: stateFile),
              let p = try? JSONDecoder().decode(Persisted.self, from: data) else { return }
        installed = p.installed; jobs = p.jobs; activity = Array(p.activity.prefix(300))
        repoName = p.repoName; repoFullName = p.repoFullName; useCustomEnvironment = p.useCustomEnvironment
        customEnvironment = p.customEnvironment; runtimeBaseURL = p.runtimeBaseURL
        sessionMinutes = p.sessionMinutes; temperature = p.temperature; maxTokens = p.maxTokens
        if let cm = p.connectionMethod.flatMap(ConnectionMethod.init(rawValue:)) { connectionMethod = cm }
        tailscaleHostname = p.tailscaleHostname ?? ""
    }
    func save() {
        let p = Persisted(installed: installed, jobs: jobs, activity: activity, repoName: repoName,
                          repoFullName: repoFullName, useCustomEnvironment: useCustomEnvironment,
                          customEnvironment: customEnvironment, runtimeBaseURL: runtimeBaseURL,
                          sessionMinutes: sessionMinutes, temperature: temperature, maxTokens: maxTokens,
                          connectionMethod: connectionMethod.rawValue, tailscaleHostname: tailscaleHostname)
        if let data = try? JSONEncoder().encode(p) { try? data.write(to: stateFile, options: .atomic) }
        UserDefaults.standard.set(githubClientID, forKey: "mc.githubClientID")
    }
    func log(_ level: ActivityLevel, _ title: String, _ message: String) {
        activity.insert(ActivityEvent(level: level, title: title, message: message), at: 0)
        if activity.count > 300 { activity = Array(activity.prefix(300)) }
        save()
    }

    // MARK: Catalog

    func loadCatalog() async {
        guard !isLoadingCatalog else { return }
        isLoadingCatalog = true; catalogError = nil
        defer { isLoadingCatalog = false }
        do {
            let home = try await catalog.homeCatalog(token: hfToken)
            featured = home.featured; trending = home.trending; recent = home.recent
            catalogLoaded = true
        } catch {
            catalogError = error.localizedDescription
            if featured.isEmpty { catalogLoaded = true }
        }
    }

    func search(_ query: String) async -> [AIModel] {
        do { return try await catalog.list(search: query, pipeline: nil, sort: "downloads", limit: 30, token: hfToken) }
        catch { catalogError = error.localizedDescription; return [] }
    }

    func detail(for model: AIModel) async -> AIModel? {
        try? await catalog.detail(id: model.id, token: hfToken)
    }

    // MARK: GitHub auth

    func refreshGitHubUserIfPossible() async {
        guard let token = githubToken else { return }
        if let user = try? await github.verify(token: token) { githubUser = user }
    }

    func connectDeviceFlow() async {
        isGitHubBusy = true; lastGitHubError = nil; defer { isGitHubBusy = false }
        let clientID = githubClientID.trimmingCharacters(in: .whitespaces)
        do {
            let code = try await github.startDeviceFlow(clientID: clientID)
            deviceUserCode = code.userCode
            deviceVerificationURL = code.verificationURI
            log(.info, "GitHub sign-in started", "Enter code \(code.userCode) at github.com/login/device to authorize Model Cloud.")
            let token = try await github.pollDeviceToken(clientID: clientID, deviceCode: code.deviceCode, interval: code.interval)
            github.saveDeviceToken(token)
            githubUser = try await github.verify(token: token)
            save()
            log(.success, "Connected to GitHub", "Signed in as @\(githubUser?.login ?? ""). Token is stored in the iOS Keychain and never shown.")
        } catch {
            lastGitHubError = error.localizedDescription
            log(.error, "GitHub sign-in failed", error.localizedDescription)
        }
    }

    func connectWithPAT() async {
        isGitHubBusy = true; lastGitHubError = nil; defer { isGitHubBusy = false }
        guard let token = patToken, !token.isEmpty else {
            lastGitHubError = "No GitHub token found. Add one with the button in Settings, then tap Connect."
            return
        }
        do {
            githubUser = try await github.verify(token: token)
            log(.success, "Connected to GitHub", "Signed in as @\(githubUser?.login ?? "") via personal token.")
        } catch {
            lastGitHubError = error.localizedDescription
            log(.error, "GitHub token rejected", error.localizedDescription)
        }
    }

    func disconnectGitHub() {
        github.clearDeviceToken()
        githubUser = nil
        log(.info, "Disconnected GitHub", "Local credential removed. The token you entered in the app's key store (if any) can be cleared there too.")
        save()
    }

    // MARK: Provisioning

    func provisionRepository() async {
        guard let token = githubToken else { lastGitHubError = GitHubError.missingToken.errorDescription; return }
        isProvisioning = true; isGitHubBusy = true; lastGitHubError = nil
        defer { isProvisioning = false; isGitHubBusy = false }
        do {
            let full = try await github.ensureRepo(token: token, name: repoName)
            repoFullName = full; save()
            log(.info, "Repository ready", "Using github.com/\(full). Writing workflows and runtime…")
            try await github.provision(token: token, repo: full)
            try await github.dispatch(token: token, repo: full, workflow: "provision.yml", inputs: [:])
            log(.success, "Provisioning dispatched", "Workflow 'Provision Model Cloud' is running. Infrastructure status will be read back from the repository.")
            // Poll the provision run to completion (bounded).
            let started = Date()
            for _ in 0..<24 {
                try await Task.sleep(nanoseconds: 10_000_000_000)
                if let run = try? await github.latestRun(token: token, repo: full, workflow: "provision.yml", after: started), run.isFinished {
                    log(run.succeeded ? .success : .error, "Provision \(run.succeeded ? "succeeded" : "failed")",
                        run.htmlURL ?? "See Actions tab in GitHub.")
                    break
                }
            }
        } catch {
            lastGitHubError = error.localizedDescription
            log(.error, "Provisioning failed", error.localizedDescription)
        }
    }

    // MARK: Connection credentials → GitHub repo secrets (sealed box)

    /// Pushes MODEL_CLOUD_RUNTIME_TOKEN and the selected provider's credential
    /// (TS_AUTHKEY / NGROK_AUTHTOKEN / CF_TUNNEL_TOKEN) into the repo's Actions
    /// secrets, encrypted for GitHub's public key. Plaintext never travels as a
    /// workflow input or log line.
    func saveProviderSecrets() async {
        guard let (token, repo) = requireRepoForSecrets() else { selectedTab = .settings; return }
        isSavingSecrets = true; lastSecretsStatus = nil; defer { isSavingSecrets = false }
        var saved: [String] = []
        do {
            if !runtimeToken.isEmpty {
                try await GitHubSecretsService.shared.setSecret(token: token, repo: repo, name: "MODEL_CLOUD_RUNTIME_TOKEN", value: runtimeToken)
                saved.append("MODEL_CLOUD_RUNTIME_TOKEN")
            }
            if let secret = connectionMethod.secretName {
                let value = providerCredential.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !value.isEmpty else {
                    lastSecretsStatus = "No \(connectionMethod.title) credential entered yet — paste it above, then save."
                    return
                }
                try await GitHubSecretsService.shared.setSecret(token: token, repo: repo, name: secret, value: value)
                saved.append(secret)
            }
            let names = (try? await GitHubSecretsService.shared.secretNames(token: token, repo: repo)) ?? []
            let missing = saved.filter { !names.contains($0) }
            lastSecretsStatus = missing.isEmpty
                ? "Saved to GitHub secrets: \(saved.joined(separator: ", ")). Workflows read them at runtime; values are never shown again."
                : "GitHub accepted the writes but these names aren't listed yet: \(missing.joined(separator: ", ")). Check repo Settings → Secrets → Actions."
            log(.success, "Connection secrets saved", "\(saved.joined(separator: ", ")) set on \(repo) for \(connectionMethod.title).")
        } catch {
            lastSecretsStatus = "Saving secrets failed: \(error.localizedDescription) Fallback: add them manually at github.com/\(repo)/settings/secrets/actions (same names)."
            log(.error, "Secret save failed", error.localizedDescription)
        }
    }

    private func requireRepoForSecrets() -> (token: String, repo: String)? {
        guard let token = githubToken else {
            lastSecretsStatus = "Connect GitHub first (Settings), then provision your repository."
            return nil
        }
        guard let repo = repoFullName else {
            lastSecretsStatus = "Provision your model-cloud repository first, then save secrets."
            return nil
        }
        return (token, repo)
    }

    // MARK: Install / start / stop (real Actions state)

    private func requireRepo() -> (token: String, repo: String)? {
        guard let token = githubToken else {
            log(.warning, "GitHub not connected", "Connect GitHub in Settings before installing or starting models."); return nil
        }
        guard let repo = repoFullName else {
            log(.warning, "Repository not provisioned", "Open Settings and tap “Provision my model cloud” first."); return nil
        }
        return (token, repo)
    }

    func install(model: AIModel, quantization: String, format: String) async {
        guard let (token, repo) = requireRepo() else { selectedTab = .settings; return }
        let started = Date()
        do {
            try await github.dispatch(token: token, repo: repo, workflow: "install-model.yml",
                                      inputs: ["model_id": model.id, "quantization": quantization, "format": format])
        } catch {
            log(.error, "Install dispatch failed", error.localizedDescription); return
        }
        var job = InstallationJob(hfID: model.id, quantization: quantization, kind: "Install")
        jobs.insert(job, at: 0)
        var rec = InstalledModel(hfID: model.id, displayName: model.displayName, author: model.author,
                                 pipelineTag: model.pipelineTag, quantization: quantization, format: format,
                                 fileSizeBytes: model.fileSizeBytes, license: model.license,
                                 status: .installing, statusMessage: "Dispatched to GitHub Actions")
        installed.removeAll { $0.hfID == model.id && $0.quantization == quantization }
        installed.insert(rec, at: 0); save()
        log(.info, "Installation started", "\(model.id) (\(quantization)) dispatched to install-model.yml.")
        selectedTab = .myModels

        let task = Task { [weak self] in
            guard let self else { return }
            await self.pollInstall(jobID: job.id, installedID: rec.id, token: token, repo: repo, started: started, hfID: model.id)
        }
        pollTasks[rec.id] = task
        _ = job; _ = rec
    }

    private func pollInstall(jobID: UUID, installedID: UUID, token: String, repo: String, started: Date, hfID: String) async {
        // Bounded polling (~25 min) while the workflow runs; state always comes from GitHub.
        for _ in 0..<150 {
            if Task.isCancelled { return }
            try? await Task.sleep(nanoseconds: 10_000_000_000)
            guard let run = try? await github.latestRun(token: token, repo: repo, workflow: "install-model.yml", after: started) else { continue }
            updateJob(id: jobID) { j in j.runID = Int64(run.id); j.runURL = run.htmlURL }
            updateInstalled(id: installedID) { m in m.workflowRunID = Int64(run.id); m.runURL = run.htmlURL; m.lastCheckedAt = Date() }
            if let steps = try? await github.runSteps(token: token, repo: repo, runID: run.id), !steps.isEmpty {
                let done = steps.filter { $0.status == "completed" }.count
                let current = steps.first { $0.status == "in_progress" }?.name
                    ?? steps.last(where: { $0.status == "completed" })?.name ?? "Running"
                updateJob(id: jobID) { j in j.phase = current; j.progress = Double(done) / Double(steps.count) }
                updateInstalled(id: installedID) { $0.statusMessage = current }
            }
            if run.isFinished {
                if run.succeeded {
                    // Verify against the registry committed back to the user's repo.
                    var verified = false
                    for _ in 0..<6 {
                        if let text = try? await github.getFileText(token: token, repo: repo, path: "models/registry.json"),
                           text.text.contains(hfID) { verified = true; break }
                        try? await Task.sleep(nanoseconds: 5_000_000_000)
                    }
                    updateJob(id: jobID) { $0.isFinished = true; $0.succeeded = true; $0.progress = 1; $0.phase = "Installed" }
                    updateInstalled(id: installedID) { m in m.status = .installed; m.statusMessage = verified ? "Installed & verified in registry" : "Workflow succeeded (registry check pending)"; m.installedAt = Date(); m.lastError = nil }
                    log(.success, "Model installed", "\(hfID) installed and recorded in models/registry.json.")
                } else {
                    updateJob(id: jobID) { $0.isFinished = true; $0.succeeded = false; $0.phase = "Failed"; $0.errorMessage = "Workflow concluded \(run.conclusion ?? "failure")" }
                    updateInstalled(id: installedID) { m in m.status = .failed; m.statusMessage = "Install workflow failed"; m.lastError = run.htmlURL }
                    log(.error, "Installation failed", "\(hfID) — see the GitHub Actions run for step logs.")
                }
                save(); return
            }
            save()
        }
        updateInstalled(id: installedID) { $0.statusMessage = "Still waiting on GitHub Actions — check Activity or the run page." }
        save()
    }

    func start(_ model: InstalledModel) async {
        guard let (token, repo) = requireRepo() else { selectedTab = .settings; return }
        let started = Date()
        do {
            try await github.dispatch(token: token, repo: repo, workflow: "start-model.yml", inputs: [
                "model_id": model.hfID, "quantization": model.quantization, "format": model.format,
                "duration_minutes": sessionMinutes,
                "connection_method": connectionMethod.rawValue,
                "tailscale_hostname": tailscaleHostname])
        } catch { log(.error, "Start dispatch failed", error.localizedDescription); return }
        updateInstalled(id: model.id) { m in m.status = .starting; m.statusMessage = "Session workflow dispatched (\(sessionMinutes) min)" }
        log(.info, "Starting \(model.displayName)", "Dispatched start-model.yml for \(sessionMinutes) minutes. A hosted runner stops when the job ends.")
        save()
        let task = Task { [weak self] in
            guard let self else { return }
            await self.pollStart(installedID: model.id, token: token, repo: repo, started: started, hfID: model.hfID)
        }
        pollTasks[model.id] = task
    }

    private func pollStart(installedID: UUID, token: String, repo: String, started: Date, hfID: String) async {
        for _ in 0..<180 {
            if Task.isCancelled { return }
            try? await Task.sleep(nanoseconds: 15_000_000_000)
            // 1) Tunnel endpoint committed by the workflow.
            if let file = try? await github.getFileText(token: token, repo: repo, path: "status/endpoint.json"),
               let data = file.text.data(using: .utf8),
               let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
               let url = obj["url"] as? String, !url.isEmpty,
               runtimeBaseURL != url {
                runtimeBaseURL = url; save()
                log(.info, "Runtime endpoint published", "Tunnel URL written to status/endpoint.json. Checking health…")
            }
            // 2) Health check against whatever endpoint we have.
            if !runtimeBaseURL.isEmpty {
                if let health = try? await RuntimeService.shared.health(baseURL: runtimeBaseURL, token: runtimeToken) {
                    runtimeHealth = health
                    if health.loaded == true {
                        updateInstalled(id: installedID) { m in m.status = .running; m.statusMessage = "Runtime healthy · model loaded" }
                        log(.success, "Model running", "\(hfID) is loaded and answering health checks.")
                        save(); return
                    } else {
                        updateInstalled(id: installedID) { $0.statusMessage = "Runtime up — loading model…" }
                    }
                }
            }
            // 3) Workflow state.
            if let run = try? await github.latestRun(token: token, repo: repo, workflow: "start-model.yml", after: started) {
                updateInstalled(id: installedID) { m in m.workflowRunID = Int64(run.id); m.runURL = run.htmlURL }
                if run.isFinished {
                    if run.succeeded {
                        updateInstalled(id: installedID) { $0.statusMessage = "Session ended (hosted job finished). Start again to resume."; if $0.status == .starting { $0.status = .stopped } }
                        log(.warning, "Session ended", "The start workflow finished. Hosted runners do not stay alive after a job.")
                    } else if installed.first(where: { $0.id == installedID })?.status != .running {
                        updateInstalled(id: installedID) { $0.status = .failed; $0.statusMessage = "Start workflow failed"; $0.lastError = run.htmlURL }
                        log(.error, "Start failed", "See the GitHub Actions run logs.")
                    }
                    save(); return
                }
            }
            save()
        }
    }

    func stop(_ model: InstalledModel) async {
        if let runID = model.workflowRunID, let token = githubToken, let repo = repoFullName {
            try? await github.cancelRun(token: token, repo: repo, runID: Int(runID))
            log(.info, "Session cancelled", "Cancelled GitHub Actions run \(runID).")
        }
        if !runtimeBaseURL.isEmpty { await RuntimeService.shared.stopModel(baseURL: runtimeBaseURL, token: runtimeToken) }
        pollTasks[model.id]?.cancel()
        updateInstalled(id: model.id) { m in m.status = .stopped; m.statusMessage = "Stopped" }
        save()
    }

    func deleteInstalled(_ model: InstalledModel) {
        pollTasks[model.id]?.cancel()
        installed.removeAll { $0.id == model.id }
        log(.info, "Removed \(model.displayName)", "Removed from this device. Cached files remain in the GitHub Actions cache / runner until evicted.")
        save()
    }

    func refreshRuntimeHealth() async {
        guard !runtimeBaseURL.isEmpty else { runtimeHealthError = "No runtime URL configured."; return }
        isCheckingRuntime = true; defer { isCheckingRuntime = false }
        do {
            let h = try await RuntimeService.shared.health(baseURL: runtimeBaseURL, token: runtimeToken)
            runtimeHealth = h; runtimeHealthError = nil
            if let loadedModel = h.model, h.loaded == true,
               let idx = installed.firstIndex(where: { $0.hfID == loadedModel }) {
                installed[idx].status = .running; installed[idx].statusMessage = "Runtime healthy · model loaded"
                save()
            }
        } catch {
            runtimeHealthError = error.localizedDescription
            runtimeHealth = nil
        }
    }

    func runDiagnostics() async {
        guard let (token, repo) = requireRepo() else { selectedTab = .settings; return }
        do {
            try await github.dispatch(token: token, repo: repo, workflow: "diagnostics.yml", inputs: [:])
            log(.info, "Diagnostics dispatched", "Results will be committed to status/diagnostics.json in your repository.")
        } catch { log(.error, "Diagnostics failed", error.localizedDescription) }
    }

    func makeRunnerRegistrationToken() async -> String? {
        guard let (token, repo) = requireRepo() else { selectedTab = .settings; return nil }
        do {
            let t = try await github.runnerRegistrationToken(token: token, repo: repo)
            log(.warning, "Runner token created", "Valid for 1 hour. Shown once — treat it like a password.")
            return t
        } catch { log(.error, "Runner token failed", error.localizedDescription); return nil }
    }

    // MARK: helpers
    private func updateJob(id: UUID, _ f: (inout InstallationJob) -> Void) {
        guard let i = jobs.firstIndex(where: { $0.id == id }) else { return }
        f(&jobs[i]); jobs[i].updatedAt = Date()
    }
    private func updateInstalled(id: UUID, _ f: (inout InstalledModel) -> Void) {
        guard let i = installed.firstIndex(where: { $0.id == id }) else { return }
        f(&installed[i])
    }
    func installedRecord(hfID: String, quantization: String) -> InstalledModel? {
        installed.first { $0.hfID == hfID && $0.quantization == quantization }
    }
}
