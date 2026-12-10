import Foundation

enum RuntimeError: Error, LocalizedError {
    case badURL(String)
    case http(Int, String)
    case notLoaded(String)
    var errorDescription: String? {
        switch self {
        case .badURL(let s): "Invalid runtime URL: \(s). Set the tunnel or LAN address in Settings."
        case .http(let c, let m): "Runtime HTTP \(c): \(m)"
        case .notLoaded(let m): m
        }
    }
}

/// Client for the authenticated, OpenAI-compatible runtime (see runtime/server.py).
final class RuntimeService: Sendable {
    static let shared = RuntimeService()
    private let session: URLSession
    init() {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 60
        cfg.timeoutIntervalForResource = 900
        session = URLSession(configuration: cfg)
    }

    private func base(_ s: String) throws -> URL {
        var t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.hasSuffix("/") { t.removeLast() }
        if !t.hasPrefix("http") { t = "https://" + t }
        guard let u = URL(string: t), u.host != nil else { throw RuntimeError.badURL(s) }
        return u
    }
    private func authed(_ url: URL, token: String) -> URLRequest {
        var r = URLRequest(url: url); r.timeoutInterval = 60
        r.setValue("application/json", forHTTPHeaderField: "Accept")
        if !token.isEmpty { r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        return r
    }

    func health(baseURL: String, token: String) async throws -> RuntimeHealth {
        let url = try base(baseURL).appendingPathComponent("health")
        let (data, resp) = try await session.data(for: authed(url, token: token))
        let code = (resp as? HTTPURLResponse)?.statusCode ?? -1
        guard (200..<300).contains(code) else {
            throw RuntimeError.http(code, String((String(data: data, encoding: .utf8) ?? "").prefix(240)))
        }
        return try JSONDecoder().decode(RuntimeHealth.self, from: data)
    }

    func loadModel(baseURL: String, token: String, modelID: String, quantization: String, format: String) async throws {
        var r = authed(try base(baseURL).appendingPathComponent("models/start"), token: token)
        r.httpMethod = "POST"
        r.httpBody = try JSONSerialization.data(withJSONObject: ["model_id": modelID, "quantization": quantization, "format": format])
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let (data, resp) = try await session.data(for: r)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? -1
        guard (200..<300).contains(code) else {
            throw RuntimeError.http(code, String((String(data: data, encoding: .utf8) ?? "").prefix(300)))
        }
    }

    func stopModel(baseURL: String, token: String) async {
        guard let u = try? base(baseURL).appendingPathComponent("models/stop") else { return }
        var r = authed(u, token: token); r.httpMethod = "POST"
        _ = try? await session.data(for: r)
    }

    /// Streaming chat completions (SSE). Yields content deltas as they arrive.
    func streamChat(baseURL: String, token: String, model: String,
                    messages: [ChatMessage], temperature: Double = 0.7, maxTokens: Int = 512) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    var r = try authed(base(baseURL).appendingPathComponent("v1/chat/completions"), token: token)
                    r.httpMethod = "POST"
                    r.setValue("application/json", forHTTPHeaderField: "Content-Type")
                    r.setValue("text/event-stream", forHTTPHeaderField: "Accept")
                    r.timeoutInterval = 900
                    let payload: [String: Any] = [
                        "model": model, "stream": true, "temperature": temperature, "max_tokens": maxTokens,
                        "messages": messages.map { ["role": $0.role, "content": $0.content] }
                    ]
                    r.httpBody = try JSONSerialization.data(withJSONObject: payload)
                    let (bytes, resp) = try await session.bytes(for: r)
                    let code = (resp as? HTTPURLResponse)?.statusCode ?? -1
                    guard (200..<300).contains(code) else {
                        var body = ""
                        for try await line in bytes.lines { body += line + "\n"; if body.count > 600 { break } }
                        throw RuntimeError.http(code, body.isEmpty ? "runtime unreachable" : body)
                    }
                    var buffer = ""
                    for try await line in bytes.lines {
                        if Task.isCancelled { break }
                        guard line.hasPrefix("data:") else { continue }
                        let payloadStr = String(line.dropFirst(5)).trimmingCharacters(in: .whitespaces)
                        if payloadStr == "[DONE]" { break }
                        if let delta = Self.delta(fromSSE: payloadStr), !delta.isEmpty {
                            continuation.yield(delta)
                        }
                        _ = buffer
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private static func delta(fromSSE payload: String) -> String? {
        guard let data = payload.data(using: .utf8),
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let choices = obj["choices"] as? [[String: Any]],
              let first = choices.first,
              let d = first["delta"] as? [String: Any],
              let content = d["content"] as? String else { return nil }
        return content
    }
}
