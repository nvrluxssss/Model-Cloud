import CryptoKit
import Foundation

// MARK: - libsodium sealed box (crypto_box_seal), pure Swift
//
// GitHub stores Actions secrets encrypted with a sealed box for the repo's
// public key. Implemented from the NaCl specifications: X25519 (CryptoKit)
// for the shared secret, BLAKE2b for the nonce derivation, HSalsa20 for the
// beforenm key, and XSalsa20-Poly1305 for the secretbox.
// sealed = ephemeral_pk (32) || MAC (16) || ciphertext

enum SealedBox {

    static func seal(message: [UInt8], recipientPublicKey: [UInt8]) -> Data? {
        guard recipientPublicKey.count == 32,
              let recipient = try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: Data(recipientPublicKey)) else { return nil }
        let ephemeral = Curve25519.KeyAgreement.PrivateKey()
        let ephemeralPK = [UInt8](ephemeral.publicKey.rawRepresentation)
        guard let sharedSecret = try? ephemeral.sharedSecretFromKeyAgreement(with:recipient) else { return nil }
        let shared = [UInt8](sharedSecret.withUnsafeBytes { Array($0) })
        let nonce = Blake2b.hash(outLen: 24, input: ephemeralPK + recipientPublicKey)
        let boxKey = Salsa.hSalsa20(key: shared, nonce16: [UInt8](repeating: 0, count: 16))
        let cipher = XSalsa20Poly1305.encrypt(key: boxKey, nonce24: nonce, message: message)
        return Data(ephemeralPK + cipher)
    }

    /// Decryption counterpart, used by unit tests to validate round-trips.
    static func open(sealed: [UInt8], recipientPrivateKey: [UInt8]) -> [UInt8]? {
        guard sealed.count > 48, recipientPrivateKey.count == 32,
              let sk = try? Curve25519.KeyAgreement.PrivateKey(rawRepresentation: Data(recipientPrivateKey)) else { return nil }
        let ephemeralPK = Array(sealed[0..<32])
        let recipientPK = [UInt8](sk.publicKey.rawRepresentation)
        guard let epkPub = try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: Data(ephemeralPK)),
              let sharedSecret = try? sk.sharedSecretFromKeyAgreement(with:epkPub) else { return nil }
        let shared = [UInt8](sharedSecret.withUnsafeBytes { Array($0) })
        let nonce = Blake2b.hash(outLen: 24, input: ephemeralPK + recipientPK)
        let boxKey = Salsa.hSalsa20(key: shared, nonce16: [UInt8](repeating: 0, count: 16))
        return XSalsa20Poly1305.decrypt(key: boxKey, nonce24: nonce, box: Array(sealed[32...]))
    }
}

// MARK: - BLAKE2b (RFC 7693), unkeyed, variable output length

enum Blake2b {
    private static let iv: [UInt64] = [
        0x6a09e667f3bcc908, 0xbb67ae8584caa73b, 0x3c6ef372fe94f82b, 0xa54ff53a5f1d36f1,
        0x510e527fade682d1, 0x9b05688c2b3e6c1f, 0x1f83d9abfb41bd6b, 0x5be0cd19137e2179]
    private static let sigma: [[Int]] = [
        [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15],
        [14, 10, 4, 8, 9, 15, 13, 6, 1, 12, 0, 2, 11, 7, 5, 3],
        [11, 8, 12, 0, 5, 2, 15, 13, 10, 14, 3, 6, 7, 1, 9, 4],
        [7, 9, 3, 1, 13, 12, 11, 14, 2, 6, 5, 10, 4, 0, 15, 8],
        [9, 0, 5, 7, 2, 4, 10, 15, 14, 1, 11, 12, 6, 8, 3, 13],
        [2, 12, 6, 10, 0, 11, 8, 3, 4, 13, 7, 5, 15, 14, 1, 9],
        [12, 5, 1, 15, 14, 13, 4, 10, 0, 7, 6, 3, 9, 2, 8, 11],
        [13, 11, 7, 14, 12, 1, 3, 9, 5, 0, 15, 4, 8, 6, 2, 10],
        [6, 15, 14, 9, 11, 3, 0, 8, 12, 2, 13, 7, 1, 4, 10, 5],
        [10, 2, 8, 4, 7, 6, 1, 5, 15, 11, 9, 14, 3, 12, 13, 0],
        [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15],
        [14, 10, 4, 8, 9, 15, 13, 6, 1, 12, 0, 2, 11, 7, 5, 3]]

