import Foundation

// MARK: - Catalog model (Hugging Face Hub)

struct HFFile: Codable, Hashable, Sendable {
    var name: String
    var size: Int64?
    enum CodingKeys: String, CodingKey { case name = "rfilename"; case size }
}

struct AIModel: Codable, Identifiable, Hashable, Sendable {
    var id: String                 // Hugging Face repo id, e.g. "Qwen/Qwen2.5-7B-Instruct"
    var author: String
    var pipelineTag: String?
    var tags: [String]
    var downloads: Int
    var likes: Int
    var createdAt: Date?
    var license: String?
    var files: [HFFile]
    var usedStorage: Int64?
    var safetensorsParameters: Double?
    var gated: String?

    var displayName: String { id.split(separator: "/").last.map(String.init) ?? id }
    var isGated: Bool { (gated ?? "false") != "false" && gated != nil }

    /// Best available size in bytes: repo storage, else sum of file sizes, else parameter-based estimate.
    var fileSizeBytes: Int64 {
        if let usedStorage, usedStorage > 0 { return usedStorage }
        let sum = files.compactMap(\.size).reduce(0, +)
        if sum > 0 { return sum }
        if let params = parameterCountB {
            // Rough GGUF Q4 estimate (~0.56 bytes/parameter) — clearly an estimate.
            return Int64(params * 0.56 * 1_000_000_000)
        }
        return 0
    }
    var fileSizeIsEstimate: Bool {
        !(usedStorage ?? 0 > 0) && files.compactMap(\.size).reduce(0, +) == 0 && parameterCountB != nil
    }

    var parameterCountB: Double? {
        if let safetensorsParameters, safetensorsParameters > 0 { return safetensorsParameters / 1e9 }
        return Self.parseParameters(from: id)
    }

    static func parseParameters(from name: String) -> Double? {
        // Matches "7B", "0.5B", "1.5B", "70B", MoE "8x7B" / "47B-A3B" (uses total for disk sizing).
        let lowered = name.lowercased()
        let pattern = #"(\d+(?:\.\d+)?)\s*x\s*(\d+(?:\.\d+)?)b|(\d+(?:\.\d+)?)b\b"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let range = NSRange(lowered.startIndex..., in: lowered)
        guard let m = regex.firstMatch(in: lowered, range: range) else { return nil }
        func num(_ i: Int) -> Double? {
            guard i < m.numberOfRanges, m.range(at: i).location != NSNotFound,
                  let r = Range(m.range(at: i), in: lowered) else { return nil }
            return Double(lowered[r])
        }
        if let a = num(1), let b = num(2) { return a * b }
        return num(3)
    }

    var ggufFiles: [HFFile] { files.filter { $0.name.lowercased().hasSuffix(".gguf") } }
    var safetensorsFiles: [HFFile] { files.filter { $0.name.lowercased().hasSuffix(".safetensors") } }
    var formats: [String] {
        var f: [String] = []
        if !ggufFiles.isEmpty { f.append("GGUF") }
        if !safetensorsFiles.isEmpty { f.append("Safetensors") }
        return f.isEmpty ? ["Unknown"] : f
    }
    /// Quantization labels inferred from GGUF filenames, e.g. Q4_K_M.
    var quantizations: [String] {
        var quants = Set<String>()
        for file in ggufFiles {
            let upper = file.name.uppercased()
            for q in ["Q2_K","Q3_K_S","Q3_K_M","Q3_K_L","Q4_K_S","Q4_K_M","Q5_K_S","Q5_K_M","Q6_K","Q8_0","IQ2_XXS","IQ2_XS","IQ3_XXS","IQ3_XS","IQ4_XS","IQ4_NL","F16","F32"] where upper.contains(q) {
                quants.insert(q)
            }
        }
        if quants.isEmpty && !safetensorsFiles.isEmpty { quants.insert("FP16 (Safetensors)") }
        if quants.isEmpty { quants.insert("Default") }
        return quants.sorted()
    }
    var category: ModelCategory { ModelCategory.infer(from: self) }
    var contextLength: Int? {
        for tag in tags where tag.lowercased().hasPrefix("contextlength:") {
            return Int(tag.split(separator: ":").last ?? "")
        }
        return nil
    }
    var isCommercialUseAllowed: Bool? {
        guard let license else { return nil }
        let l = license.lowercased()
        if ["mit","apache-2.0","bsd","mpl-2.0","isc"].contains(l) { return true }
        return false
    }
}

