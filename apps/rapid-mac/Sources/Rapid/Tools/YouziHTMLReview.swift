import Foundation

/// Requirements come from the current user turn. A generated page cannot
/// disable the checks through a tool argument or its own JavaScript.
struct YouziHTMLIntent: Sendable {
    static let enabledKey = "youzi.html.checkBeforeSaving"
    let sourceOnly: Bool
    let requiresCanvas: Bool
    let requiresMotion: Bool
    let requiresThree: Bool
    let requiresInteraction: Bool
    let requestedInputs: [YouziHTMLReview.Input]
    let tryKeyboard: Bool

    init(_ request: String) {
        let text = request.lowercased()
        func contains(_ terms: [String]) -> Bool { terms.contains { text.contains($0) } }
        let saveOnly = contains(["只保存", "仅保存", "只存源码", "只存代码", "just save", "only save"])
            && !contains(["不要只", "别只", "不能只", "不只", "不要仅", "don't just", "do not just"])
        let noExecution = text.range(
            of: #"(?:请勿|禁止|无需|不用|不要|不许|别|勿|不)\s*(?:自动|先|直接|试)?\s*(?:运行|执行|预览|打开|测试)|\b(?:do not|don't|don’t|never|without)\s+(?:automatically\s+)?(?:run|execut|preview|open|test)|\bas[- ]is\b"#,
            options: .regularExpression
        ) != nil
        sourceOnly = saveOnly || noExecution || contains([
            "原样保存", "只要源码", "只要代码", "只要源文件",
            "source only", "source-only", "save verbatim", "code only", "no preview"
        ])
        requiresThree = contains(["three.js", "threejs", "three js"])
        requiresCanvas = requiresThree || contains(["canvas", "webgl"])
        let still = contains(["静态", "静止", "不要动画", "无需动画", "不用动画", "不需要动画",
                              "static ", "no animation", "still image", "on click", "点击后", "点击开始"])
        requiresMotion = !still && contains(["动画", "动起来", "会动", "蹬自行车", "骑自行车", "骑车",
                                             "animated", "animate ", "animation", "pedaling", "pedalling"])
        let passive = contains(["无需交互", "不要交互", "no interaction"])
        var inputs: [YouziHTMLReview.Input] = []
        if !passive {
            if contains(["可拖", "拖动", "拖拽", "draggable", "drag to"]) { inputs.append(.drag) }
            if contains(["滚轮缩放", "滚轮控制", "mouse wheel", "scroll to zoom"]) { inputs.append(.wheel) }
            if contains(["方向键", "左右键", "arrow keys"]) { inputs.append(.keyboard) }
            if contains(["空格键", "按空格", "空格暂停", "spacebar", "press space"]) { inputs.append(.space) }
            if contains(["可点击", "点击按钮", "点击切换", "clickable", "click the button"]) { inputs.append(.click) }
        }
        requestedInputs = inputs
        requiresInteraction = !inputs.isEmpty || (!passive &&
            contains(["可交互", "交互式", "能操作", "可玩", "interactive", "playable"]))
        tryKeyboard = !passive && contains(["游戏", "game", "2048"])
    }
}

struct YouziHTMLFeedback: Sendable {
    let verdict: YouziHTMLVisualVerdict
    let sawFrames: Bool
}

enum YouziHTMLVisualVerdict: String, Sendable {
    case ok, subject, composition, legibility, geometry

    var concern: YouziHTMLIssue? {
        switch self {
        case .ok: nil
        case .subject: .subject
        case .composition: .composition
        case .legibility: .legibility
        case .geometry: .geometry
        }
    }
}

enum YouziHTMLIssue: String, Error, Codable, Sendable {
    case dependency, javascript, syntax, reference, type, promise, blank, canvas, three, motion, interaction
    case timeout, unavailable, libraryUnavailable, composition, subject, legibility, geometry, patch