    static func hash(outLen: Int, input: [UInt8]) -> [UInt8] {
        var h = iv
        h[0] ^= 0x0101_0000 ^ UInt64(outLen)
        var t: UInt64 = 0
        var offset = 0
        if input.isEmpty {
            compress(&h, block: [UInt8](repeating: 0, count: 128), counter: 0, last: true)
        } else {
            while offset < input.count {
                let remaining = input.count - offset
                let take = min(128, remaining)
                let isLast = offset + take == input.count
                var block = [UInt8](repeating: 0, count: 128)
                block.replaceSubrange(0..<take, with: input[offset..<(offset + take)])
                t += UInt64(isLast ? remaining : 128)
                compress(&h, block: block, counter: t, last: isLast)
                offset += take
            }
        }
        var out = [UInt8](repeating: 0, count: 64)
        for i in 0..<8 {
            var v = h[i]
            for b in 0..<8 { out[i * 8 + b] = UInt8(truncatingIfNeeded: v >> (8 * b)); _ = b }
            v = h[i]; _ = v
        }
        return Array(out.prefix(outLen))
    }

    private static func compress(_ h: inout [UInt64], block: [UInt8], counter: UInt64, last: Bool) {
        var m = [UInt64](repeating: 0, count: 16)
        for i in 0..<16 {
            var w: UInt64 = 0
            for b in 0..<8 { w |= UInt64(block[i * 8 + b]) << (8 * b) }
            m[i] = w
        }
        var v = h + iv
        v[12] ^= counter
        if last { v[14] = ~v[14] }
        func g(_ a: Int, _ b: Int, _ c: Int, _ d: Int, _ x: UInt64, _ y: UInt64) {
            v[a] = v[a] &+ v[b] &+ x
            v[d] = (v[d] ^ v[a]) >> 32 | (v[d] ^ v[a]) << 32
            v[c] = v[c] &+ v[d]
            v[b] = (v[b] ^ v[c]) >> 24 | (v[b] ^ v[c]) << 40
            v[a] = v[a] &+ v[b] &+ y
            v[d] = (v[d] ^ v[a]) >> 16 | (v[d] ^ v[a]) << 48
            v[c] = v[c] &+ v[d]
            v[b] = (v[b] ^ v[c]) >> 63 | (v[b] ^ v[c]) << 1
        }
        for r in 0..<12 {
            let s = sigma[r]
            g(0, 4, 8, 12, m[s[0]], m[s[1]])
            g(1, 5, 9, 13, m[s[2]], m[s[3]])
            g(2, 6, 10, 14, m[s[4]], m[s[5]])
            g(3, 7, 11, 15, m[s[6]], m[s[7]])
            g(0, 5, 10, 15, m[s[8]], m[s[9]])
            g(1, 6, 11, 12, m[s[10]], m[s[11]])
            g(2, 7, 8, 13, m[s[12]], m[s[13]])
            g(3, 4, 9, 14, m[s[14]], m[s[15]])
        }
        for i in 0..<8 { h[i] ^= v[i] ^ v[i + 8] }
    }
}

// MARK: - Salsa20 / HSalsa20 (Snuffle 2005)

enum Salsa {
    private static let sigma: [UInt32] = [0x61707865, 0x3320646e, 0x79622d32, 0x6b206574]

