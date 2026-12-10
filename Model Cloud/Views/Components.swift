import SwiftUI
import UIKit

struct CompatibilityBadge: View {
    let state: CompatibilityState
    var body: some View {
        Label(state.rawValue, systemImage: state.symbol)
            .font(.caption.weight(.semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 8).padding(.vertical, 4)
            .background(color.opacity(0.14), in: Capsule())
    }
    private var color: Color {
        switch state {
        case .compatible: .green
        case .compatibleWithLimitations: .orange
        case .experimental: .purple
        case .notSupported: .red
        }
    }
}

struct ModelCard: View {
    let model: AIModel
    var compact = false
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(model.displayName)
                        .font(.headline).lineLimit(2)
                    Text(model.author)
                        .font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                Image(systemName: model.category.symbol)
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 36, height: 36)
                    .background(Color.accentColor.opacity(0.12), in: Circle())
            }
            HStack(spacing: 6) {
                MetaChip(text: ByteCountFormatter.human(model.fileSizeBytes))
                if let p = model.parameterCountB { MetaChip(text: String(format: "%gB", p)) }
                ForEach(model.formats, id: \.self) { MetaChip(text: $0) }
                if let lic = model.license { MetaChip(text: lic.uppercased()) }
            }
            if !compact {
                HStack(spacing: 12) {
                    Label("\(model.downloads.formatted())", systemImage: "arrow.down.circle")
                    Label("\(model.likes.formatted())", systemImage: "heart")
                    Spacer()
                    Text(model.category.rawValue).font(.caption.weight(.medium)).foregroundStyle(.secondary)
                }
                .font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .frame(maxWidth: compact ? 280 : .infinity, alignment: .leading)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(.separator.opacity(0.5)))
    }
}

struct MetaChip: View {
    let text: String
    var body: some View {
        Text(text).font(.caption2.weight(.semibold))
            .padding(.horizontal, 7).padding(.vertical, 3)
            .background(Color.secondary.opacity(0.14), in: Capsule())
            .lineLimit(1)
    }
}

struct StatusBadge: View {
    let status: InstallStatus
    var body: some View {
        Label(status.rawValue, systemImage: status.symbol)
            .font(.caption.weight(.semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 8).padding(.vertical, 4)
            .background(color.opacity(0.14), in: Capsule())
    }
    private var color: Color {
        switch status {
        case .running: .green
        case .installed: .blue
        case .installing, .starting: .orange
        case .stopped: .secondary
        case .failed: .red
        }
    }
}

/// Lightweight, safe Markdown rendering: headings, bullets, bold, inline code, fenced code blocks.
struct MarkdownText: View {
    let text: String
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(blocks.indices, id: \.self) { i in blockView(blocks[i]) }
        }
        .textSelection(.enabled)
    }
    private var blocks: [Block] {
        var result: [Block] = []
        var current = ""
        var inFence = false
        func flush() { if !current.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { result.append(.text(current)) }; current = "" }
        for rawLine in text.components(separatedBy: "\n") {
            if rawLine.trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                if inFence { result.append(.code(current)); current = "" } else { flush() }
                inFence.toggle(); continue
            }
            if inFence { current += rawLine + "\n" } else { current += rawLine + "\n"; if rawLine.isEmpty { flush() } }
        }
        if inFence { result.append(.code(current)) } else { flush() }
        return result.isEmpty ? [.text(text)] : result
    }
    enum Block { case text(String); case code(String) }

    @ViewBuilder private func blockView(_ b: Block) -> some View {
        switch b {
        case .code(let code):
            ScrollView(.horizontal, showsIndicators: false) {
                Text(code.trimmingCharacters(in: .whitespacesAndNewlines))
                    .font(.system(.footnote, design: .monospaced))
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(10)
            .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
        case .text(let t):
            VStack(alignment: .leading, spacing: 4) {
                ForEach(t.components(separatedBy: "\n").indices, id: \.self) { idx in
                    let line = t.components(separatedBy: "\n")[idx]
                    lineView(line)
                }
            }
        }
    }
    @ViewBuilder private func lineView(_ line: String) -> some View {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty { EmptyView() }
        else if trimmed.hasPrefix("### ") { Text(inline(String(trimmed.dropFirst(4)))).font(.headline) }
        else if trimmed.hasPrefix("## ") { Text(inline(String(trimmed.dropFirst(3)))).font(.title3.weight(.semibold)) }
        else if trimmed.hasPrefix("# ") { Text(inline(String(trimmed.dropFirst(2)))).font(.title2.weight(.bold)) }
        else if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") {
            HStack(alignment: .top, spacing: 6) { Text("•").foregroundStyle(.secondary); Text(inline(String(trimmed.dropFirst(2)))) }
        } else { Text(inline(trimmed)) }
    }
    private func inline(_ s: String) -> AttributedString {
        stripped(s)
    }
    private func stripped(_ s: String) -> AttributedString {
        var out = AttributedString()
        var rest = Substring(s)
        while let r = rest.range(of: "**") {
            out += AttributedString(String(rest[..<r.lowerBound]))
            let after = rest[r.upperBound...]
            if let r2 = after.range(of: "**") {
                var bold = AttributedString(String(after[..<r2.lowerBound])); bold.font = .body.weight(.semibold)
                out += bold; rest = after[r2.upperBound...]
            } else { out += AttributedString(String("**" + after)); rest = "" }
        }
        var final = out
        if rest.count > 0 { final += AttributedString(String(rest)) }
        // Inline code `x`
        var result = AttributedString()
        var str = String(final.characters)
        while let start = str.firstIndex(of: "`") {
            guard let end = str[str.index(after: start)...].firstIndex(of: "`") else {
                result += AttributedString(str)
                str = ""
                break
            }
            result += AttributedString(String(str[..<start]))
            var code = AttributedString(String(str[str.index(after: start)..<end]))
            code.font = .system(.body, design: .monospaced)
            result += code
            str = String(str[str.index(after: end)...])
        }
        result += AttributedString(str)
        return result
    }
}

extension View {
    func cardStyle() -> some View {
        self.padding(14)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(.separator.opacity(0.5)))
    }
}
