import SwiftUI

/// Estimate the conversation carried into the next request. The transcript
/// can contain superseded HTML drafts that no longer need to be sent.
struct YouziContextUsageRing: View {
    let estimatedTokens: Int
    let contextWindow: Int?

    init(messages: [ChatMessage], alias: String, serverContextWindow: Int? = nil) {
        let window = serverContextWindow.flatMap { $0 > 0 ? $0 : nil }
            ?? ModelInfoCatalog.contextWindowFallback(forAlias: alias)
        contextWindow = window
        let rows = YouziHTMLTurn.completedHistory(messages, contextWindow: window)
        estimatedTokens = rows.reduce(0) { total, row in
            let args = (row.toolCalls ?? []).reduce(0) { $0 + $1.function.arguments.count }
            return total + max(1, (row.modelContent.count + args) / 4)
        }
    }

    private var details: String {
        let i18n = YouziI18nConfig.shared
        if let contextWindow {
            let percent = Int((usage(contextWindow) * 100).rounded())
            return i18n.text(
                zh: "对话上下文估计占 \(percent)%（约 \(estimatedTokens) / \(contextWindow) 个词元）",
                en: "Estimated conversation usage \(percent)% (about \(estimatedTokens) / \(contextWindow) tokens)"
            )
        }
        return i18n.text(
            zh: "对话上下文约 \(estimatedTokens) 个词元，模型未提供上下文上限。",
            en: "About \(estimatedTokens) conversation tokens. The model did not report a context limit."
        )
    }

    private func usage(_ window: Int) -> Double {
        min(1.0, Double(estimatedTokens) / Double(window))
    }

    var body: some View {
        HStack(spacing: RapidTheme.Space.xxs) {
            if let contextWindow {
                let ratio = usage(contextWindow)
                ZStack {
                    Circle()
                        .stroke(RapidTheme.hairlineStrong, lineWidth: 2)
                        .frame(width: 14, height: 14)
                    Circle()
                        .trim(from: 0, to: CGFloat(max(0.02, ratio)))
                        .stroke(ratio >= 0.90 ? RapidTheme.statusError :
                            (ratio >= 0.70 ? RapidTheme.statusWarning : RapidTheme.brandPrimary),
                            style: StrokeStyle(lineWidth: 2, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .frame(width: 14, height: 14)
                }
                Text("\(Int((ratio * 100).rounded()))%")
            } else {
                Text(verbatim: "≈" + estimatedTokens.formatted(.number.notation(.compactName)))
            }
        }
        .font(RapidFont.caption)
        .foregroundStyle(RapidTheme.textSecondary)
        .help(details)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(details)
        .accessibilityIdentifier("YouziSimple.NewTask.ContextUsage")
    }
}