    private static func load32(_ bytes: [UInt8], _ offset: Int) -> UInt32 {
        UInt32(bytes[offset]) | UInt32(bytes[offset + 1]) << 8 | UInt32(bytes[offset + 2]) << 16 | UInt32(bytes[offset + 3]) << 24
    }
    private static func store32(_ v: UInt32, _ out: inout [UInt8], _ offset: Int) {
        out[offset] = UInt8(truncatingIfNeeded: v)
        out[offset + 1] = UInt8(truncatingIfNeeded: v >> 8)
        out[offset + 2] = UInt8(truncatingIfNeeded: v >> 16)
        out[offset + 3] = UInt8(truncatingIfNeeded: v >> 24)
    }
    private static func quarterRound(_ x: inout [UInt32], _ a: Int, _ b: Int, _ c: Int, _ d: Int) {
        let s1 = x[a] &+ x[d]; x[b] ^= (s1 << 7) | (s1 >> 25)
        let s2 = x[b] &+ x[a]; x[c] ^= (s2 << 9) | (s2 >> 23)
        let s3 = x[c] &+ x[b]; x[d] ^= (s3 << 13) | (s3 >> 19)
        let s4 = x[d] &+ x[c]; x[a] ^= (s4 << 18) | (s4 >> 14)
    }
    private static func doubleRound(_ x: inout [UInt32]) {
        quarterRound(&x, 0, 4, 8, 12)
        quarterRound(&x, 5, 9, 13, 1)
        quarterRound(&x, 10, 14, 2, 6)
        quarterRound(&x, 15, 3, 7, 11)
        quarterRound(&x, 0, 1, 2, 3)
        quarterRound(&x, 5, 6, 7, 4)
        quarterRound(&x, 10, 11, 8, 9)
        quarterRound(&x, 15, 12, 13, 14)
    }
    private static func keyWords(_ key: [UInt8]) -> [UInt32] {
        [load32(key, 0), load32(key, 4), load32(key, 8), load32(key, 12),
         load32(key, 16), load32(key, 20), load32(key, 24), load32(key, 28)]
    }

    static func hSalsa20(key: [UInt8], nonce16: [UInt8]) -> [UInt8] {
        let k = keyWords(key)
        var x: [UInt32] = [sigma[0], k[0], k[1], k[2], k[3], sigma[1],
                           load32(nonce16, 0), load32(nonce16, 4), load32(nonce16, 8), load32(nonce16, 12),
                           sigma[2], k[4], k[5], k[6], k[7], sigma[3]]
        for _ in 0..<10 { doubleRound(&x) }
        var out = [UInt8](repeating: 0, count: 32)
        for (i, idx) in [0, 5, 10, 15, 6, 7, 8, 9].enumerated() { store32(x[idx], &out, i * 4) }
        return out
    }

    static func stream(key: [UInt8], nonce8: [UInt8], length: Int) -> [UInt8] {
        let k = keyWords(key)
        var counter: UInt64 = 0
        var out = [UInt8]()
        out.reserveCapacity(length)
        while out.count < length {
            var x: [UInt32] = [sigma[0], k[0], k[1], k[2], k[3], sigma[1],
                               load32(nonce8, 0), load32(nonce8, 4),
                               UInt32(truncatingIfNeeded: counter), UInt32(truncatingIfNeeded: counter >> 32),
                               sigma[2], k[4], k[5], k[6], k[7], sigma[3]]
            let initial = x
            for _ in 0..<10 { doubleRound(&x) }
            var block = [UInt8](repeating: 0, count: 64)
            for i in 0..<16 { store32(x[i] &+ initial[i], &block, i * 4) }
            out.append(contentsOf: block)
            counter &+= 1
        }
        return Array(out.prefix(length))
    }
}

enum XSalsa20Poly1305 {
    static func encrypt(key: [UInt8], nonce24: [UInt8], message: [UInt8]) -> [UInt8] {
        let subkey = Salsa.hSalsa20(key: key, nonce16: Array(nonce24[0..<16]))
        let stream = Salsa.stream(key: subkey, nonce8: Array(nonce24[16..<24]), length: 32 + message.count)
        var cipher = [UInt8](repeating: 0, count: message.count)
        for i in 0..<message.count { cipher[i] = message[i] ^ stream[32 + i] }
        let tag = Poly1305.tag(key: Array(stream[0..<32]), message: cipher)
        return tag + cipher
    }
    static func decrypt(key: [UInt8], nonce24: [UInt8], box: [UInt8]) -> [UInt8]? {
        guard box.count >= 16 else { return nil }
        let tag = Array(box[0..<16])
        let cipher = Array(box[16...])
        let subkey = Salsa.hSalsa20(key: key, nonce16: Array(nonce24[0..<16]))
        let stream = Salsa.stream(key: subkey, nonce8: Array(nonce24[16..<24]), length: 32 + cipher.count)
        let expected = Poly1305.tag(key: Array(stream[0..<32]), message: cipher)
        var diff: UInt8 = 0
        for i in 0..<16 { diff |= tag[i] ^ expected[i] }
        guard diff == 0 else { return nil }
        var plain = [UInt8](repeating: 0, count: cipher.count)
        for i in 0..<cipher.count { plain[i] = cipher[i] ^ stream[32 + i] }
        return plain
    }
}

