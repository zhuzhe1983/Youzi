import SwiftUI

/// Shared tool controls and search-service configuration. The capability hub
/// hosts `.builtinTools`; Settings hosts `.searchService`. Both use the same
/// persisted tool switches and Keychain-backed search configuration.
struct SettingsToolsPanel: View {
    @Environment(ChatViewModel.self) private var chat
    @Environment(WebSearchConfig.self) private var webSearch
    @Environment(BrowseApprovalStore.self) private var browseApproval
    @Environment(ServerManager.self) private var server
    @Environment(YouziI18nConfig.self) private var i18n

    /// Draft of the API key field. Committed on Return or Save so we don't
    /// write to the Keychain on every keystroke.
    @State private var keyDraft: String = ""
    @State private var keyDraftEdited: Bool = false
    @State private var saveFeedback: SettingsView.WebSearchKeySaveFeedback?
    @State private var feedbackGeneration: Int = 0
    /// Which tool rows have their technical detail open. Session state:
    /// a disclosure is a reading aid, not a preference, so it
    /// deliberately does not persist.
    @State private var expandedTools: Set<String>
    @AppStorage(YouziHTMLIntent.enabledKey) private var checkHTML = true

    /// - Parameter initiallyExpanded: seam for the dev snapshot harness,
    ///   which has to capture the disclosure OPEN and cannot drive
    ///   private `@State` from outside. Production always uses the
    ///   default (all rows collapsed).
    /// - Parameter showsPageHeader: omit the page title when embedded in the capability hub.
    enum ContentMode { case all, builtinTools, searchService }

    init(initiallyExpanded: Set<String> = [], showsPageHeader: Bool = true, mode: ContentMode = .all) {
        _expandedTools = State(initialValue: initiallyExpanded)
        self.showsPageHeader = showsPageHeader
        self.mode = mode
    }

    private let showsPageHeader: Bool
    private let mode: ContentMode

    var body: some View {
        VStack(alignment: .leading, spacing: RapidTheme.Space.xl) {
            if showsPageHeader {
                SectionHeader(
                    mode == .searchService ? i18n.text(zh: "联网搜索", en: "Web Search") : i18n.text(zh: "内置工具", en: "Built-in Tools"),
                    subtitle: mode == .searchService ? nil : i18n.text(
                        zh: "模型在对话中可调用的内置工具。关闭后模型将不再提供该能力，即使主动调用也会被拦截。",
                        en: "Tools the model can call during a chat. Turn one off and it is never offered — and never runs, even if the model asks for it by name."
                    ),
                    emphasis: .page
                )
            }
            if mode != .searchService { toolsSection }
            if mode != .builtinTools { webSearchSection }
            if mode == .all { browseSection }
        }
    }

    // MARK: - Available tools

    private var toolsSection: some View {
        SettingsSection(i18n.text(zh: "内置工具", en: "Built-in Tools")) {
            let definitions = chat.builtinDefinitions
            ForEach(Array(definitions.enumerated()), id: \.element.function.name) { index, def in
                if index > 0 { SettingsRowDivider() }
                toolRow(def)
            }
        }
    }