    var hint: String {
        switch self {
        case .dependency: "An asset failed or was blocked. Inline everything. Use exactly one <script src=\"three.min.js\"></script> for built-in THREE r128. No CDN, imports or OrbitControls."
        case .javascript: "Uncaught JavaScript error. Check initialization, selectors, and declaration order."
        case .syntax: "JavaScript syntax error. Check quotes, escaping and matching brackets."
        case .reference: "JavaScript reference error. Define missing names before using them."
        case .type: "JavaScript type error. Check DOM elements, function names and library versions."
        case .promise: "Unhandled promise rejection. Resolve dependencies and handle async errors."
        case .blank: "No visible content in the opening viewport. Render a visible first frame without user input."
        case .canvas: "The requested canvas is missing, hidden or empty. Set its size, append it and draw the scene."
        case .three: "Use THREE.WebGLRenderer and actually draw the requested Three.js scene."
        case .motion: "No visible frame change. Start the requested animation and update the rendered objects each frame."
        case .interaction: "No visible response to the input probe. Wire up controls and redraw after input."
        case .timeout: "The page stopped responding. Remove blocking loops and reduce rendering cost."
        case .unavailable: "The local preview could not be verified."
        case .libraryUnavailable: "The bundled Three.js library could not be verified."
        case .composition: "The main subject is clipped, occluded or too small. Adjust framing and camera angle to show the full action."
        case .subject: "The requested subject or its primary action is not recognizable. Correct geometry, poses and relationships."
        case .legibility: "Important text or controls overlap or are unreadable. Correct the layout and contrast."
        case .geometry: """
        Verify axes and contact at four phases of the motion. Keep parts on a common axle in one rotating group. \
        For a moving joint, use the target's ACTUAL position after rotation in the parent's coordinates. \
        In THREE use target.getWorldPosition(v) then parent.worldToLocal(v). Attach the endpoint there. \
        Join points A,B with a unit Y cylinder at their midpoint, length |B-A|, quaternion.setFromUnitVectors(Y, normalize(B-A)). \
        Prefer this to independent sine motion or guessed angles. Check the full subject from a clear side view. \
        Limit edits to the affected parts.
        """
        case .patch: "An edit did not have a unique exact match. The draft is unchanged. Return the complete corrected HTML."
        }
    }

    func label(chinese: Bool) -> String {
        guard chinese else { return hint }
        return switch self {
        case .dependency: "页面依赖的资源无法离线加载"
        case .javascript: "脚本运行出错"
        case .syntax: "脚本有语法错误"
        case .reference: "脚本使用了未定义的名称"
        case .type: "脚本类型错误"
        case .promise: "异步操作出错"
        case .blank: "页面没有显示内容"
        case .canvas: "没有看到有效画布"
        case .three: "未检测到 Three.js 绘制的场景"
        case .motion: "未检测到画面变化"
        case .interaction: "未检测到操作后的画面响应"
        case .timeout: "页面运行超时"
        case .unavailable: "无法启动隔离预览"
        case .libraryUnavailable: "无法校验内置 Three.js"
        case .composition: "画面主体太小、被遮挡或超出视野"
        case .subject: "画面未清楚呈现要求的主体或动作"
        case .legibility: "文字或控件有遮挡，难以辨认"
        case .geometry: "部件的位置、转轴或联动可能有误"
        case .patch: "未能精确定位修改处，草稿未变"
        }
    }
}

/// Only finite host-generated categories and counts can cross the tool wire.
/// Page strings, console output, images and exception messages stay local.
struct YouziHTMLReview: Codable, Hashable, Sendable {
    enum Status: String, Codable { case checked, sourceOnly = "source_only", repair, unavailable }
    enum Input: String, Codable {
        case click, drag, keyboard, wheel, space

        func label(chinese: Bool) -> String {
            switch self {
            case .click: chinese ? "点击" : "click"
            case .drag: chinese ? "拖动" : "drag"
            case .keyboard: chinese ? "右方向键" : "right arrow"
            case .wheel: chinese ? "滚轮" : "mouse wheel"
            case .space: chinese ? "空格键" : "space bar"
            }
        }
    }
    enum Visual: String, Codable { case notChecked = "not_checked", codeReviewed = "code_reviewed", reviewed, concern, unconfirmed }
    var status: Status
    var issue: YouziHTMLIssue?
    var line: Int?
    var motion: Bool = false
    var motionBoundsPercent: [Int]?
    var responses: [Input] = []
    var missingInputs: [Input] = []
    var visual: Visual = .notChecked
    var attempt: Int = 1
    var digest: String?
    static let maxAttempts = 3

    static func failure(_ issue: YouziHTMLIssue, line: Int? = nil) -> Self {
        .init(status: issue == .unavailable || issue == .libraryUnavailable ? .unavailable : .repair,
              issue: issue, line: line)
    }

    var canRepair: Bool { status == .repair && attempt < Self.maxAttempts }

