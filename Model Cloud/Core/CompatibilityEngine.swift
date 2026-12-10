import Foundation

enum CompatibilityState: String, CaseIterable {
    case compatible = "Compatible"
    case compatibleWithLimitations = "Compatible with limitations"
    case experimental = "Experimental"
    case notSupported = "Not supported"

    var symbol: String {
        switch self {
        case .compatible: "checkmark.seal.fill"
        case .compatibleWithLimitations: "exclamationmark.shield.fill"
        case .experimental: "flask"
        case .notSupported: "xmark.shield.fill"
        }
    }
}

struct CompatibilityReport: Hashable, Sendable {
    var state: CompatibilityState
    var reasons: [String]
    var estimatedRAMGB: Double
    var estimatedDiskGB: Double
    var estimatedDownloadGB: Double
    var recommendedQuantization: String?
    var fileSizeIsEstimate: Bool
    var runtime: String
}

/// Pure, testable compatibility analysis. Never green-lights a model that cannot fit.
enum CompatibilityEngine {

    static func bytesPerParameter(quantization: String, format: String) -> Double {
        let q = quantization.uppercased()
        if format == "GGUF" {
            if q.contains("Q2") || q.contains("IQ2") { return 0.35 }
            if q.contains("Q3") || q.contains("IQ3") { return 0.45 }
            if q.contains("Q4") || q.contains("IQ4") { return 0.60 }
            if q.contains("Q5") { return 0.70 }
            if q.contains("Q6") { return 0.82 }
            if q.contains("Q8") { return 1.05 }
            if q.contains("F16") { return 2.0 }
            if q.contains("F32") { return 4.0 }
            return 0.60
        }
        return quantization.uppercased().contains("FP16") || format == "Safetensors" ? 2.0 : 2.0
    }

    static func assess(model: AIModel, quantization: String, format: String,
                       environment: EnvironmentProfile) -> CompatibilityReport {
        var reasons: [String] = []
        let params = model.parameterCountB
        let bpp = bytesPerParameter(quantization: quantization, format: format)

        // Estimated on-disk size for the chosen quantization.
        var estBytes: Double
        if format == "GGUF", let file = model.ggufFiles.first(where: { $0.name.uppercased().contains(quantization.uppercased()) }),
           let size = file.size {
            estBytes = Double(size)
        } else if let params {
            estBytes = params * 1e9 * bpp
        } else {
            estBytes = Double(model.fileSizeBytes)
        }
        let downloadGB = estBytes / 1e9
        let diskGB = downloadGB * 1.15 + 2.0   // download + cache + runtime + Python deps
        // CPU inference RAM ≈ weights resident + KV cache / activations headroom.
        let ramGB = downloadGB + max(1.5, downloadGB * 0.25) + 1.0

        let runtime: String
        if format == "GGUF" { runtime = "llama.cpp (CPU, Linux)" }
        else if format == "Safetensors" { runtime = environment.hasGPU ? "Transformers + PyTorch (GPU)" : "Transformers + PyTorch (CPU — slow)" }
        else { runtime = "Unknown — verify before installing" }

        var state: CompatibilityState = .compatible
        func downgrade(to s: CompatibilityState) {
            let order: [CompatibilityState] = [.compatible, .compatibleWithLimitations, .experimental, .notSupported]
            if let a = order.firstIndex(of: state), let b = order.firstIndex(of: s), b > a { state = s }
        }

        if model.fileSizeBytes == 0, params == nil {
            reasons.append("Model size could not be determined from the Hub metadata. Verify manually before installing.")
            downgrade(to: .experimental)
        }
        if model.fileSizeIsEstimate {
            reasons.append("Download size is estimated from parameter count — the Hub did not report exact file sizes for this repo.")
        }
        if diskGB > environment.diskFreeGB {
            reasons.append("Needs ~\(diskGB.gbString) free disk (model + runtime + cache) but this environment reports only \(environment.diskFreeGB.gbString) free.")
            downgrade(to: .notSupported)
        }
        if ramGB > environment.ramGB {
            reasons.append("Estimated memory use (~\(ramGB.gbString)) exceeds the available \(String(format: "%.0f", environment.ramGB)) GB RAM for CPU inference.")
            downgrade(to: .notSupported)
        } else if ramGB > environment.ramGB * 0.7 {
            reasons.append("Tight memory headroom: ~\(ramGB.gbString) of \(String(format: "%.0f", environment.ramGB)) GB. Large contexts may swap or fail.")
            downgrade(to: .compatibleWithLimitations)
        }
        if environment.isEphemeral, downloadGB > 9.5 {
            reasons.append("GitHub Actions cache is limited (10 GB per repo) and hosted disks have ~14 GB free — this model will not persist between jobs.")
            downgrade(to: .notSupported)
        }
        if environment.isEphemeral {
            reasons.append("GitHub-hosted runners are ephemeral: the runtime stops when the job ends (max 5h50m) or times out. Chat needs a tunnel URL or a self-hosted runner.")
            if state == .compatible { downgrade(to: .compatibleWithLimitations) }
        }
        if format == "Safetensors", !environment.hasGPU {
            reasons.append("Safetensors execution here is CPU-only PyTorch: expect slow generation. A quantized GGUF build will be much faster.")
            downgrade(to: .experimental)
        }
        if format == "GGUF", model.ggufFiles.isEmpty {
            reasons.append("No GGUF file found in this repository for the selected quantization.")
            downgrade(to: .experimental)
        }
        switch model.category {
        case .embeddings:
            reasons.append("Embedding models expose /embeddings-style workloads in the runtime, not chat completions.")
            downgrade(to: .experimental)
        case .speech:
            reasons.append("Speech models are catalogued here; the current runtime serves chat/vision pilots first — speech serving is experimental.")
            downgrade(to: .experimental)
        case .vision:
            reasons.append("Vision-language models load via Transformers with images; text-only chat works where the checkpoint supports it.")
            downgrade(to: .compatibleWithLimitations)
        default: break
        }
        if model.isGated {
            reasons.append("This repository is gated on Hugging Face. Downloads may require accepting its license and a HF token in the runner.")
            downgrade(to: .compatibleWithLimitations)
        }
        if let allowed = model.isCommercialUseAllowed, !allowed {
            reasons.append("License '\(model.license ?? "unknown")' likely restricts commercial use — check the model card before production use.")
        }
        if reasons.isEmpty {
            reasons.append("Fits the selected environment for CPU inference with \(runtime).")
        }

        // Suggest the largest quantization that would fit, if this one doesn't.
        var recommendation: String? = nil
        if state == .notSupported, let params {
            for q in ["Q4_K_M", "Q3_K_M", "Q2_K"] where q != quantization.uppercased() {
                let need = params * 1e9 * bytesPerParameter(quantization: q, format: "GGUF") / 1e9
                if need + 3 < environment.diskFreeGB, need + 3.5 < environment.ramGB {
                    recommendation = q
                    reasons.append("Try \(q) instead (~\(need.gbString)): it fits this environment.")
                    break
                }
            }
        }

        return CompatibilityReport(state: state, reasons: reasons, estimatedRAMGB: ramGB,
                                   estimatedDiskGB: diskGB, estimatedDownloadGB: downloadGB,
                                   recommendedQuantization: recommendation,
                                   fileSizeIsEstimate: model.fileSizeIsEstimate, runtime: runtime)
    }
}