enum ModelCategory: String, CaseIterable, Identifiable {
    case all = "All", chat = "Chat", coding = "Coding", reasoning = "Reasoning",
         vision = "Vision", embeddings = "Embedding", speech = "Speech", small = "Lightweight"
    var id: String { rawValue }
    var symbol: String {
        switch self {
        case .all: "square.grid.2x2"
        case .chat: "bubble.left.and.bubble.right"
        case .coding: "chevron.left.forwardslash.chevron.right"
        case .reasoning: "brain.head.profile"
        case .vision: "eye"
        case .embeddings: "vector"
        case .speech: "waveform"
        case .small: "feather"
        }
    }
    static func infer(from m: AIModel) -> ModelCategory {
        let text = (m.tags + [m.pipelineTag ?? "", m.id]).joined(separator: " ").lowercased()
        if text.contains("embedding") || text.contains("feature-extraction") { return .embeddings }
        if text.contains("vision") || text.contains("image-text") || text.contains("vl") || text.contains("-vl") { return .vision }
        if text.contains("speech") || text.contains("asr") || text.contains("whisper") || text.contains("tts") { return .speech }
        if text.contains("cod") || text.contains("devstral") || text.contains("starcoder") { return .coding }
        if text.contains("reason") || text.contains("deepseek-r1") || text.contains("think") { return .reasoning }
        if m.pipelineTag == "text-generation" || text.contains("instruct") || text.contains("chat") { return .chat }
        return .chat
    }
    func matches(_ m: AIModel) -> Bool {
        switch self {
        case .all: true
        case .small: (m.parameterCountB ?? .infinity) <= 3
        default: ModelCategory.infer(from: m) == self
        }
    }
}

// MARK: - Installed models & jobs

enum InstallStatus: String, Codable, CaseIterable {
    case installing = "Installing", installed = "Installed", starting = "Starting",
         running = "Running", stopped = "Stopped", failed = "Failed"
    var symbol: String {
        switch self {
        case .installing: "arrow.down.circle"
        case .installed: "checkmark.seal"
        case .starting, .stopped: "power"
        case .running: "play.circle.fill"
        case .failed: "exclamationmark.triangle"
        }
    }
}

struct InstalledModel: Codable, Identifiable, Hashable, Sendable {
    var id: UUID = UUID()
    var hfID: String
    var displayName: String
    var author: String
    var pipelineTag: String?
    var quantization: String
    var format: String
    var fileSizeBytes: Int64
    var license: String?
    var status: InstallStatus = .stopped
    var statusMessage: String = ""
    var workflowRunID: Int64?
    var runURL: String?
    var installedAt: Date?
    var lastCheckedAt: Date?
    var lastError: String?
}

struct InstallationJob: Codable, Identifiable, Hashable, Sendable {
    var id: UUID = UUID()
    var hfID: String
    var quantization: String
    var kind: String = "Install"
    var phase: String = "Queued"
    var progress: Double = 0
    var isFinished: Bool = false
    var succeeded: Bool? = nil
    var runID: Int64?
    var runURL: String?
    var errorMessage: String?
    var createdAt: Date = Date()
    var updatedAt: Date = Date()
}

enum ActivityLevel: String, Codable { case info, success, warning, error }

struct ActivityEvent: Codable, Identifiable, Hashable, Sendable {
    var id: UUID = UUID()
    var date: Date = Date()
    var level: ActivityLevel
    var title: String
    var message: String
}

