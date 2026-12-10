import SwiftUI

struct MyModelsView: View {
    @Environment(AppState.self) private var state
    @State private var busyID: UUID?

    var body: some View {
        NavigationStack {
            Group {
                if state.installed.isEmpty && state.jobs.isEmpty {
                    ContentUnavailableView {
                        Label("No models yet", systemImage: "cube.box")
                    } description: {
                        Text("Discover a model and tap Install. It downloads and verifies in your GitHub Actions environment, then appears here.")
                    } actions: {
                        Button("Browse Discover") { state.selectedTab = .discover }.buttonStyle(.borderedProminent)
                    }
                } else {
                    List {
                        if !state.jobs.filter({ !$0.isFinished }).isEmpty {
                            Section("Active jobs") {
                                ForEach(state.jobs.filter { !$0.isFinished }) { job in
                                    VStack(alignment: .leading, spacing: 6) {
                                        HStack { Text(job.hfID).font(.subheadline.weight(.semibold)).lineLimit(1); Spacer(); Text("\(Int(job.progress*100))%").font(.caption).foregroundStyle(.secondary) }
                                        ProgressView(value: job.progress)
                                        Text("\(job.kind) · \(job.phase)").font(.caption).foregroundStyle(.secondary)
                                        if let url = job.runURL, let u = URL(string: url) { Link("View GitHub Actions run", destination: u).font(.caption) }
                                    }
                                }
                            }
                        }
                        Section("Installed models") {
                            ForEach(state.installed) { m in
                                VStack(alignment: .leading, spacing: 10) {
                                    HStack(alignment: .top) {
                                        VStack(alignment: .leading, spacing: 3) {
                                            Text(m.displayName).font(.headline)
                                            Text("\(m.author) · \(m.idString)").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                        }
                                        Spacer(); StatusBadge(status: m.status)
                                    }
                                    HStack(spacing: 6) {
                                        MetaChip(text: m.hfID)
                                        MetaChip(text: m.quantization)
                                        MetaChip(text: m.format)
                                        MetaChip(text: ByteCountFormatter.human(m.fileSizeBytes))
                                        if let lic = m.license { MetaChip(text: lic.uppercased()) }
                                    }
                                    if !m.statusMessage.isEmpty {
                                        Text(m.statusMessage).font(.caption).foregroundStyle(.secondary)
                                    }
                                    if let err = m.lastError, err.hasPrefix("http") {
                                        if let u = URL(string: err) { Link("Open failing run", destination: u).font(.caption) }
                                    } else if let err = m.lastError, !err.isEmpty {
                                        Text(err).font(.caption).foregroundStyle(.red).lineLimit(2)
                                    }
                                    if m.status == .running, let health = state.runtimeHealth {
                                        Text("Runtime: \(health.model ?? m.hfID) · uptime \(Int(health.uptimeSeconds ?? 0))s" + (health.resources?.memoryUsedGB.map { " · \(String(format: "%.1f", $0)) GB RAM" } ?? ""))
                                            .font(.caption).foregroundStyle(.secondary)
                                    }
                                    actionRow(m)
                                }
                                .padding(.vertical, 6)
                            }
                            .onDelete { idx in
                                for i in idx { state.deleteInstalled(state.installed[i]) }
                            }
                        }
                    }
                    .refreshable { await state.refreshRuntimeHealth() }
                }
            }
            .navigationTitle("My Models")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { Task { await state.refreshRuntimeHealth() } } label: { Image(systemName: "arrow.clockwise") }
                        .accessibilityLabel("Refresh runtime health")
                }
            }
        }
    }

    @ViewBuilder private func actionRow(_ m: InstalledModel) -> some View {
        HStack(spacing: 8) {
            let busy = busyID == m.id
            switch m.status {
            case .installed, .stopped, .failed:
                Button(busy ? "Starting…" : "Start") {
                    busyID = m.id; Task { await state.start(m); busyID = nil }
                }.buttonStyle(.borderedProminent).controlSize(.small).disabled(busy || state.repoFullName == nil)
            case .starting, .installing:
                Button("Stop") { Task { await state.stop(m) } }.buttonStyle(.bordered).controlSize(.small)
            case .running:
                NavigationLink {
                    ChatView(model: m)
                } label: { Label("Chat", systemImage: "bubble.left.and.bubble.right.fill") }
                .buttonStyle(.borderedProminent).controlSize(.small)
                Button("Restart") {
                    busyID = m.id
                    Task { await state.stop(m); await state.start(m); busyID = nil }
                }.buttonStyle(.bordered).controlSize(.small).disabled(busy)
                Button("Stop") { Task { await state.stop(m) } }.buttonStyle(.bordered).controlSize(.small)
            }
            if let url = m.runURL, let u = URL(string: url) {
                Link(destination: u) { Image(systemName: "arrow.up.forward.square") }.font(.subheadline)
            }
            Spacer()
        }
    }
}

extension InstalledModel {
    var idString: String { hfID }
}