    /// One built-in tool.
    ///
    /// The row leads with a HUMAN name, not the wire identifier. Before
    /// this it was headed `web_search` in a monospaced face — an
    /// implementation detail presented as a title — followed by the
    /// model-facing prompt text, which runs to seven lines for `browse`
    /// and reads as documentation rather than as a setting.
    ///
    /// So: a display name, a one-line summary of what turning it off
    /// costs, and the full engine-facing description behind a
    /// disclosure. Nothing is deleted — the technical text is exactly
    /// the string the model receives, and the wire identifier is shown
    /// alongside it, because a user debugging a prompt needs both.
    @ViewBuilder
    private func toolRow(_ def: ToolDefinition) -> some View {
        let name = def.function.name
        let isExpanded = expandedTools.contains(name)
        VStack(alignment: .leading, spacing: RapidTheme.Space.sm) {
            Toggle(isOn: toolBinding(name)) {
                HStack(alignment: .top, spacing: RapidTheme.Space.sm) {
                    Image(systemName: Self.glyph(for: name))
                        // Utility glyph, not a call to action: neutral,
                        // where it used to be one of the app's most
                        // repeated steel-blue accents.
                        .symbolRenderingMode(.monochrome)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(RapidTheme.utilityActionLabel)
                        .frame(width: RapidTheme.Layout.iconSlot)
                        .accessibilityHidden(true)
                    SettingsRowLabel(
                        title: Self.displayName(for: name, isChinese: i18n.isChinese),
                        description: Self.summary(for: name, fallback: def.function.description, isChinese: i18n.isChinese)
                    )
                }
            }
            .toggleStyle(TrailingSettingsToggleStyle())
            // Keyed on the TOOL NAME (the wire identifier the
            // engine and the request body use), not on the row's
            // display text — the label is the tool's own
            // description and would drift with copy edits.
            // Upstream (#1822) gave every tool toggle a spoken name and a
            // hint; both are preserved verbatim through the UI-1
            // migration. ``voiceOverLabel`` stays its own function rather
            // than being folded into ``displayName``: they are separate
            // strings upstream, and quietly re-capitalising a VoiceOver
            // label is not this PR's call to make.
            .accessibilityLabel(Self.voiceOverLabel(for: def.function.name))
            .accessibilityHint(def.function.description)
            // Spelled with `def.function.name` rather than the local
            // `name` binding: identical at runtime, but
            // ``AccessibilityIdentifierInventoryTests`` pins the source
            // SHAPE so a future edit cannot quietly swap the per-item
            // key for display text.
            .accessibilityIdentifier("Settings.Tools.Toggle.\(def.function.name)")

            if name == YouziHTMLTurn.tool, toolBinding(name).wrappedValue {
                Toggle(isOn: $checkHTML) {
                    SettingsRowLabel(
                        title: i18n.text(zh: "保存前检查网页", en: "Check pages before saving"),
                        description: i18n.text(
                            zh: "在断网的隔离窗口中试运行，发现问题后让模型修复。关闭后只保存源码。",
                            en: "Run an isolated offline preview and request fixes. Turn off to save source only."
                        )
                    )
                }
                .toggleStyle(TrailingSettingsToggleStyle())
                .padding(.leading, RapidTheme.Layout.iconSlot + RapidTheme.Space.sm)
                .accessibilityIdentifier("Settings.Tools.CheckHTML")
            }

            disclosure(for: def, isExpanded: isExpanded)
                // Indent to the text column so the disclosure lines up
                // under the summary it expands, not under the glyph.
                .padding(.leading, RapidTheme.Layout.iconSlot + RapidTheme.Space.sm)
        }
    }

