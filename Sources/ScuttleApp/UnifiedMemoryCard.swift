import ScuttleCore
import SwiftUI

struct UnifiedMemoryCard: View {
    let memory: MemorySnapshot
    let llmBytes: UInt64
    let topHogs: [MemoryHog]
    @State private var isExpanded = false

    private var status: (title: String, color: Color) {
        switch memory.pressure {
        case .normal: return ("Memory normal", .green)
        case .warn: return ("Memory warning", .orange)
        case .critical: return ("Memory critical", .red)
        }
    }

    private var usage: String {
        guard memory.totalBytes > 0 else { return "—" }
        let used = ByteFormatting.gigabytes(memory.usedBytes).dropLast(3)
        return "\(used) / \(ByteFormatting.gigabytes(memory.totalBytes, decimals: 0))"
    }

    var body: some View {
        let llm = min(llmBytes, memory.appBytes)
        let segments: [(label: String, bytes: UInt64, color: Color)] = [
            ("App", memory.appBytes - llm, .blue),
            ("LLM", llm, .purple),
            ("Wired", memory.wiredBytes, .orange),
            ("Compressed", memory.compressedBytes, .teal)
        ].filter { $0.bytes > 0 }
        let showSwap = llmBytes == 0 && (memory.pressure != .normal || memory.swapUsedBytes >= 4_294_967_296)

        VStack(alignment: .leading, spacing: 8) {
            Button {
                isExpanded.toggle()
            } label: {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 7) {
                        Circle().fill(status.color).frame(width: 8, height: 8)
                        Text(status.title).font(.system(size: 14, weight: .semibold))
                        Spacer()
                        Text(usage).foregroundStyle(.secondary)
                        Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                            .font(.system(size: 9, weight: .medium))
                            .foregroundStyle(.secondary)
                            .frame(width: 12)
                    }
                    if showSwap {
                        Text("Swap \(ByteFormatting.gigabytes(memory.swapUsedBytes))")
                            .foregroundStyle(.secondary)
                            .padding(.leading, 15)
                    }
                    GeometryReader { geo in
                        let width = geo.size.width - CGFloat(max(0, segments.count - 1))
                        HStack(spacing: 1) {
                            ForEach(segments, id: \.label) { segment in
                                Rectangle().fill(segment.color)
                                    .frame(width: max(0, width) * Double(segment.bytes) / Double(max(1, memory.totalBytes)))
                                    .help("\(segment.label) \(ByteFormatting.memory(segment.bytes))")
                            }
                        }
                    }
                    .frame(height: 6)
                    .background(Color.primary.opacity(0.09))
                    .clipShape(Capsule())
                    .padding(.top, 5)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(isExpanded ? "Expanded" : "Collapsed")
            .help("Memory breakdown and top consumers")

            if isExpanded {
                LazyVGrid(columns: [GridItem(.flexible(), alignment: .leading), GridItem(.flexible(), alignment: .leading)]) {
                    ForEach(segments, id: \.label) { segment in
                        legendDot(color: segment.color, label: segment.label, value: ByteFormatting.memory(segment.bytes))
                    }
                    let free = memory.totalBytes - min(memory.usedBytes, memory.totalBytes)
                    legendDot(color: .gray, label: "Free", value: ByteFormatting.memory(free))
                    if !showSwap {
                        legendDot(color: .secondary, label: "Swap", value: ByteFormatting.memory(memory.swapUsedBytes))
                    }
                }
                if !topHogs.isEmpty {
                    HairlineDivider()
                    Text("Top \(min(5, topHogs.count)) consumers").fontWeight(.semibold)
                    VStack(spacing: 3) {
                        ForEach(topHogs.prefix(5)) { hog in
                            hogRow(hog, maxBytes: max(1, Double(topHogs.first?.memoryBytes ?? 0)))
                        }
                    }
                }
            }
        }
        .font(.system(size: 11.5))
        .monospacedDigit()
        .padding(.horizontal, 4)
        .padding(.vertical, 5)
    }

    private func hogRow(_ hog: MemoryHog, maxBytes: Double) -> some View {
        let ratio = min(1.0, max(0.06, Double(hog.memoryBytes) / maxBytes))
        return HStack(spacing: 7) {
            if let icon = AppIconCache.icon(for: hog.iconPath) {
                Image(nsImage: icon)
                    .resizable()
                    .frame(width: 15, height: 15)
            } else {
                Image(systemName: "terminal")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .frame(width: 15, height: 15)
            }

            Text(hog.displayName)
                .font(.system(size: 11.5, weight: .medium))
                .lineLimit(1)
                .truncationMode(.tail)

            if hog.processCount > 1 {
                Text(verbatim: "×\(hog.processCount)")
                    .font(.system(size: 9.5, design: .monospaced))
                    .foregroundStyle(.tertiary)
            }

            Spacer(minLength: 4)

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule(style: .continuous)
                        .fill(Color.primary.opacity(0.06))
                    Capsule(style: .continuous)
                        .fill(Color.accentColor.opacity(0.55))
                        .frame(width: geo.size.width * ratio)
                }
            }
            .frame(width: 44, height: 4)

            Text(verbatim: ByteFormatting.memory(hog.memoryBytes))
                .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .frame(width: 57, alignment: .trailing)
        }
        .frame(height: 18)
    }

    private func legendDot(color: Color, label: String, value: String) -> some View {
        HStack(spacing: 3.5) {
            Circle()
                .fill(color)
                .frame(width: 5.5, height: 5.5)
            Text(verbatim: "\(label) \(value)")
                .font(.system(size: 11))
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
    }
}