// MARK: - Poly1305 (RFC 8439), 26-bit limb arithmetic

enum Poly1305 {
    static func tag(key: [UInt8], message: [UInt8]) -> [UInt8] {
        func load32raw(_ b: [UInt8], _ o: Int) -> UInt64 {
            o + 4 <= b.count ? UInt64(b[o]) | UInt64(b[o + 1]) << 8 | UInt64(b[o + 2]) << 16 | UInt64(b[o + 3]) << 24 : 0
        }
        let mask26: UInt64 = 0x3ffffff
        let t0 = load32raw(key, 0), t1 = load32raw(key, 4), t2 = load32raw(key, 8), t3 = load32raw(key, 12)
        let r0 = t0 & 0x3ffffff
        let r1 = ((t0 >> 26) | (t1 << 6)) & 0x3ffff03
        let r2 = ((t1 >> 20) | (t2 << 12)) & 0x3ffc0ff
        let r3 = ((t2 >> 14) | (t3 << 18)) & 0x3f03fff
        let rr4 = (t3 >> 8) & 0x00fffff
        let s1 = r1 &* 5, s2 = r2 &* 5, s3 = r3 &* 5, s4 = rr4 &* 5

        var h0: UInt64 = 0, h1: UInt64 = 0, h2: UInt64 = 0, h3: UInt64 = 0, h4: UInt64 = 0
        var offset = 0
        while offset < message.count {
            let take = min(16, message.count - offset)
            var block = [UInt8](repeating: 0, count: 16)
            block.replaceSubrange(0..<take, with: message[offset..<(offset + take)])
            var m0 = load32raw(block, 0), m1 = load32raw(block, 4), m2 = load32raw(block, 8), m3 = load32raw(block, 12)
            let hibit: UInt64
            if take == 16 { hibit = 1 << 24 } else {
                block[take] = 1
                m0 = load32raw(block, 0); m1 = load32raw(block, 4); m2 = load32raw(block, 8); m3 = load32raw(block, 12)
                hibit = 0
            }
            h0 = (h0 + m0) & mask26
            h1 = (h1 + ((m0 >> 26) | (m1 << 6))) & mask26
            h2 = (h2 + ((m1 >> 20) | (m2 << 12))) & mask26
            h3 = (h3 + ((m2 >> 14) | (m3 << 18))) & mask26
            h4 = (h4 + ((m3 >> 8) | (hibit))) & mask26

            var d0 = h0 &* r0 &+ h1 &* s4 &+ h2 &* s3 &+ h3 &* s2 &+ h4 &* s1
            var d1 = h0 &* r1 &+ h1 &* r0 &+ h2 &* s4 &+ h3 &* s3 &+ h4 &* s2
            var d2 = h0 &* r2 &+ h1 &* r1 &+ h2 &* r0 &+ h3 &* s4 &+ h4 &* s3
            var d3 = h0 &* r3 &+ h1 &* r2 &+ h2 &* r1 &+ h3 &* r0 &+ h4 &* s4
            var d4 = h0 &* rr4 &+ h1 &* r3 &+ h2 &* r2 &+ h3 &* r1 &+ h4 &* r0

            var c = d0 >> 26; h0 = d0 & mask26
            d1 += c; c = d1 >> 26; h1 = d1 & mask26
            d2 += c; c = d2 >> 26; h2 = d2 & mask26
            d3 += c; c = d3 >> 26; h3 = d3 & mask26
            d4 += c; c = d4 >> 26; h4 = d4 & mask26
            h0 += c &* 5; c = h0 >> 26; h0 &= mask26
            h1 += c
            _ = (d0, d1, d2, d3, d4)
            offset += take
        }

        // Fully carry h.
        var c = h1 >> 26; h1 &= mask26; h2 += c
        c = h2 >> 26; h2 &= mask26; h3 += c
        c = h3 >> 26; h3 &= mask26; h4 += c
        c = h4 >> 26; h4 &= mask26; h0 += c &* 5
        c = h0 >> 26; h0 &= mask26; h1 += c

        // g = h + 5 - 2^130 ; select g if h >= p.
        var g0 = h0 &+ 5; c = g0 >> 26; g0 &= mask26
        var g1 = h1 &+ c; c = g1 >> 26; g1 &= mask26
        var g2 = h2 &+ c; c = g2 >> 26; g2 &= mask26
        var g3 = h3 &+ c; c = g3 >> 26; g3 &= mask26
        let g4 = h4 &+ c &- (1 << 26)
        let mask: UInt64 = (g4 >> 63) &- 1 // all-ones (select g) when h >= p, else 0
        g0 &= mask; g1 &= mask; g2 &= mask; g3 &= mask
        h0 = (h0 & ~mask) | g0
        h1 = (h1 & ~mask) | g1
        h2 = (h2 & ~mask) | g2
        h3 = (h3 & ~mask) | g3
        h4 = (h4 & ~mask) | (g4 & mask)

        // Serialize h mod 2^128 and add pad.
        let f0 = h0 | (h1 << 26)
        let f1 = (h1 >> 6) | (h2 << 20)
        let f2 = (h2 >> 12) | (h3 << 14)
        let f3 = (h3 >> 18) | (h4 << 8)
        var out = [UInt8](repeating: 0, count: 16)
        var carry: UInt64 = 0
        let words = [f0 & 0xffffffff, f1 & 0xffffffff, f2 & 0xffffffff, f3 & 0xffffffff]
        for i in 0..<4 {
            let sum = words[i] &+ load32raw(key, 16 + i * 4) &+ carry
            carry = sum >> 32
            let v = UInt32(truncatingIfNeeded: sum)
            out[i * 4] = UInt8(truncatingIfNeeded: v)
            out[i * 4 + 1] = UInt8(truncatingIfNeeded: v >> 8)
            out[i * 4 + 2] = UInt8(truncatingIfNeeded: v >> 16)
            out[i * 4 + 3] = UInt8(truncatingIfNeeded: v >> 24)
        }
        return out
    }
}

