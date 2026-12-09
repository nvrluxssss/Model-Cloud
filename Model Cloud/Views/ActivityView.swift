import SwiftUI

struct ActivityView: View {
    @Environment(AppState.self) private var state

    var body: some View {
        NavigationStack {
            Group {
                if state.activity.isEmpty && state.jobs.isEmpty {
                    ContentUnavailableView("Nothing happening yet", systemImage: "waveform.path.ecg",
                                           description: Text("Installs, workflow runs, runtime events and errors will appear here with real GitHub Actions state."))
                } else {
                    List {
                        if !state.jobs.isEmpty {
                            Section("Jobs") {
                                ForEach(state.jobs) { job in
                                    VStack(alignment: .leading, spacing: 6) {
                                        HStack {
                                            Text(job.hfID).font(.subheadline.weight(.semibold)).lineLimit(1)
                                            Spacer()
                                            jobStatus(job)
                                        }
                                        if !job.isFinished || job.progress < 1 {
                                            ProgressView(value: job.progress)
                                        }
                                        Text("\(job.kind) · \(job.quantization) · \(job.phase) · \(job.createdAt.formatted(date: .abbreviated, time: .shortened))")
                                            .font(.caption).foregroundStyle(.secondary)
                                        if let err = job.errorMessage { Text(err).font(.caption).foregroundStyle(.red) }
                                        if let url = job.runURL, let u = URL(string: url) {
                                            Link("Open GitHub Actions run", destination: u).font(.caption)
                                        }
                                    }
                                }
                            }
                        }
                        if !state.activity.isEmpty {
                            Section("Events") {
                                ForEach(state.activity) { e in
                                   _stackRow(e)
                                }
                                .onDelete { idx in
                                    for i in idx { state.activity.remove(at: i) }
                                    state.save()
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("Activity")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button("Run diagnostics", systemImage: "stethoscope") { Task { await state.runDiagnostics() } }
                        Button("Refresh runtime health", systemImage: "arrow.clockwise") { Task { await state.refreshRuntimeHealth() } }
                    } label: { Image(systemName: "ellipsis.circle") }
                }
            }
        }
    }

    private func _stackRow(_ e: ActivityEvent) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon(e.level)).foregroundStyle(color(e.level)).frame(width: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text(e.title).font(.subheadline.weight(.semibold))
                Text(e.message).font(.caption).foregroundStyle(.secondary)
                Text(e.date.formatted(date: .abbreviated, time: .shortened)).font(.caption2).foregroundStyle(.tertiary)
            }
        }
    }
    private func jobStatus(_ job: InstallationJob) -> some View {
        Group {
            if job.isFinished {
                Label(job.succeeded == true ? "Done" : "Failed", systemImage: job.succeeded == true ? "checkmark.circle.fill" : "xmark.circle.fill")
                    .foregroundStyle(job.succeeded == true ? .green : .red)
            } else {
                Label("Running", systemImage: "arrow.triangle.2.circlepath").foregroundStyle(.orange)
            }
        }.font(.caption.weight(.semibold))
    }
    private func icon(_ l: ActivityLevel) -> String {
        switch l { case .info: "info.circle"; case .success: "checkmark.circle.fill"; case .warning: "exclamationmark.triangle.fill"; case .error: "xmark.octagon.fill" }
    }
    private func color(_ l: ActivityLevel) -> Color {
        switch l { case .info: .blue; case .success: .green; case .warning: .orange; case .error: .red }
    }
}
