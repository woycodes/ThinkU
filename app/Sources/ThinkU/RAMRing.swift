import SwiftUI
import ThinkUKit

/// Mac memory use as a ring; the popover has the model, context and token details.
struct RAMRing: View {
    @Environment(AppState.self) private var state
    @State private var memory = SystemMemory.read()
    @State private var showing = false

    private var fraction: Double { memory.total > 0 ? Double(memory.used) / Double(memory.total) : 0 }

    var body: some View {
        Button { showing.toggle() } label: {
            ring(size: 18, width: 3).padding(3).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("RAM terpakai \(Int(fraction * 100))%")
        .accessibilityLabel("RAM dan token")
        .popover(isPresented: $showing, arrowEdge: .top) { details }
        .task {
            while !Task.isCancelled {
                memory = SystemMemory.read()
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    private func ring(size: CGFloat, width: CGFloat) -> some View {
        ZStack {
            Circle().stroke(Theme.yellow.opacity(0.2), lineWidth: width)
            Circle().trim(from: 0, to: fraction)
                .stroke(Theme.yellow, style: StrokeStyle(lineWidth: width, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
        .frame(width: size, height: size)
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 10) {
            row("RAM Mac", "\(Format.bytes(memory.used)) dari \(Format.bytes(memory.total))")
            ProgressView(value: fraction).tint(Theme.yellow)
            if state.loaded.isEmpty {
                row("Model di RAM", "tidak ada")
            } else {
                ForEach(state.loaded) { model in
                    row(ModelName.short(model.name), "\(Format.bytes(model.size)) · GPU \(model.size > 0 ? model.sizeVram * 100 / model.size : 0)%")
                }
            }
            Divider()
            if let stats = state.lastStats {
                row("Konteks terpakai", "\(Format.tokens(stats.promptTokens + stats.outputTokens)) dari \(Format.tokens(stats.numCtx))")
                ProgressView(value: stats.contextUsed)
                if let speed = stats.tokensPerSecond { row("Kecepatan", String(format: "%.1f token/detik", speed)) }
            }
            row("Token chat ini", "\(Format.tokens(state.totalTokens.input)) masuk · \(Format.tokens(state.totalTokens.output)) keluar")
        }
        .font(.callout)
        .padding(14)
        .frame(width: 320)
        .onAppear { state.command(.memory) }
    }

    private func row(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label)
            Spacer()
            Text(value).monospacedDigit().foregroundStyle(.secondary)
        }
    }
}
