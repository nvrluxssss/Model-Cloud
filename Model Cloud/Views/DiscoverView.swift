import SwiftUI

struct DiscoverView: View {
    @Environment(AppState.self) private var state
    @State private var query = ""
    @State private var category: ModelCategory = .all
    @State private var formatFilter: String? = nil
    @State private var searchResults: [AIModel]?
    @State private var isSearching = false

    private var allCatalog: [AIModel] {
        var seen = Set<String>(); var out: [AIModel] = []
        for m in state.featured + state.trending + state.recent where seen.insert(m.id).inserted { out.append(m) }
        return out
    }
    private func filtered(_ models: [AIModel]) -> [AIModel] {
        models.filter { m in
            (category == .all || category.matches(m)) &&
            (formatFilter == nil || m.formats.contains(formatFilter!))
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    header
                    infraCard
                    categoryChips
                    if let searchResults {
                        searchSection(searchResults)
                    } else if isSearching {
                        ProgressView("Searching Hugging Face…").frame(maxWidth: .infinity)
                    } else if state.catalogError != nil && state.featured.isEmpty {
                        ContentUnavailableView("Couldn't load the catalog", systemImage: "wifi.exclamationmark",
                                               description: Text(state.catalogError ?? ""))
                        Button("Retry", action: { Task { await state.loadCatalog() } })
                    } else {
                        featuredSection
                        trendingSection
                        recentSection
                        lightweightSection
                    }
                }
                .padding(.horizontal, 16).padding(.vertical, 12)
            }
            .navigationTitle("Discover")
            .navigationDestination(for: AIModel.self) { model in
                ModelDetailView(initial: model)
            }
            .searchable(text: $query, prompt: "Search models or authors on Hugging Face")
            .refreshable { await state.loadCatalog() }
            .task(id: query) {
                let q = query.trimmingCharacters(in: .whitespaces)
                if q.isEmpty { searchResults = nil; return }
                isSearching = true
                try? await Task.sleep(nanoseconds: 600_000_000)
                if Task.isCancelled { return }
                searchResults = await state.search(q)
                isSearching = false
            }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Your models, on your infrastructure.")
                .font(.title2.weight(.bold))
            Text("Discover open-weight models, check they fit, and install them through your own GitHub Actions environment. Hosted runners are ephemeral — the app says so plainly and offers self-hosted runners for persistent sessions.")
                .font(.subheadline).foregroundStyle(.secondary)
            HStack(spacing: 8) {
                Label("Live Hugging Face catalog", systemImage: "antenna.radiowaves.left.and.right")
                if state.isLoadingCatalog { ProgressView().controlSize(.small) }
            }
            .font(.caption.weight(.medium)).foregroundStyle(.secondary)
        }
    }

    private var infraCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Image(systemName: "server.rack").foregroundStyle(Color.accentColor)
                Text("GitHub infrastructure").font(.headline)
                Spacer()
                if state.githubUser != nil {
                    Label("@\(state.githubUser!.login)", systemImage: "checkmark.circle.fill").foregroundStyle(.green).font(.subheadline.weight(.semibold))
                }
            }
            if let repo = state.repoFullName {
                Label(repo, systemImage: "book.closed").font(.subheadline).foregroundStyle(.secondary)
                Text("Provisioned · workflows dispatch from the app · session runtime via Actions")
                    .font(.caption).foregroundStyle(.secondary)
            } else if state.isGitHubConnected {
                Text("Connected. Provision your private model-cloud repository in Settings to enable installs.")
                    .font(.subheadline).foregroundStyle(.secondary)
            } else {
                Text("Connect GitHub in Settings to provision your own Actions environment and install models. Browsing works without an account.")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            if !state.isGitHubConnected || state.repoFullName == nil {
                Button("Open Settings") { state.selectedTab = .settings }
                    .buttonStyle(.borderedProminent).controlSize(.small)
            }
        }
        .cardStyle()
    }

    private var categoryChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(ModelCategory.allCases) { c in
                    Button { category = c } label: {
                        Label(c.rawValue, systemImage: c.symbol)
                    }
                    .buttonStyle(.bordered)
                    .tint(category == c ? Color.accentColor : .secondary)
                    .controlSize(.small)
                }
                Divider().frame(height: 20)
                chip("GGUF", active: formatFilter == "GGUF") { formatFilter = formatFilter == "GGUF" ? nil : "GGUF" }
                chip("Safetensors", active: formatFilter == "Safetensors") { formatFilter = formatFilter == "Safetensors" ? nil : "Safetensors" }
            }
        }
    }
    private func chip(_ title: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(title, action: action).buttonStyle(.bordered).controlSize(.small).tint(active ? .accentColor : .secondary)
    }

    @ViewBuilder private func searchSection(_ results: [AIModel]) -> some View {
        let list = filtered(results)
        SectionTitle(title: "Results for “\(query)”", count: list.count)
        if list.isEmpty {
            ContentUnavailableView("No models match", systemImage: "magnifyingglass")
        } else {
            ForEach(list) { m in NavigationLink(value: m) { ModelCard(model: m) }.buttonStyle(.plain) }
        }
    }

    private var featuredSection: some View {
        let list = filtered(state.featured)
        return Group {
            if !list.isEmpty {
                SectionTitle(title: "Featured", count: list.count)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 12) {
                        ForEach(list) { m in
                            NavigationLink(value: m) { ModelCard(model: m, compact: true) }.buttonStyle(.plain)
                        }
                    }
                }
            }
        }
    }
    private var trendingSection: some View {
        let list = filtered(state.trending)
        return Group {
            if !list.isEmpty {
                SectionTitle(title: "Trending downloads", count: list.count)
                VStack(spacing: 10) {
                    ForEach(Array(list.prefix(10))) { m in
                        NavigationLink(value: m) { ModelCard(model: m) }.buttonStyle(.plain)
                    }
                }
            }
        }
    }
    private var recentSection: some View {
        let list = filtered(state.recent)
        return Group {
            if !list.isEmpty {
                SectionTitle(title: "Recently added", count: list.count)
                VStack(spacing: 10) {
                    ForEach(Array(list.prefix(8))) { m in
                        NavigationLink(value: m) { ModelCard(model: m) }.buttonStyle(.plain)
                    }
                }
            }
        }
    }
    private var lightweightSection: some View {
        let list = allCatalog.filter { ( $0.parameterCountB ?? .infinity) <= 3 && category.matches($0) }
        return Group {
            if !list.isEmpty {
                SectionTitle(title: "Recommended lightweight models", count: list.count)
                Text("Small enough for CPU GitHub runners — these are the fastest path to a real chat session.")
                    .font(.subheadline).foregroundStyle(.secondary)
                VStack(spacing: 10) {
                    ForEach(Array(list.prefix(6))) { m in
                        NavigationLink(value: m) { ModelCard(model: m) }.buttonStyle(.plain)
                    }
                }
            }
        }
    }
}

struct SectionTitle: View {
    let title: String; let count: Int
    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).font(.title3.weight(.bold))
            Spacer()
            Text("\(count)").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                .padding(.horizontal, 7).padding(.vertical, 3).background(Color.secondary.opacity(0.14), in: Capsule())
        }
    }
}
