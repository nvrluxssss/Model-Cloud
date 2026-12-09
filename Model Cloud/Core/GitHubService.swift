import Foundation
import Security

struct GHUser: Codable, Hashable, Sendable {
    var login: String
    var name: String?
    var avatarURL: String?
    var htmlURL: String?
    enum CodingKeys: String, CodingKey { case login, name, htmlURL = "html_url", avatarURL = "avatar_url" }
}

struct GHRun: Codable, Hashable, Sendable {
    var id: Int
    var name: String?
    var status: String?
    var conclusion: String?
    var htmlURL: String?
    var createdAt: String?
    var workflowID: Int?
    enum CodingKeys: String, CodingKey {
        case id, name, status, conclusion, createdAt = "created_at"
        case htmlURL = "html_url", workflowID = "workflow_id"
    }
    var isFinished: Bool { status == "completed" }
    var succeeded: Bool { conclusion == "success" }
}

struct GHStep: Codable, Hashable, Sendable {
    var name: String
    var status: String?
    var conclusion: String?
    var number: Int?
}

struct GHJobsResponse: Decodable, Sendable {
    var jobs: [Job]?
    struct Job: Decodable, Sendable { var steps: [GHStep]? }
}

struct GHRunsResponse: Decodable, Sendable { var workflow_runs: [GHRun] }

enum GitHubError: Error, LocalizedError {
    case http(Int, String)
    case missingToken
    case missingClientID
    case deviceFlow(String)
    case decode
    var errorDescription: String? {
        switch self {
        case .http(let c, let m): "GitHub API HTTP \(c): \(m)"
        case .missingToken: "No GitHub credential. Connect with GitHub (device flow with your OAuth App Client ID) or add a GitHub token in Settings."
        case .missingClientID: "Enter your GitHub OAuth App Client ID in Settings, or use a personal token instead."
        case .deviceFlow(let m): "GitHub device sign-in: \(m)"
        case .decode: "Could not read GitHub's response."
        }
    }
}

/// Minimal Keychain store for the user's own GitHub credential (device-flow token / runtime token).
enum TokenStore {
    private static func query(service: String, account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service, kSecAttrAccount as String: account]
    }
    static func save(_ value: String, service: String, account: String) {
        SecItemDelete(query(service: service, account: account) as CFDictionary)
        var q = query(service: service, account: account)
        q[kSecValueData as String] = Data(value.utf8)
        q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(q as CFDictionary, nil)
    }
    static func load(service: String, account: String) -> String? {
        var q = query(service: service, account: account)
        q[kSecReturnData as String] = true; q[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }
    static func delete(service: String, account: String) {
        SecItemDelete(query(service: service, account: account) as CFDictionary)
    }
}

final class GitHubService: Sendable {
    static let service = Bundle.main.bundleIdentifier ?? "com.modelcloud.app"
    static let shared = GitHubService()
    private let session: URLSession
    init(session: URLSession = .shared) { self.session = session }

    var deviceToken: String? { TokenStore.load(service: Self.service, account: "github-token") }
    func saveDeviceToken(_ t: String) { TokenStore.save(t, service: Self.service, account: "github-token") }
    func clearDeviceToken() { TokenStore.delete(service: Self.service, account: "github-token") }

    func token(patToken: String?) -> String? {
        if let d = deviceToken, !d.isEmpty { return d }
        if let p = patToken, !p.isEmpty { return p }
        return nil
    }

