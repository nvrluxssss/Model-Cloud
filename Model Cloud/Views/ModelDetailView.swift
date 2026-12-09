import SwiftUI

struct ModelDetailView: View {
    @Environment(AppState.self) private var state
    let initial: AIModel
    @State private var model: AIModel?
    @State private var selectedQuant: String?
    @State private var useCustomEnv = false
    @State private var isInstalling = false
    @State private var showLicenseWarning = false

    private var display: AIModel { model ?? initial }
    private var format: String {
        let q = (selectedQuant ?? "").uppercased()
        if q.contains("FP16") || q.contains("SAFETENSORS") { return "Safetensors" }
        return display.ggufFiles.isEmpty && !display.safetensorsFiles.isEmpty ? "Safetensors" : "GGUF"
    }
    private var environment: EnvironmentProfile { useCustomEnv ? state.customEnvironment : .githubHosted }
    private var report: CompatibilityReport {
        CompatibilityEngine.assess(model: display, quantization: selectedQuant ?? "Q4_K_M", format: format, environment: environment)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                header
                if let license = display.license {
                    licenseRow(license)
                }
                if display.isGated {
                    Label("Gated repository — downloads may require accepting the license on Hugging Face and an HF_TOKEN secret in your repo.", systemImage: "lock")
                        .font(.subheadline).foregroundStyle(.orange)
                }
                quantPicker
                compatibilitySection
                factsSection
                filesSection
                installSection
            }
            .padding(16)
        }
        .navigationTitle(display.displayName).navigationBarTitleDisplayMode(.inline)
        .task {
            if let d = await state.detail(for: initial) { model = d }
            if selectedQuant == nil {
                selectedQuant = display.quantizations.contains("Q4_K_M") ? "Q4_K_M" : display.quantizations.first
            }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(display.displayName).font(.title.weight(.bold))
            Text(display.author).font(.title3).foregroundStyle(.secondary)
            HStack(spacing: 12) {
                Label("\(display.downloads.formatted()) downloads", systemImage: "arrow.down.circle")
                Label("\(display.likes.formatted()) likes", systemImage: "heart")
            }.font(.subheadline).foregroundStyle(.secondary)
            Text(display.tags.filter { !["gguf", "safetensors"].contains($0) }.prefix(12).joined(separator: " · "))
                .font(.caption).foregroundStyle(.secondary)
            CompatibilityBadge(state: report.state)
            if display.fileSizeIsEstimate {
                Text("Size is estimated from parameter count — exact files weren't reported by the Hub.").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func licenseRow(_ license: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "doc.text").foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text("License: \(license)").font(.subheadline.weight(.semibold))
                Text(display.isCommercialUseAllowed == true
                     ? "Permissive license — commercial use generally allowed. Still read the model card."
                     : "May restrict commercial use. Model Cloud never assumes a model is free for commercial use — verify on the model card first.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .cardStyle()
    }

    private var quantPicker: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Quantization").font(.headline)
            Text("Smaller quantizations download faster and fit CPU runners; larger ones are higher quality. Pick deliberately — the compatibility check below uses this choice.")
                .font(.caption).foregroundStyle(.secondary)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(display.quantizations, id: \.self) { q in
                        Button(q) { selectedQuant = q }
                            .buttonStyle(.bordered)
                            .tint(selectedQuant == q ? .accentColor : .secondary)
                            .controlSize(.small)
                    }
                }
            }
        }
    }

    private var compatibilitySection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Compatibility").font(.headline); Spacer(); CompatibilityBadge(state: report.state)
            }
            Picker("Environment", selection: $useCustomEnv) {
                Text("GitHub Actions hosted").tag(false)
                Text("My Linux machine").tag(true)
            }.pickerStyle(.segmented)
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
                GridRow { Text("Environment").foregroundStyle(.secondary); Text(environment.name).fontWeight(.medium) }
                GridRow { Text("RAM / disk free").foregroundStyle(.secondary); Text(String(format: "%.0f GB / %.0f GB", environment.ramGB, environment.diskFreeGB)) }
                GridRow { Text("Estimated download").foregroundStyle(.secondary); Text(report.estimatedDownloadGB.gbString) }
                GridRow { Text("Estimated disk need").foregroundStyle(.secondary); Text(report.estimatedDiskGB.gbString) }
                GridRow { Text("Estimated RAM use").foregroundStyle(.secondary); Text(report.estimatedRAMGB.gbString) }
                GridRow { Text("Runtime").foregroundStyle(.secondary); Text(report.runtime) }
            }.font(.subheadline)
            ForEach(report.reasons.indices, id: \.self) { i in
                Label(report.reasons[i], systemImage: "info.circle").font(.caption).foregroundStyle(.secondary)
            }
            if let rec = report.recommendedQuantization {
                Button("Use recommended \(rec)") { selectedQuant = rec; if format == "GGUF" {} }
                    .buttonStyle(.borderedProminent).controlSize(.small)
            }
        }
        .cardStyle()
    }

    private var factsSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Facts").font(.headline)
            fact("Parameter count", display.parameterCountB.map { String(format: "%gB", $0) } ?? "Not reported")
            fact("Download size", ByteCountFormatter.human(display.fileSizeBytes))
            fact("Formats", display.formats.joined(separator: ", "))
            fact("Category", display.category.rawValue)
            fact("Context length", display.contextLength.map { "\($0.formatted()) tokens" } ?? "Not reported in tags")
            fact("License", display.license ?? "Not specified — check model card")
            fact("Pipeline", display.pipelineTag ?? "—")
            fact("Created", display.createdAt.map { $0.formatted(date: .abbreviated, time: .omitted) } ?? "—")
        }
        .cardStyle()
    }
    private func fact(_ k: String, _ v: String) -> some View {
        HStack { Text(k).foregroundStyle(.secondary); Spacer(); Text(v).fontWeight(.medium).multilineTextAlignment(.trailing) }.font(.subheadline)
    }

    @ViewBuilder private var filesSection: some View {
        let files = display.ggufFiles + display.safetensorsFiles
        if !files.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("Files in repository").font(.headline)
                ForEach(Array(files.prefix(12).enumerated()), id: \.offset) { _, f in
                    HStack {
                        Image(systemName: f.name.hasSuffix(".gguf") ? "cube" : "doc.badge.gearshape").foregroundStyle(.secondary)
                        Text(f.name).font(.caption.monospaced()).lineLimit(1)
                        Spacer()
                        if let s = f.size { Text(ByteCountFormatter.human(s)).font(.caption).foregroundStyle(.secondary) }
                    }
                }
                Text("Only allow-listed weight/config files are downloaded. Repository scripts are never executed.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .cardStyle()
        }
    }

    private var installSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            if state.repoFullName == nil {
                Label("Connect GitHub and provision your repository in Settings first — installs dispatch real GitHub Actions workflows in your account.",
                      systemImage: "link").font(.subheadline).foregroundStyle(.secondary)
                Button("Go to Settings") { state.selectedTab = .settings }
                    .buttonStyle(.borderedProminent)
            } else if report.state == .notSupported {
                Label("Not supported in this environment. Choose a smaller quantization or your own machine above.", systemImage: "xmark.shield")
                    .font(.subheadline).foregroundStyle(.red)
            } else {
                Button {
                    if display.isCommercialUseAllowed == false { showLicenseWarning = true } else { Task { await doInstall() } }
                } label: {
                    if isInstalling { Label("Dispatching…", systemImage: "hourglass") } else { Label("Install \(selectedQuant ?? "") via GitHub Actions", systemImage: "arrow.down.circle.fill") }
                }
                .buttonStyle(.borderedProminent).disabled(isInstalling)
                Text("Dispatches install-model.yml in \(state.repoFullName ?? ""). Progress comes from real workflow steps — open My Models / Activity to watch it. Hosted runners are ephemeral: start a session when you want to chat.")
                    .font(.caption).foregroundStyle(.secondary)
                if let rec = state.installedRecord(hfID: display.id, quantization: selectedQuant ?? "") {
                    NavigationLink("View in My Models") { MyModelsView() }.font(.subheadline)
                    StatusBadge(status: rec.status)
                }
            }
        }
        .cardStyle()
        .confirmationDialog("Check the license first", isPresented: $showLicenseWarning) {
            Button("Install anyway", role: .destructive) { Task { await doInstall() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This model's license (\(display.license ?? "unknown")) may restrict commercial use. Install only if your use complies with the model card terms.")
        }
    }

    private func doInstall() async {
        isInstalling = true
        await state.install(model: display, quantization: selectedQuant ?? "Q4_K_M", format: format)
        if useCustomEnv { state.useCustomEnvironment = true; state.save() }
        isInstalling = false
    }
}
