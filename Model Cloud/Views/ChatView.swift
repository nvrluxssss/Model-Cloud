import SwiftUI
import UIKit

struct ChatView: View {
    @Environment(AppState.self) private var state
    let model: InstalledModel
    @State private var messages: [ChatMessage] = []
    @State private var draft = ""
    @State private var isStreaming = false
    @State private var streamTask: Task<Void, Never>?
    @State private var showSettings = false
    @State private var errorText: String?

    private var storageKey: String { "chat-\(model.hfID)-\(model.quantization)" }
    private var runningModels: [InstalledModel] { state.installed.filter { $0.status == .running } }

    var body: some View {
        VStack(spacing: 0) {
            if runningModels.count > 1 {
                Picker("Model", selection: Binding(get: { model.id }, set: { _ in })) {
                    ForEach(runningModels) { m in Text(m.displayName).tag(m.id) }
                }.pickerStyle(.segmented).padding(.horizontal).padding(.top, 8)
            }
            runtimeWarning
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 14) {
                        if messages.isEmpty {
                            ContentUnavailableView("Chat with \(model.displayName)", systemImage: "bubble.left.and.text.bubble.right",
                                                   description: Text("Streaming from your runtime at \(state.runtimeBaseURL.isEmpty ? "—" : state.runtimeBaseURL). Nothing leaves your infrastructure except through that authenticated endpoint."))
                        }
                        ForEach(messages) { msg in bubble(msg).id(msg.id) }
                    }
                    .padding(16)
                }
                .onChange(of: messages.count) { _, _ in
                    if let last = messages.last { withAnimation { proxy.scrollTo(last.id, anchor: .bottom) } }
                }
            }
            if let errorText {
                Text(errorText).font(.caption).foregroundStyle(.red).padding(.horizontal).padding(.bottom, 4)
            }
            composer
        }
        .navigationTitle(model.displayName).navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { showSettings = true } label: { Image(systemName: "slider.horizontal.3") }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button("Clear conversation", systemImage: "trash", role: .destructive) { messages = []; save() }
                    if let last = messages.last(where: { $0.role == "assistant" }) {
                        Button("Copy last response", systemImage: "doc.on.doc") { UIPasteboard.general.string = last.content }
                    }
                } label: { Image(systemName: "ellipsis.circle") }
            }
        }
        .sheet(isPresented: $showSettings) { generationSettings }
        .onAppear(perform: load)
        .onDisappear { streamTask?.cancel() }
    }

    @ViewBuilder private var runtimeWarning: some View {
        if state.runtimeBaseURL.isEmpty {
            Label("No runtime endpoint yet. Start the model and wait for the tunnel/self-hosted URL in Settings, then try again.", systemImage: "exclamationmark.triangle")
                .font(.caption).foregroundStyle(.orange).padding(10).frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.orange.opacity(0.10))
        } else if state.runtimeToken.isEmpty {
            Label("Runtime token is empty in Settings — chat will be rejected by the authenticated runtime.", systemImage: "key")
                .font(.caption).foregroundStyle(.orange).padding(10).frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.orange.opacity(0.10))
        }
    }

    private var composer: some View {
        HStack(alignment: .bottom, spacing: 8) {
            TextField("Message \(model.displayName)…", text: $draft, axis: .vertical)
                .lineLimit(1...5)
                .textFieldStyle(.roundedBorder)
                .onSubmit { send() }
            if isStreaming {
                Button { streamTask?.cancel(); isStreaming = false } label: { Image(systemName: "stop.circle.fill") }
                    .font(.title2).accessibilityLabel("Stop generation")
            } else {
                Button(action: send) { Image(systemName: "arrow.up.circle.fill") }
                    .font(.title2).disabled(draft.trimmingCharacters(in: .whitespaces).isEmpty)
                    .accessibilityLabel("Send")
            }
        }
        .padding(12)
        .background(.regularMaterial)
    }

    private func bubble(_ msg: ChatMessage) -> some View {
        HStack(alignment: .top, spacing: 8) {
            if msg.role == "user" { Spacer(minLength: 40) }
            VStack(alignment: .leading, spacing: 6) {
                if msg.role == "assistant" {
                    HStack(spacing: 6) {
                        Text(model.displayName).font(.caption.weight(.semibold)).foregroundStyle(.secondary).lineLimit(1)
                        if isStreaming, msg.id == messages.last?.id { ProgressView().controlSize(.mini) }
                        Spacer()
                        Button { UIPasteboard.general.string = msg.content } label: { Image(systemName: "doc.on.doc").font(.caption) }
                            .accessibilityLabel("Copy response")
                    }
                }
                if msg.role == "user" {
                    Text(msg.content).textSelection(.enabled)
                } else {
                    MarkdownText(text: msg.content.isEmpty ? "…" : msg.content)
                }
            }
            .padding(12)
            .background(msg.role == "user" ? Color.accentColor.opacity(0.16) : Color.secondary.opacity(0.10),
                        in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            if msg.role == "assistant" { Spacer(minLength: 40) }
        }
    }

    private var generationSettings: some View {
        NavigationStack {
            Form {
                Section("Generation") {
                    LabeledContent("Temperature \(String(format: "%.1f", state.temperature))") {
                        Slider(value: Binding(get: { state.temperature }, set: { state.temperature = $0; state.save() }), in: 0...1.5, step: 0.1)
                    }
                    Stepper("Max tokens: \(state.maxTokens)", value: Binding(get: { state.maxTokens }, set: { state.maxTokens = $0; state.save() }), in: 64...2048, step: 64)
                }
                Section("Runtime") {
                    LabeledContent("Endpoint", value: state.runtimeBaseURL.isEmpty ? "Not set" : state.runtimeBaseURL)
                    LabeledContent("Model", value: "\(model.hfID) (\(model.quantization))")
                    Button("Regenerate last response") { regenerate() }
                }
            }
            .navigationTitle("Chat settings")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { showSettings = false } } }
        }
        .presentationDetents([.medium])
    }

    private func load() {
        if let data = UserDefaults.standard.data(forKey: storageKey),
           let decoded = try? JSONDecoder().decode([ChatMessage].self, from: data) { messages = decoded }
    }
    private func save() {
        if let data = try? JSONEncoder().encode(messages) { UserDefaults.standard.set(data, forKey: storageKey) }
    }

    private func send() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !isStreaming else { return }
        draft = ""
        messages.append(ChatMessage(role: "user", content: text))
        save()
        streamResponse()
    }

    private func regenerate() {
        showSettings = false
        if let idx = messages.lastIndex(where: { $0.role == "assistant" }) { messages.remove(at: idx) }
        guard messages.contains(where: { $0.role == "user" }) else { return }
        streamResponse()
    }

    private func streamResponse() {
        isStreaming = true; errorText = nil
        var assistant = ChatMessage(role: "assistant", content: "", modelID: model.hfID)
        messages.append(assistant)
        let snapshot = messages.filter { $0.id != assistant.id }
        streamTask = Task {
            do {
                for try await delta in RuntimeService.shared.streamChat(
                    baseURL: state.runtimeBaseURL, token: state.runtimeToken, model: model.hfID,
                    messages: snapshot, temperature: state.temperature, maxTokens: state.maxTokens) {
                    if Task.isCancelled { break }
                    if let i = messages.firstIndex(where: { $0.id == assistant.id }) { messages[i].content += delta }
                }
                if let i = messages.firstIndex(where: { $0.id == assistant.id }), messages[i].content.isEmpty {
                    messages[i].content = "(the runtime returned no text — check /health and /logs)"
                }
            } catch {
                if let i = messages.firstIndex(where: { $0.id == assistant.id }) {
                    messages[i].content = "⚠️ \(error.localizedDescription)"
                    messages[i].isError = true
                }
                errorText = error.localizedDescription
            }
            isStreaming = false
            save()
        }
    }
}
