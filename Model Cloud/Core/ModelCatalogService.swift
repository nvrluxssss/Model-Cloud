import Foundation

/// Live Hugging Face Hub catalog client. No hardcoded model list.
final class ModelCatalogService: Sendable {
    static let shared = ModelCatalogService()
    private let session: URLSession
    init(session: URLSession = .shared) { self.session = session }

    private struct HFListItem: Decodable {
        var id: String
        var author: String?
        var pipeline_tag: String?
        var tags: [String]?
        var downloads: Int?
        var likes: Int?
        var createdAt: String?
        var gated: String?
        var license: String?
    }
    private struct HFDetail: Decodable {
        var id: String
        var author: String?
        var pipeline_tag: String?
        var tags: [String]?
        var downloads: Int?
        var likes: Int?
        var createdAt: String?
        var gated: String?
        var usedStorage: Int64?
        var siblings: [HFFile]?
        var cardData: CardData?
        var safetensors: Safetensors?
        struct CardData: Decodable { var license: String? }
        struct Safetensors: Decodable {
            var total: Double?
            var parameters: [String: Double]?
            var parameterCount: Double? { parameters?.values.reduce(0, +) ?? total }
        }
    }

    private var decoder: JSONDecoder {
        let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601; return d
    }
    private func parseDate(_ s: String?) -> Date? {
        guard let s else { return nil }
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.date(from: s) ?? ISO8601DateFormatter().date(from: s)
    }

    private func makeRequest(url: URL, token: String?) -> URLRequest {
        var r = URLRequest(url: url); r.timeoutInterval = 30
        r.setValue("application/json", forHTTPHeaderField: "Accept")
        if let token, !token.isEmpty { r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        return r
    }

    func list(search: String? = nil, pipeline: String? = "text-generation",
              sort: String = "downloads", limit: Int = 30, token: String? = nil) async throws -> [AIModel] {
        var comps = URLComponents(string: "https://huggingface.co/api/models")!
        var items = [URLQueryItem(name: "sort", value: sort),
                     URLQueryItem(name: "direction", value: "-1"),
                     URLQueryItem(name: "limit", value: "\(limit)"),
                     URLQueryItem(name: "full", value: "false")]
        if let search, !search.isEmpty { items.append(URLQueryItem(name: "search", value: search)) }
        if let pipeline { items.append(URLQueryItem(name: "pipeline_tag", value: pipeline)) }
        comps.queryItems = items
        let (data, resp) = try await session.data(for: makeRequest(url: comps.url!, token: token))
        guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw CatalogError.http((resp as? HTTPURLResponse)?.statusCode ?? -1)
        }
        let decoded = try JSONDecoder().decode([HFListItem].self, from: data)
        return decoded.map { item in
            AIModel(id: item.id, author: item.author ?? item.id.split(separator: "/").first.map(String.init) ?? "",
                    pipelineTag: item.pipeline_tag, tags: item.tags ?? [], downloads: item.downloads ?? 0,
                    likes: item.likes ?? 0, createdAt: parseDate(item.createdAt), license: item.license,
                    files: [], usedStorage: nil, safetensorsParameters: nil, gated: item.gated)
        }
    }

    func detail(id: String, token: String? = nil) async throws -> AIModel {
        let encoded = id.split(separator: "/").map { $0.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? String($0) }.joined(separator: "/")
        let url = URL(string: "https://huggingface.co/api/models/\(encoded)?expand[]=siblings&expand[]=cardData&expand[]=safetensors&expand[]=usedStorage")!
        let (data, resp) = try await session.data(for: makeRequest(url: url, token: token))
        guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw CatalogError.http((resp as? HTTPURLResponse)?.statusCode ?? -1)
        }
        let d = try decoder.decode(HFDetail.self, from: data)
        return AIModel(id: d.id, author: d.author ?? d.id.split(separator: "/").first.map(String.init) ?? "",
                       pipelineTag: d.pipeline_tag, tags: d.tags ?? [], downloads: d.downloads ?? 0,
                       likes: d.likes ?? 0, createdAt: parseDate(d.createdAt),
                       license: d.cardData?.license, files: d.siblings ?? [],
                       usedStorage: d.usedStorage, safetensorsParameters: d.safetensors?.parameterCount,
                       gated: d.gated)
    }

    /// Trending (downloads), recently created, and a curated-by-signal featured set — all live.
    func homeCatalog(token: String? = nil) async throws -> (featured: [AIModel], trending: [AIModel], recent: [AIModel]) {
        async let trending = list(pipeline: "text-generation", sort: "downloads", limit: 24, token: token)
        async let recent = list(pipeline: "text-generation", sort: "createdAt", limit: 24, token: token)
        async let vision = list(pipeline: "image-text-to-text", sort: "downloads", limit: 8, token: token)
        let (t, r, v) = try await (trending, recent, vision)
        var featured = Array(t.prefix(8))
        for m in v.prefix(4) where !featured.contains(where: { $0.id == m.id }) { featured.append(m) }
        return (featured, t, r)
    }
}

enum CatalogError: Error, LocalizedError {
    case http(Int)
    var errorDescription: String? {
        switch self { case .http(let c): "Hugging Face returned HTTP \(c)" }
    }
}