    /// A small region of change can indicate a distant camera, but can also
    /// be correct (a blinking cursor, a clock). It is never a failure alone.
    var repairHint: String? {
        guard let issue else { return nil }
        if issue == .interaction, !missingInputs.isEmpty {
            return issue.hint + " Missing: " + missingInputs.map(\.rawValue).joined(separator: ", ") + "."
        }
        guard [.composition, .subject, .geometry].contains(issue),
              let region = motionBoundsPercent, region.count == 2,
              region.allSatisfy({ (1...30).contains($0) }) else { return issue.hint }
        return issue.hint + """

        Changed pixels span only \(region[0])% of viewport width and \(region[1])% of height. \
        Check framing. For a featured moving subject, fit the camera to that subject alone, \
        excluding scenery. Keep the entire action visible with a margin.
        """
    }

    var object: [String: Any] {
        var fields = (try? JSONSerialization.jsonObject(with: JSONEncoder().encode(self)) as? [String: Any]) ?? [:]
        if let repairHint { fields["hint"] = repairHint }
        if status == .checked { fields["scope"] = "Offline WebKit sample. Motion means pixels changed. Only the recorded inputs produced a visible change. Do not claim other controls or animation details were tested." }
        return fields
    }

    static func read(_ content: String) -> Self? {
        struct Receipt: Decodable { let verification: YouziHTMLReview }
        guard content.utf8.count <= 128_000 else { return nil }
        return try? JSONDecoder().decode(Receipt.self, from: Data(content.utf8)).verification
    }

    func summary(chinese: Bool) -> String {
        if status == .sourceOnly { return chinese ? "仅保存源码，未运行" : "Source saved without running" }
        if issue == .interaction, !missingInputs.isEmpty {
            let names = missingInputs.map { $0.label(chinese: chinese) }.joined(separator: chinese ? "、" : ", ")
            return chinese ? "未检测到\(names)后的画面变化" : "No visible response to \(names)"
        }
        if let issue {
            let location = line.map { chinese ? "（第 \($0) 行）" : " (line \($0))" } ?? ""
            let prefix = visual == .unconfirmed ? (chinese ? "上次发现的问题尚未核实 · " : "Previous concern unconfirmed · ") : ""
            return prefix + issue.label(chinese: chinese) + location
        }
        var items = [chinese ? "已离线运行" : "Ran offline"]
        if motion { items.append(chinese ? "画面有变化" : "Frames changed") }
        if !responses.isEmpty {
            let names = responses.map { $0.label(chinese: chinese) }.joined(separator: chinese ? "、" : ", ")
            items.append(chinese ? "\(names)有响应" : "Responded to \(names)")
        }
        if visual == .reviewed { items.append(chinese ? "模型已看图复核" : "Model reviewed preview") }
        if visual == .codeReviewed { items.append(chinese ? "模型已复核源码" : "Model reviewed source") }
        return items.joined(separator: " · ")
    }

    /// A one-file delivery needs a short account of the observed result.
    /// Describing the authored code as proof of its effect is misleading.
    func deliveryMessage(chinese: Bool) -> String {
        if status == .sourceOnly {
            return chinese ? "HTML 源码已原样保存到「我的文件」，未运行。" : "The HTML source was saved unchanged to My Files without running it."
        }
        let input = responses.map { $0.label(chinese: chinese) }.joined(separator: chinese ? "、" : ", ")
        if chinese {
            var text = issue == nil ? "网页已保存到「我的文件」。" : "已将可运行的草稿保存到「我的文件」。"
            text += attempt > 1 ? "修改后已重新离线运行" : "已离线运行"
            if motion { text += "，检测到画面变化" }
            if !input.isEmpty { text += "，\(input)有响应" }
            text += "。"
            if let issue {
                text += "\n\n" + issue.label(chinese: true)
                text += visual == .unconfirmed ? "。修改后未能确认这个问题是否已解决。" : "，请在预览中核对。"
            }
            else if visual == .notChecked || visual == .codeReviewed {
                text += visual == .codeReviewed ? "模型检查了源码，未核对截图。" : "未核对画面内容。"
            }
            return text + "点「交互预览」即可查看。"
        }
        var text = issue == nil ? "Saved the page to My Files." : "Saved a runnable draft to My Files."
        text += attempt > 1 ? " Reran the revised page offline." : " Ran the page offline."
        if motion { text += " The frames changed." }
        if !input.isEmpty { text += " The page responded to \(input)." }
        if issue != nil { text += "\n\nNeeds review. " + summary(chinese: false) }
        else if visual != .reviewed { text += " The visual content has not been reviewed." }
        return text + " Select Preview to try it."
    }
}

struct YouziHTMLInspection: Hashable, Sendable {
    var review: YouziHTMLReview
    var thumbnail: Data?
    var laterFrame: Data?

    static func failed(_ issue: YouziHTMLIssue) -> Self { .init(review: .failure(issue)) }
}