    private func request(_ path: String, method: String = "GET", body: Data? = nil, token: String) throws -> URLRequest {
        var r = URLRequest(url: URL(string: "https://api.github.com\(path)")!)
        r.httpMethod = method
        r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        r.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        r.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        r.setValue("ModelCloud-iOS", forHTTPHeaderField: "User-Agent")
        r.timeoutInterval = 40
        if let body { r.httpBody = body; r.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        return r
    }
    private func perform<T: Decodable>(_ req: URLRequest, as type: T.Type) async throws -> T {
        let (data, resp) = try await session.data(for: req)
        let http = resp as? HTTPURLResponse
        let code = http?.statusCode ?? -1
        guard (200..<300).contains(code) else {
            let msg = String(data: data, encoding: .utf8) ?? ""
            throw GitHubError.http(code, String(msg.prefix(300)))
        }
        return try JSONDecoder().decode(T.self, from: data)
    }
    private func performVoid(_ req: URLRequest) async throws {
        let (data, resp) = try await session.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? -1
        guard (200..<300).contains(code) else {
            throw GitHubError.http(code, String((String(data: data, encoding: .utf8) ?? "").prefix(300)))
        }
    }

    func verify(token: String) async throws -> GHUser {
        try await perform(try request("/user", token: token), as: GHUser.self)
    }

    // MARK: Device flow (OAuth App, no client secret needed — safe on device)

    struct DeviceCode: Decodable, Sendable {
        var deviceCode: String; var userCode: String; var verificationURI: String
        var expiresIn: Int; var interval: Int
        enum CodingKeys: String, CodingKey {
            case deviceCode = "device_code", userCode = "user_code", verificationURI = "verification_uri"
            case expiresIn = "expires_in", interval = "interval"
        }
    }
    private func formPost(url: String, fields: [String: String]) async throws -> [String: Any] {
        var r = URLRequest(url: URL(string: url)!); r.httpMethod = "POST"; r.timeoutInterval = 30
        r.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        r.setValue("application/json", forHTTPHeaderField: "Accept")
        let body = fields.map { "\($0.key)=\($0.value.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? $0.value)" }
            .joined(separator: "&")
        r.httpBody = Data(body.utf8)
        let (data, _) = try await session.data(for: r)
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
    }

    func startDeviceFlow(clientID: String) async throws -> DeviceCode {
        guard !clientID.isEmpty else { throw GitHubError.missingClientID }
        let json = try await formPost(url: "https://github.com/login/device/code",
                                       fields: ["client_id": clientID, "scope": "repo workflow"])
        guard let dc = json["device_code"] as? String, let uc = json["user_code"] as? String,
              let uri = json["verification_uri"] as? String else {
            throw GitHubError.deviceFlow(json["error_description"] as? String ?? "unexpected response")
        }
        return DeviceCode(deviceCode: dc, userCode: uc, verificationURI: uri,
                          expiresIn: (json["expires_in"] as? Int) ?? 900, interval: (json["interval"] as? Int) ?? 5)
    }

    func pollDeviceToken(clientID: String, deviceCode: String, interval: Int) async throws -> String {
        var wait = max(interval, 5)
        let deadline = Date().addingTimeInterval(900)
        while Date() < deadline {
            try await Task.sleep(nanoseconds: UInt64(wait) * 1_000_000_000)
            let json = try await formPost(url: "https://github.com/login/oauth/access_token", fields: [
                "client_id": clientID, "device_code": deviceCode,
                "grant_type": "urn:ietf:params:oauth:grant-type:device_code"])
            if let token = json["access_token"] as? String { return token }
            switch json["error"] as? String {
            case "authorization_pending": continue
            case "slow_down": wait += 5; continue
            case "expired_token": throw GitHubError.deviceFlow("code expired — start again")
            case "access_denied": throw GitHubError.deviceFlow("authorization denied")
            default: throw GitHubError.deviceFlow(json["error_description"] as? String ?? "unknown error")
            }
        }
        throw GitHubError.deviceFlow("timed out waiting for authorization")
    }

    // MARK: Repository provisioning

    @discardableResult
    func ensureRepo(token: String, name: String) async throws -> String {
        let user: GHUser = try await perform(try request("/user", token: token), as: GHUser.self)
        let full = "\(user.login)/\(name)"
        if (try? await perform(try request("/repos/\(full)", token: token), as: RepoInfo.self)) != nil {
            return full
        }
        let body = try JSONSerialization.data(withJSONObject: [
            "name": name, "private": true, "auto_init": true,
            "description": "Model Cloud runtime environment — provisioned by the Model Cloud iOS app."])
        let repo: RepoInfo = try await perform(try request("/user/repos", method: "POST", body: body, token: token), as: RepoInfo.self)
        return repo.fullName
    }
    struct RepoInfo: Decodable, Sendable { var fullName: String; enum CodingKeys: String, CodingKey { case fullName = "full_name" } }

    func putFile(token: String, repo: String, path: String, content: String, message: String) async throws {
        var payload: [String: Any] = ["message": message,
                                      "content": Data(content.utf8).base64EncodedString(),
                                      "branch": "main"]
        if let existing = try? await getFileText(token: token, repo: repo, path: path) {
            payload["sha"] = existing.sha
        }
        let body = try JSONSerialization.data(withJSONObject: payload)
        _ = try await perform(try request("/repos/\(repo)/contents/\(path)", method: "PUT", body: body, token: token),
                              as: PutResponse.self)
    }
    struct PutResponse: Decodable, Sendable { struct C: Decodable, Sendable { var sha: String? }; var content: C? }

    struct FileText: Sendable { var text: String; var sha: String }
    func getFileText(token: String, repo: String, path: String) async throws -> FileText {
        struct Resp: Decodable, Sendable { var content: String?; var sha: String?; var encoding: String? }
        let r: Resp = try await perform(try request("/repos/\(repo)/contents/\(path)", token: token), as: Resp.self)
        guard let b64 = r.content, let data = Data(base64Encoded: b64.replacingOccurrences(of: "\n", with: "")),
              let text = String(data: data, encoding: .utf8) else { throw GitHubError.decode }
        return FileText(text: text, sha: r.sha ?? "")
    }

    func provision(token: String, repo: String) async throws {
        for (path, content) in ProvisionTemplates.files.sorted(by: { $0.key < $1.key }) {
            try await putFile(token: token, repo: repo, path: path, content: content,
                              message: "Model Cloud: provision \(path)")
        }
    }

    // MARK: Actions

    func dispatch(token: String, repo: String, workflow: String, inputs: [String: Any]) async throws {
        let body = try JSONSerialization.data(withJSONObject: ["ref": "main", "inputs": inputs])
        try await performVoid(try request("/repos/\(repo)/actions/workflows/\(workflow)/dispatches",
                                          method: "POST", body: body, token: token))
    }

    func latestRun(token: String, repo: String, workflow: String, after: Date) async throws -> GHRun? {
        let resp: GHRunsResponse = try await perform(
            try request("/repos/\(repo)/actions/workflows/\(workflow)/runs?per_page=5", token: token), as: GHRunsResponse.self)
        let formatter = ISO8601DateFormatter()
        return resp.workflow_runs.first { run in
            guard let created = run.createdAt, let d = formatter.date(from: created) else { return false }
            return d >= after.addingTimeInterval(-120)
        }
    }

    func runSteps(token: String, repo: String, runID: Int) async throws -> [GHStep] {
        let resp: GHJobsResponse = try await perform(
            try request("/repos/\(repo)/actions/runs/\(runID)/jobs?per_page=20", token: token), as: GHJobsResponse.self)
        return resp.jobs?.first?.steps ?? []
    }

    func cancelRun(token: String, repo: String, runID: Int) async throws {
        try await performVoid(try request("/repos/\(repo)/actions/runs/\(runID)/cancel", method: "POST", token: token))
    }

    /// One-time self-hosted runner registration token (expires in 1 hour). Show once, never log.
    func runnerRegistrationToken(token: String, repo: String) async throws -> String {
        struct Resp: Decodable, Sendable { var token: String }
        let r: Resp = try await perform(try request("/repos/\(repo)/actions/runners/registration-token",
                                                    method: "POST", token: token), as: Resp.self)
        return r.token
    }
}

extension EnvironmentProfile {
    mutating func pinned() {}
}
