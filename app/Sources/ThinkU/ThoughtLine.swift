import SwiftUI
import ThinkUKit

/// One line showing what the agent is doing, with a running clock; the steps fold away when done.
struct ThoughtLine: View {
    let trace: Trace
    let live: Bool
    @Environment(AppState.self) private var state
    /// Set once the user opened or closed it themself.
    @State private var chosen: Bool?

    private var expanded: Bool { chosen ?? (live && state.showsProcess) }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button { chosen = !expanded } label: {
                HStack(spacing: 9) {
                    Image(systemName: "sparkles").symbolEffect(.pulse, isActive: live)
                    if live {
                        Text(current)
                        clock
                    } else {
                        Text(summary)
                    }
                    Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold))
                        .rotationEffect(.degrees(expanded ? 90 : 0))
                }
                .font(.system(size: 14, weight: .medium))
                .padding(.vertical, 4).padding(.horizontal, 6)
            }
            .buttonStyle(Ghost(radius: 8))
            .padding(.leading, -6)
            .help(expanded ? "Sembunyikan proses" : "Tampilkan proses")

            if expanded {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(trace.steps) { StepRow(step: $0, live: live, last: $0.id == trace.steps.last?.id) }
                }
            }
        }
        .font(.system(size: 13))
        .foregroundStyle(Theme.muted)
    }

    private var open: Step? { trace.steps.last { $0.seconds == nil } }

    private var current: String {
        (open?.label ?? "Bekerja") + "…"
    }

    private var summary: String {
        let verb = trace.steps.contains { $0.kind == .thinking } ? "Berpikir selama" : "Bekerja selama"
        let count = trace.toolCount > 0 ? " · \(trace.toolCount) langkah" : ""
        let failed = trace.steps.contains { !$0.ok } ? " · ada yang gagal" : ""
        // Reloaded chats have no timings.
        return trace.seconds > 0 ? "\(verb) \(Format.seconds(trace.seconds))\(count)\(failed)" : "Proses\(count)\(failed)"
    }

    private var clock: some View {
        TimelineView(.periodic(from: .now, by: 0.1)) { context in
            let running = trace.steps.first { $0.seconds == nil && $0.kind != .permission }
            let extra = running.map { context.date.timeIntervalSince($0.started) } ?? 0
            Text(Format.seconds(trace.seconds + max(0, extra))).monospacedDigit()
                .padding(.horizontal, 8).padding(.vertical, 2)
                .font(.system(size: 12, weight: .medium))
                .background(Theme.surface, in: RoundedRectangle(cornerRadius: 7))
        }
    }
}

private struct StepRow: View {
    let step: Step
    let live: Bool
    let last: Bool
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button { expanded.toggle() } label: {
                HStack(spacing: 6) {
                    mark.frame(width: 14)
                    Text(step.label).lineLimit(1).truncationMode(.middle)
                    if let seconds = step.seconds, seconds > 0 {
                        Text(Format.seconds(seconds)).monospacedDigit().foregroundStyle(.tertiary)
                    }
                    if !step.detail.isEmpty {
                        Image(systemName: "chevron.right").font(.caption2)
                            .rotationEffect(.degrees(showsDetail ? 90 : 0))
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if showsDetail {
                ScrollView {
                    Text(step.detail)
                        .font(step.kind == .tool ? .system(.caption, design: .monospaced) : .callout)
                        .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                }
                // While thinking, keep the newest words in view.
                .defaultScrollAnchor(step.seconds == nil ? .bottom : .top)
                .frame(maxHeight: step.seconds == nil ? 90 : 200)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.leading, 20)
            }
        }
        .padding(.bottom, last ? 0 : 12)
        // Joins this step's mark to the next one's.
        .background(alignment: .topLeading) {
            if !last { Rectangle().fill(Theme.line).frame(width: 1).padding(.top, 19).padding(.bottom, 1).padding(.leading, 6.5) }
        }
    }

    private var showsDetail: Bool {
        !step.detail.isEmpty && (expanded || (live && step.seconds == nil && (step.kind == .thinking || step.background)))
    }

    @ViewBuilder private var mark: some View {
        if step.seconds == nil && live {
            Circle().fill(Theme.muted).frame(width: 7, height: 7)
                .phaseAnimator([1.0, 0.3]) { dot, opacity in dot.opacity(opacity) }
        } else {
            Image(systemName: step.ok ? "checkmark" : "xmark").font(.system(size: 10, weight: .semibold))
                .foregroundStyle(step.ok ? Theme.muted : Theme.warning)
        }
    }
}