// MARK: - GitHub Actions secrets API

enum GitHubSecretsError: Error, LocalizedError {
    case http(Int, String)
    case malformed
    var errorDescription: String? {
        switch self {
        case .http(let c, let m): "GitHub secrets API HTTP \(c): \(m)"
        case .malformed: "Unexpected response from the GitHub secrets API."
        }
    }
}

final class GitHubSecretsService: Sendable {
    static let shared = GitHubSecretsService()
    private let session: URLSession
    init(session: URLSession = .shared) { self.session = session }

    private func request(_ path: String, method: String = "GET", body: Data? = nil, token: String) -> URLRequest {
        var r = URLRequest(url: URL(string: "https://api.github.com\(path)")!)
        r.httpMethod = method
        r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        r.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        r.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        r.timeoutInterval = 40
        if let body { r.httpBody = body; r.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        return r
    }
    private func perform<T: Decodable>(_ req: URLRequest, as type: T.Type) async throws -> T {
        let (data, resp) = try await session.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? -1
        guard (200..<300).contains(code) else {
            throw GitHubSecretsError.http(code, String((String(data: data, encoding: .utf8) ?? "").prefix(240)))
        }
        return try JSONDecoder().decode(T.self, from: data)
    }

    /// Sets (creates or updates) a repo Actions secret. The plaintext never
    /// leaves the device except as sealed-box ciphertext for GitHub's key.
    func setSecret(token: String, repo: String, name: String, value: String) async throws {
        struct PubKey: Decodable { var key: String; var key_id: String }
        let pub: PubKey = try await perform(
            request("/repos/\(repo)/actions/secrets/public-key", token: token), as: PubKey.self)
        guard let pubData = Data(base64Encoded: pub.key),
              let sealed = SealedBox.seal(message: [UInt8](value.utf8), recipientPublicKey: [UInt8](pubData)) else {
            throw GitHubSecretsError.malformed
        }
        let body = try JSONSerialization.data(withJSONObject: [
            "encrypted_value": sealed.base64EncodedString(), "key_id": pub.key_id])
        _ = try await perform(request("/repos/\(repo)/actions/secrets/\(name)", method: "PUT", body: body, token: token),
                              as: EmptyResponse.self)
    }
    private struct EmptyResponse: Decodable {}

    func secretNames(token: String, repo: String) async throws -> [String] {
        struct Resp: Decodable { struct S: Decodable { var name: String }; var secrets: [S]? }
        let r: Resp = try await perform(request("/repos/\(repo)/actions/secrets?per_page=100", token: token), as: Resp.self)
        return r.secrets?.map(\.name) ?? []
    }
}
