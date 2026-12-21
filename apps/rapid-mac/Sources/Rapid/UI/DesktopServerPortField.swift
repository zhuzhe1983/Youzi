import AppKit
import SwiftUI

/// Shared by Model service and Connect tools so both edit the port that the
/// next launch will actually use, including pins from older desktop builds.
struct DesktopServerPortField: View {
    let server: ServerManager
    var inSettings = false
    @Binding var draft: ModelServicePortDraft
    @Environment(YouziI18nConfig.self) private var language: YouziI18nConfig?
    @State private var saved = false
    private var i18n: YouziI18nConfig { language ?? .shared }
    private var overridden: Bool { draft.environmentPort != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(i18n.text(zh: "服务端口", en: "Port")).font(RapidFont.bodyEmphasis).fixedSize()
                Spacer(minLength: 0)
                TextField(i18n.text(zh: "自动", en: "Auto"), text: $draft.text)
                    .textFieldStyle(.roundedBorder).frame(minWidth: 68, idealWidth: 88, maxWidth: 88)
                    .accessibilityLabel(i18n.text(zh: "服务端口", en: "Service port"))
                    .accessibilityIdentifier(inSettings ? "Settings.Models.Service.Port" : "ConnectTools.ServerPort.Field")
                    .disabled(overridden)
                    .onSubmit { if draft.hasChanges { save() } }
                Button { check() } label: {
                    Label(i18n.text(zh: "重新检测", en: "Check again"), systemImage: "arrow.clockwise")
                        .labelStyle(.iconOnly)
                }
                .help(i18n.text(zh: "重新检测端口", en: "Check port availability again"))
                .accessibilityIdentifier("ModelService.Port.Check")
                if !overridden && !inSettings {
                    Button(i18n.text(zh: "保存", en: "Save")) { save() }
                        .disabled(!draft.canSave)
                        .accessibilityIdentifier("ConnectTools.ServerPort.Save")
                }
            }
            feedback
                .font(RapidFont.caption)
                .fixedSize(horizontal: false, vertical: true)
        }
        .onAppear {
            draft.reload()
            check()
        }
        .onChange(of: draft.text) { _, _ in
            if draft.hasChanges { saved = false }
            check()
        }
        .onChange(of: server.ownedServicePort) { _, _ in check() }
        .onChange(of: server.portFailure?.message) { _, _ in check() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
            draft.reload(keepingEdits: true)
            check()
        }
    }

    @ViewBuilder private var feedback: some View {
        switch draft.status {
        case .invalid:
            Text(i18n.text(zh: "请输入 1024–65535 的整数，或留空使用自动端口。", en: "Enter 1024–65535 or leave blank for automatic selection."))
                .foregroundStyle(.red)
        case .available(let port):
            Text(availableMessage(port)).foregroundStyle(.secondary)
                .accessibilityIdentifier("ModelService.Port.Status")
        case .conflict(let port, let recommendation):
            VStack(alignment: .leading, spacing: 8) {
                Label {
                    Text(conflictMessage(port, recommendation: recommendation))
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                }
                .accessibilityIdentifier("ModelService.Port.Conflict")
                if !overridden, let recommendation {
                    Button(i18n.text(zh: "使用 \(recommendation)", en: "Use \(recommendation)")) {
                        save(recommendation: recommendation)
                    }
                    .accessibilityIdentifier("ModelService.Port.UseRecommendation")
                }
            }
        }
    }

    private func availableMessage(_ port: Int) -> String {
        if overridden {
            return i18n.text(zh: "端口由 RAPID_DESKTOP_PORT 指定。更改该变量后，请重启柚子。",
                             en: "RAPID_DESKTOP_PORT controls this port. Restart Youzi after changing it.")
        }
        if draft.hasChanges {
            return draft.isAutomatic
                ? i18n.text(zh: "保存后将自动选择空闲端口。", en: "Save to select a free port automatically.")
                : i18n.text(zh: "端口 \(port) 可用，保存后下次启动服务时生效。", en: "Port \(port) is available. Save to use it on the next service start.")
        }
        if draft.isAutomatic {
            if let current = server.ownedServicePort {
                return i18n.text(zh: "已启用自动选择。柚子正在使用端口 \(current)。", en: "Automatic selection is on. Youzi is using port \(current).")
            }
            return i18n.text(zh: "自动选择会跳过已占用的端口。当前可用端口为 \(port)。", en: "Automatic selection skips busy ports. Port \(port) is currently available.")
        }
        if server.ownedServicePort == port {
            return i18n.text(zh: "柚子正在使用端口 \(port)。留空并保存可恢复自动选择。", en: "Youzi is using port \(port). Clear and save for automatic selection.")
        }
        if saved || server.ownedServicePort != nil {
            return i18n.text(zh: "已保存端口 \(port)，下次启动服务时生效。", en: "Port \(port) saved. It takes effect on the next service start.")
        }
        return i18n.text(zh: "端口 \(port) 可用。留空并保存可恢复自动选择。", en: "Port \(port) is available. Clear and save for automatic selection.")
    }

    private func conflictMessage(_ port: Int?, recommendation: Int?) -> String {
        let problem: String
        if let port {
            problem = i18n.text(zh: "端口 \(port) 可能已被占用。", en: "Port \(port) is unavailable.")
        } else {
            problem = i18n.text(zh: "自动端口均不可用。", en: "All automatic ports are unavailable.")
        }
        let next = recommendation.map(String.init) ?? i18n.text(zh: "其他空闲端口", en: "a free port")
        if overridden {
            return problem + i18n.text(zh: "请将 RAPID_DESKTOP_PORT 改为 \(next)，再重启柚子。",
                                       en: " Set RAPID_DESKTOP_PORT to \(next), then restart Youzi.")
        }
        return problem + i18n.text(zh: "建议改用 \(next)。", en: " Try \(next).")
    }

    private func check() {
        draft.check(ownedPort: server.ownedServicePort)
    }

    private func save(recommendation: Int? = nil) {
        if draft.save(recommendation: recommendation, ownedPort: server.ownedServicePort) {
            saved = true
            server.didSaveServicePort()
        }
    }
}

/// Let a failed load take the user directly to the same port check.
struct ServicePortFailureNotice: View {
    let message: String
    var dismissPicker: () -> Void = {}
    @Environment(YouziI18nConfig.self) private var i18n
    @Environment(SettingsRouter.self) private var router: SettingsRouter?
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(message).foregroundStyle(.red)
                .fixedSize(horizontal: false, vertical: true)
            if let router {
                Button(i18n.text(zh: "前往模型服务", en: "Open Model service")) {
                    dismissPicker()
                    router.route(toModelTab: .service) { openWindow(id: "settings") }
                }
                .buttonStyle(.link)
                .accessibilityIdentifier("ModelService.Port.OpenSettings")
            }
        }
        .font(RapidFont.caption)
    }
}