// MARK: - Hardware / environment profile

struct EnvironmentProfile: Codable, Hashable, Sendable {
    var name: String
    var ramGB: Double
    var diskFreeGB: Double
    var cpuCores: Int
    var hasGPU: Bool
    var isEphemeral: Bool   // GitHub-hosted runner: dies when the job ends

    static let githubHosted = EnvironmentProfile(
        name: "GitHub Actions hosted runner", ramGB: 16, diskFreeGB: 14, cpuCores: 4, hasGPU: false, isEphemeral: true)
    var custom = EnvironmentProfile(
        name: "My Linux machine", ramGB: 32, diskFreeGB: 200, cpuCores: 8, hasGPU: false, isEphemeral: false)
}

// MARK: - Connection method (how the phone reaches the runtime)

enum ConnectionMethod: String, Codable, CaseIterable, Identifiable {
    case tailscale = "tailscale"
    case ngrok = "ngrok"
    case cloudflare = "cloudflare"
    case direct = "direct"

    var id: String { rawValue }
    var title: String {
        switch self {
        case .tailscale: "Tailscale"
        case .ngrok: "ngrok"
        case .cloudflare: "Cloudflare Tunnel"
        case .direct: "Direct / LAN"
        }
    }
    var symbol: String {
        switch self {
        case .tailscale: "lock.shield"
        case .ngrok: "network"
        case .cloudflare: "cloud.fill"
        case .direct: "house.lan"
        }
    }
    /// GitHub Actions secret that carries this method's credential.
    var secretName: String? {
        switch self {
        case .tailscale: "TS_AUTHKEY"
        case .ngrok: "NGROK_AUTHTOKEN"
        case .cloudflare: "CF_TUNNEL_TOKEN"
        case .direct: nil
        }
    }
    var credentialHelp: String {
        switch self {
        case .tailscale: "Create an auth key at login.tailscale.com/admin/settings/keys (ephemeral + tagged recommended). The runner joins your tailnet for the session; your iPhone must run the Tailscale app on the same tailnet to reach it."
        case .ngrok: "Authtoken from dashboard.ngrok.com/get-started/your-authtoken. Publishes a public https URL for the session."
        case .cloudflare: "Quick-tunnel token or remotely-managed tunnel token from dash.cloudflare.com → Zero Trust → Networks → Tunnels. Quick tunnels print a trycloudflare.com URL in the run log."
        case .direct: "No tunnel. For self-hosted runners on your LAN: the runtime is reached at the URL you set below."
        }
    }
}

// MARK: - Chat

struct ChatMessage: Codable, Identifiable, Hashable, Sendable {
    var id: UUID = UUID()
    var role: String   // "user" | "assistant" | "system"
    var content: String
    var date: Date = Date()
    var modelID: String? = nil
    var isError: Bool = false
}

struct RuntimeHealth: Codable, Sendable {
    var status: String?
    var model: String?
    var quantization: String?
    var loaded: Bool?
    var uptimeSeconds: Double?
    var version: String?
    struct Resources: Codable, Sendable {
        var cpuPercent: Double?; var memoryPercent: Double?; var memoryUsedGB: Double?
        var memoryTotalGB: Double?; var diskPercent: Double?
        enum CodingKeys: String, CodingKey {
            case cpuPercent = "cpu_percent", memoryPercent = "memory_percent",
                 memoryUsedGB = "memory_used_gb", memoryTotalGB = "memory_total_gb", diskPercent = "disk_percent"
        }
    }
    var resources: Resources?
    enum CodingKeys: String, CodingKey {
        case status, model, quantization, loaded, version, resources
        case uptimeSeconds = "uptime_seconds"
    }
}

extension ByteCountFormatter {
    static func human(_ bytes: Int64) -> String {
        guard bytes > 0 else { return "—" }
        return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}
extension Double {
    var gbString: String { self >= 10 ? String(format: "%.1f GB", self) : String(format: "%.2f GB", self) }
}
