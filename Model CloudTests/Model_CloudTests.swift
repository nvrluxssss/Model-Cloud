import CryptoKit
import Testing
@testable import Model_Cloud

struct Model_CloudTests {

    private func model(_ id: String, params: Double? = nil, files: [HFFile] = [], storage: Int64? = nil, license: String? = "apache-2.0") -> AIModel {
        AIModel(id: id, author: "test", pipelineTag: "text-generation", tags: [], downloads: 0, likes: 0,
                createdAt: nil, license: license, files: files, usedStorage: storage,
                safetensorsParameters: params.map { $0 * 1e9 }, gated: "false")
    }

    @Test func parsesParameterCounts() {
        #expect(AIModel.parseParameters(from: "Qwen/Qwen2.5-0.5B-Instruct") == 0.5)
        #expect(AIModel.parseParameters(from: "meta-llama/Llama-3.1-8B-Instruct") == 8)
        #expect(AIModel.parseParameters(from: "deepseek-ai/DeepSeek-R1-Distill-Qwen-32B") == 32)
        #expect(AIModel.parseParameters(from: "microsoft/Phi-3-mini-4k-instruct") == nil)
    }

    @Test func hostedRunnerRejectsHugeModel() {
        let m = model("big/Big-70B", params: 70)
        let r = CompatibilityEngine.assess(model: m, quantization: "Q4_K_M", format: "GGUF", environment: .githubHosted)
        #expect(r.state == .notSupported)
        #expect(r.recommendedQuantization != nil)
    }

    @Test func smallGGUFFitsHostedWithEphemeralWarning() {
        let m = model("q/Qwen2.5-0.5B-Instruct", params: 0.5,
                      files: [HFFile(name: "model-Q4_K_M.gguf", size: 350_000_000)])
        let r = CompatibilityEngine.assess(model: m, quantization: "Q4_K_M", format: "GGUF", environment: .githubHosted)
        #expect(r.state == .compatibleWithLimitations) // ephemeral warning caps at limitations
        #expect(r.reasons.contains { $0.contains("ephemeral") })
    }

    @Test func smallModelFitsCustomMachine() {
        let m = model("q/Qwen2.5-0.5B-Instruct", params: 0.5,
                      files: [HFFile(name: "model-Q4_K_M.gguf", size: 350_000_000)])
        var env = EnvironmentProfile(name: "Mine", ramGB: 32, diskFreeGB: 200, cpuCores: 8, hasGPU: false, isEphemeral: false)
        _ = env.pinned()
        let r = CompatibilityEngine.assess(model: m, quantization: "Q4_K_M", format: "GGUF", environment: env)
        #expect(r.state == .compatible)
    }

    @Test func restrictiveLicenseFlagged() {
        let m = model("x/Model-1B", params: 1, license: "llama3.1")
        #expect(m.isCommercialUseAllowed == false)
        let permissive = model("x/Model-1B", params: 1, license: "mit")
        #expect(permissive.isCommercialUseAllowed == true)
    }

    @Test func quantizationInferredFromFilenames() {
        let m = model("q/M-7B", params: 7, files: [
            HFFile(name: "m-Q4_K_M.gguf", size: 4_000_000_000),
            HFFile(name: "m-Q8_0.gguf", size: 7_000_000_000)])
        #expect(m.quantizations.contains("Q4_K_M"))
        #expect(m.quantizations.contains("Q8_0"))
        #expect(m.fileSizeBytes == 11_000_000_000)
    }

    @Test func poly1305RFC8439Vector() {
        let key: [UInt8] = [0x85,0xd6,0xbe,0x78,0x75,0x55,0x6d,0x33,0x7f,0x44,0x52,0xfe,0x42,0xd5,0x06,0xa8,
                            0x01,0x03,0x80,0x8a,0xfb,0x0d,0xb2,0xfd,0x4a,0xbf,0xf6,0xaf,0x41,0x49,0xf5,0x1b]
        let msg = [UInt8]("Cryptographic Forum Research Group".utf8)
        let expected: [UInt8] = [0xa8,0x06,0x1d,0xc1,0x30,0x51,0x36,0xc6,0xc2,0x2b,0x8b,0xaf,0x0c,0x01,0x27,0xa9]
        #expect(Poly1305.tag(key: key, message: msg) == expected)
    }

    @Test func blake2bEmptyPrefix() {
        let h = Blake2b.hash(outLen: 64, input: [])
        let prefix = h.prefix(8).map { String(format: "%02x", $0) }.joined()
        #expect(prefix == "786a02f742015903")
    }

    @Test func sealedBoxRoundTrip() {
        // Recipient keypair derived from a fixed 32-byte private key.
        var recipSK = [UInt8](repeating: 0, count: 32)
        recipSK[0] = 7; recipSK[31] = 9
        let pub = [UInt8](try! Curve25519.KeyAgreement.PrivateKey(rawRepresentation: Data(recipSK)).publicKey.rawRepresentation)
        let sealed = SealedBox.seal(message: [UInt8]("tskey-example-value".utf8), recipientPublicKey: pub)
        #expect(sealed != nil)
        let opened = SealedBox.open(sealed: [UInt8](sealed!), recipientPrivateKey: recipSK)
        #expect(opened == [UInt8]("tskey-example-value".utf8))
    }
}