    /// The "Details" disclosure: a compact chevron affordance, and the
    /// engine-facing text when open.
    @ViewBuilder
    private func disclosure(for def: ToolDefinition, isExpanded: Bool) -> some View {
        let name = def.function.name
        VStack(alignment: .leading, spacing: RapidTheme.Space.sm) {
            Button {
                if isExpanded {
                    expandedTools.remove(name)
                } else {
                    expandedTools.insert(name)
                }
            } label: {
                HStack(spacing: RapidTheme.Space.xs) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9, weight: .semibold))
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                    Text(i18n.text(zh: "详情", en: "Details"))
                        .font(RapidFont.caption)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(RapidTheme.utilityActionLabel)
            .rapidAnimation(RapidMotion.quick, value: isExpanded)
            .accessibilityLabel("Details for \(Self.displayName(for: name))")
            .accessibilityAddTraits(isExpanded ? [.isButton, .isSelected] : .isButton)
            .accessibilityHint(isExpanded ? "Collapse" : "Expand")
            .accessibilityIdentifier("Settings.Tools.Details.\(name)")

            if isExpanded {
                VStack(alignment: .leading, spacing: RapidTheme.Space.xs) {
                    Text(def.function.description)
                        .font(RapidFont.caption)
                        .foregroundStyle(RapidTheme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                    // The wire identifier, where a user debugging a
                    // prompt can still find it — just not as the title.
                    Text(name)
                        .font(RapidFont.code)
                        .foregroundStyle(RapidTheme.textTertiary)
                        .textSelection(.enabled)
                }
                .padding(RapidTheme.Space.md)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: RapidTheme.Radius.code, style: .continuous)
                        .fill(RapidTheme.surfaceCode)
                )
                .accessibilityIdentifier("Settings.Tools.DetailsBody.\(name)")
            }
        }
    }

    // MARK: - Presentation of tool identity
    //
    // Display names and summaries are PRESENTATION ONLY. The wire
    // identifiers (`web_search`, `browse`, `weather`) are what the
    // registry, the request body, the disabled-tool set, the dispatch
    // guard and every accessibility identifier still use — none of that
    // is touched by anything below.


    /// Human name for a built-in tool. Falls back to the raw identifier
    /// so a tool added to the registry without an entry here still shows
    /// something true rather than nothing.
    static func displayName(for toolName: String, isChinese: Bool = false) -> String {
        if isChinese {
            switch toolName {
            case "web_search": return "联网搜索"
            case "browse":     return "浏览网页"
            case "weather":    return "天气"
            case "youzi_save_html": return "保存 HTML 网页"
            case "youzi_models": return "查询本地模型"
            case "youzi_load_model": return "请求启动模型"
            case "youzi_generate_image": return "本地图片生成"
            case "youzi_synthesize_speech": return "本地语音旁白"
            case "youzi_create_storybook": return "制作网页话本"
            default:           return toolName
            }
        }
        switch toolName {
        case "web_search": return "Web Search"
        case "browse":     return "Browse Web Page"
        case "weather":    return "Weather"
        case "youzi_save_html": return "Save HTML page"
        case "youzi_models": return "Local model discovery"
        case "youzi_load_model": return "Request model startup"
        case "youzi_generate_image": return "Local image generation"
        case "youzi_synthesize_speech": return "Local narration"
        case "youzi_create_storybook": return "Publish HTML storybook"
        default:           return toolName
        }
    }

    /// One line on what the tool does, in the user's terms. The engine's
    /// own description is written FOR THE MODEL — it carries pagination
    /// offsets and calling conventions — so it stays in the disclosure.
    static func summary(for toolName: String, fallback: String, isChinese: Bool = false) -> String {
        if isChinese {
            switch toolName {
            case "web_search":
                return "在回答需要最新信息时在网络上搜索。"
            case "browse":
                return "打开并阅读指定网页内容。每次访问均需确认。"
            case "weather":
                return "查询指定地点的实时天气与预报。"
            case "youzi_save_html": return "将生成的网页、动画或小游戏保存到当前任务的「我的文件」。"
            case "youzi_models": return "查看模型下载、常驻状态与可用创作能力，不会启动或下载模型。"
            case "youzi_load_model": return "每次启动未运行模型都需你确认，不会退出当前聊天服务。"
            case "youzi_generate_image": return "调用已启动的本地图片模型，成果自动关联当前任务。"
            case "youzi_synthesize_speech": return "调用已启动的本地语音模型，默认使用模型设置中的音色。"
            case "youzi_create_storybook": return "将当前任务的插图和旁白合成可离线打开的网页，保存到我的文件。"
            default:
                return fallback
            }
        }
        switch toolName {
        case "web_search":
            return "Looks up current information on the web when a question needs it."
        case "browse":
            return "Opens a web page you or the model names and reads it. You approve each page."
        case "weather":
            return "Gets the current weather for a place you name."
        case "youzi_save_html": return "Save a page, animation or game to My Files for this task."
        case "youzi_models": return "Inspect downloaded models and ready states without loading or downloading."
        case "youzi_load_model": return "Ask for your approval before starting a stopped model alongside chat."
        case "youzi_generate_image": return "Generate illustrations locally and save them to the current task."
        case "youzi_synthesize_speech": return "Generate narration locally using the configured voice by default."
        case "youzi_create_storybook": return "Save an offline HTML book with this task's images and narration to My Files."
        default:
            return fallback
        }
    }

    private func toolBinding(_ name: String) -> Binding<Bool> {
        Binding(
            get: { !chat.disabledTools.contains(name) },
            set: { chat.setToolEnabled(name, $0) }
        )
    }

    private static func voiceOverLabel(for toolName: String) -> String {
        switch toolName {
        case "web_search": "Web search"
        case "browse": "Browse pages"
        case "weather": "Weather"
        default: toolName.replacingOccurrences(of: "_", with: " ")
        }
    }

    // MARK: - Web search

    private var webSearchSection: some View {
        @Bindable var config = webSearch
        return SettingsSection(
            mode == .searchService ? nil : "Web search",
            subtitle: "Which backend `web_search` queries. Keenable works with no account; add a free key (Parallel recommended) for the best results. Keys stay in your Keychain."
        ) {
                VStack(alignment: .leading, spacing: RapidTheme.Space.md) {
                    // Native macOS radio group, kept native: radios are
                    // exactly the control class the platform should own,
                    // and rebuilding one would cost the arrow-key group
                    // navigation SwiftUI gives for free.
                    //
                    // Three things ARE ours: the body type (it defaulted
                    // to the system size, which read a step larger than
                    // every other choice in Settings), `.controlSize`
                    // (the radios rendered at the regular size, notably
                    // bigger than the compact switches beside them), and
                    // `.tint(nil)` so the selected dot uses the system
                    // control accent instead of inheriting brand amber —
                    // amber is the SELECTION colour for rows and
                    // segments, and putting it inside a radio too made
                    // three different amber affordances on one card.
                    Picker("Backend", selection: $config.provider) {
                        ForEach(WebSearchProvider.allCases) { provider in
                            Text(provider.displayName)
                                .font(RapidFont.body)
                                .tag(provider)
                                // Per-radio identifier keyed on the provider's
                                // stable raw value (duckduckgo / brave /
                                // tavily), so a flow selects a backend by what
                                // it IS rather than by its marketing name.
                                .accessibilityIdentifier(
                                    "Settings.Tools.WebSearch.Backend.\(provider.id)"
                                )
                        }
                    }
                    .compactRadioGroup()
                    .labelsHidden()
                    .controlSize(.small)
                    .tint(nil)
                    .accessibilityIdentifier("Settings.Tools.WebSearch.Backend")
                    .onChange(of: config.provider) { _, _ in
                        resetKeyDraft()
                    }

                    Text(config.provider.subtitle)
                        .font(RapidFont.caption)
                        .foregroundStyle(RapidTheme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .settingsExplanation()

                    // ``acceptsKey``, not ``requiresKey``: Keenable's
                    // key is optional (it lifts the shared keyless
                    // rate limit) but still needs the field.
                    if config.provider.acceptsKey {
                        SettingsRowDivider()
                        keyField(for: config.provider)
                    }
                }
        }
    }

    @ViewBuilder
    private func keyField(for provider: WebSearchProvider) -> some View {
        VStack(alignment: .leading, spacing: RapidTheme.Space.sm) {
            HStack(spacing: RapidTheme.Space.sm) {
                SecureField("API key", text: $keyDraft)
                    // Native field, shared metrics: a secure field is one
                    // of the controls macOS should keep owning, so the
                    // only thing standardised here is its height.
                    .textFieldStyle(.roundedBorder)
                    .font(RapidFont.body)
                    .frame(minHeight: RapidTheme.ControlHeight.small)
                    .onChange(of: keyDraft) { _, _ in keyDraftEdited = true }
                    .onSubmit { commitKey(for: provider) }
                    .accessibilityIdentifier(
                        "Settings.Tools.WebSearch.KeyField.\(provider.id)"
                    )
                Button("Save") { commitKey(for: provider) }
                    .buttonStyle(.rapidSecondaryCompact)
                    .disabled(!keyDraftEdited)
                    .accessibilityIdentifier(
                        "Settings.Tools.WebSearch.SaveKey.\(provider.id)"
                    )
            }
            if let url = provider.keyDashboardURL {
                Link("Get a \(provider.displayName) key", destination: url)
                    .font(RapidFont.caption)
                    // See the Privacy links: ``Link`` ignores the tint.
                    .foregroundStyle(RapidTheme.linkLabel)
                    // Keyed on the provider, not the label: "Get a Brave key"
                    // is display copy and will be reworded.
                    .accessibilityIdentifier(
                        "Settings.Tools.WebSearch.KeyDashboardLink.\(provider.id)"
                    )
            }
            if let feedback = saveFeedback {
                Text(Self.feedbackCopy(feedback))
                    .font(RapidFont.caption)
                    .foregroundStyle(
                        Self.isFailure(feedback)
                            ? RapidTheme.statusError
                            : RapidTheme.textSecondary
                    )
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                let state = webSearch.cachedKeyState(for: provider)
                Text(Self.keyStatusCaption(for: provider, state: state))
                    .font(RapidFont.caption)
                    .foregroundStyle(
                        state == .unavailable
                            ? RapidTheme.statusError
                            : RapidTheme.textSecondary
                    )
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier(
                        "Settings.Tools.WebSearch.KeyStatus.\(provider.id)"
                    )
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onAppear { resetKeyDraft() }
        // Resolve the one account whose status is visible. The Keychain read
        // is asynchronous and explicitly forbids authentication UI, so opening
        // Settings stays responsive and never prompts. Keying the task by the
        // selected provider also cancels a stale read when the user switches.
        .task(id: provider) {
            await webSearch.prefetchAPIKey(for: provider)
        }
    }

    /// User-facing state for the selected backend's saved key. Kept pure so
    /// every cache outcome is pinned without inspecting SwiftUI source text.
    static func keyStatusCaption(
        for provider: WebSearchProvider,
        state: CachedKeyState
    ) -> String {
        switch state {
        case .unknown:
            return "Checking saved key…"
        case .unavailable:
            return "The saved key can’t be accessed. Enter it again and save to replace it."
        case .present:
            return "A key is stored for \(provider.displayName)."
        case .absent:
            return noKeyCaption(for: provider)
        }
    }

    /// What an empty key slot means depends on the provider: a
    /// key-REQUIRING backend silently degrades to the keyless chain
    /// at dispatch, while Keenable just keeps using the shared pool.
    /// Static + internal so the copy is pinned by tests.
    static func noKeyCaption(for provider: WebSearchProvider) -> String {
        if provider.requiresKey {
            return "No key stored — searches fall back to Keenable until you save one."
        }
        return "No key stored — \(provider.displayName) works without one; a free key lifts the shared rate limit."
    }

    private func commitKey(for provider: WebSearchProvider) {
        feedbackGeneration += 1
        let generation = feedbackGeneration
        switch SettingsView.webSearchKeyCommitAction(draft: keyDraft, wasEdited: keyDraftEdited) {
        case .unchanged:
            saveFeedback = nil
            return
        case .clear:
            let ok = webSearch.setAPIKey(nil, for: provider)
            saveFeedback = ok ? .cleared(generation: generation) : .writeFailed(generation: generation)
            // A failed Keychain write keeps the draft so the "try again" advice
            // is actually followable — the user would otherwise have to
            // re-paste a secret they no longer have on the clipboard.
            if SettingsView.shouldResetWebSearchKeyDraftAfterCommit(keychainWriteSucceeded: ok) {
                resetKeyDraft()
            }
        case .save(let value):
            let ok = webSearch.setAPIKey(value, for: provider)
            saveFeedback = ok ? .saved(generation: generation) : .writeFailed(generation: generation)
            if SettingsView.shouldResetWebSearchKeyDraftAfterCommit(keychainWriteSucceeded: ok) {
                resetKeyDraft()
            }
        }
    }

    /// Clear the draft back to empty. The stored secret is never echoed back
    /// into the field — a SecureField pre-filled with the real key puts it one
    /// screenshot away, and the row below already says whether one is stored.
    private func resetKeyDraft() {
        keyDraft = ""
        keyDraftEdited = false
    }

    static func feedbackCopy(_ feedback: SettingsView.WebSearchKeySaveFeedback) -> String {
        switch feedback {
        case .saved: return "Saved to your Keychain."
        case .cleared: return "Key removed."
        case .writeFailed: return "Couldn't write to the Keychain. Try again."
        }
    }

    static func isFailure(_ feedback: SettingsView.WebSearchKeySaveFeedback) -> Bool {
        if case .writeFailed = feedback { return true }
        return false
    }

    // MARK: - Browsing

    private var browseSection: some View {
        SettingsSection(
            "Browsing",
            subtitle: "`browse` fetches a page and hands its text to the model. The model picks the URL, so by default you approve each destination first."
        ) {
            Toggle(isOn: browseAutoApproveBinding) {
                SettingsRowLabel(
                    title: "Approve every page automatically",
                    description: "Skips the confirmation for unattended use. Private and local addresses stay blocked either way."
                )
            }
            .toggleStyle(TrailingSettingsToggleStyle())
            .accessibilityLabel("Approve every page automatically")
            .accessibilityHint("Skips confirmation for public pages. Private and local addresses remain blocked.")
            .accessibilityIdentifier("Settings.Tools.Browse.AutoApproveToggle")
        }
    }

    private var browseAutoApproveBinding: Binding<Bool> {
        Binding(
            get: { browseApproval.mode == .autoApproveAll },
            set: { browseApproval.mode = $0 ? .autoApproveAll : .ask }
        )
    }

    // MARK: - Embedded API security

    static func embeddedBearerIssueCopy(_ issue: EmbeddedBearerStorageIssue) -> String {
        switch issue {
        case .generationFailed:
            return "Secure key generation failed, so the model was not started."
        case .missingSecret:
            return "No usable saved key was found, so this model started with a one-time key."
        case .corruptedCredential:
            return "The saved credential was malformed, so this model started with a one-time key."
        case .unavailableKeychain:
            return "The Keychain is unavailable, so this model started with a one-time key."
        case .writeFailed:
            return "The Keychain couldn’t store a new key, so this model started with a one-time key. Restart the model to try again."
        case .deleteFailed:
            return "The saved key couldn’t be removed from your Keychain. Retry cleanup before relying on Every start storage."
        }
    }

    // MARK: - Shared layout

    // NOTE: private ``header(_:_:)`` and ``card(_:)`` helpers lived here
    // and were the second of four copies of the same pair. Both are now
    // ``SectionHeader`` + ``SettingsSection``.

    static func glyph(for name: String) -> String {
        switch name {
        case "web_search": return "magnifyingglass"
        case "browse": return "globe"
        case "weather": return "cloud.sun"
        case "youzi_models": return "square.stack.3d.up"
        case "youzi_load_model": return "play.circle"
        case "youzi_generate_image": return "photo"
        case "youzi_synthesize_speech": return "waveform"
        case "youzi_create_storybook": return "book"
        default: return "wrench.and.screwdriver"
        }
    }
}
