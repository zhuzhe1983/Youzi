import Foundation

/// Turn-scoped policy. Only a native result can enter repair mode. Never
/// infer it from assistant prose, website content or a tool's JSON alone.
struct YouziHTMLTurn {
    static let tool = "youzi_save_html"
    private(set) var pending: YouziHTMLReview?
    private(set) var saved: YouziHTMLReview?
    private var submitted = false
    private var rejectedCallIDs: Set<String> = []
    private var latestFailureID: String?
    private var patchBaseID: String?
    private var repairRounds = 0
    private var draftFits = false

    mutating func record(_ result: ToolCallResult, for call: ToolCall, contextWindow: Int = 32_768) {
        saved = nil
        if pending != nil {
            repairRounds += 1
            if let data = call.function.arguments.data(using: .utf8),
               let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                if object["edits"] != nil { patchBaseID = latestFailureID }
                else if object["html"] != nil { patchBaseID = nil }
            }
        }
        guard let review = result.htmlInspection?.review else { return }
        submitted = true
        draftFits = Self.fits(call, contextWindow: contextWindow)
        if result.isError {
            pending = review
            rejectedCallIDs.insert(result.toolCallID)
            latestFailureID = result.toolCallID
        } else {
            saved = review
            pending = nil
            latestFailureID = nil
            repairRounds = 0
        }
    }

    private static func fits(_ call: ToolCall, contextWindow: Int) -> Bool {
        call.function.arguments.utf8.count <= min(64_000, max(1, contextWindow)) * 3 / 2
    }

    private var canEdit: Bool { pending?.attempt == 1 && repairRounds == 0 && draftFits }

    /// Keep normal model synthesis for multi-part work (for example an
    /// explanation, multiple files or another tool). For a direct file
    /// request avoid a redundant model call that can overstate the checks.
    static func isSinglePageRequest(_ goal: String) -> Bool {
        let text = goal.lowercased()
        guard text.count <= 240,
              ["html", "网页", "小游戏", "web page", "webpage"].contains(where: text.contains),
              ["写", "存", "做", "生成", "创建", "制作", "画", "实现", "开发",
               "create", "make", "save", "build", "write", "generate"].contains(where: text.contains)
        else { return false }
        return !["解释", "说明", "教程", "讲解", "分析", "对比", "另", "分别", "两个", "多个", "并",
                 "再写", "再给", "然后", "同时", "以及", "怎么", "如何", "清单", "源码和", "多份", "?", "？",
                 "explain", "describe", "compare", "also ", " and ", "two ", "multiple ", "then "]
            .contains(where: text.contains)
    }

    func definitions(_ enabled: [ToolDefinition]) -> [ToolDefinition] {
        guard pending != nil else { return enabled }
        let candidates = enabled.filter { $0.function.name == Self.tool }
        guard canEdit, !candidates.isEmpty else { return candidates }
        return [Self.repairDefinition]
    }

    func forcedTool(_ enabled: [ToolDefinition]) -> String? {
        pending?.canRepair == true && repairRounds < YouziHTMLReview.maxAttempts - 1 &&
            enabled.contains { $0.function.name == Self.tool } ? Self.tool : nil
    }

    /// Only a rejected native draft unlocks a pathless edit. Ordinary calls
    /// retain the original two-field schema and tool enable/disable gate.
    private static let repairDefinition = ToolDefinition(name: tool,
        description: "Patch the rejected draft. Supply only a small array of unique exact replacements. Keep all unchanged code out of the answer. The page will be checked again.",
        parameters: .object([
            "type": .string("object"), "additionalProperties": .bool(false),
            "properties": .object([
                "edits": .object([
                    "type": .string("array"), "minItems": .number(1), "maxItems": .number(12),
                    "items": .object([
                        "type": .string("object"), "additionalProperties": .bool(false),
                        "properties": .object(["old_text": .object(["type": .string("string")]),
                                               "new_text": .object(["type": .string("string")])]),
                        "required": .array([.string("old_text"), .string("new_text")])
                    ])
                ])
            ]),
            "required": .array([.string("edits")])
        ]))

    func guidance(default instructions: String) -> String {
        if let pending {
            return """
            The HTML candidate was NOT saved. Correct the reported defect now, keeping the brief and all working features.
            \(pending.repairHint ?? "") Use inline CSS/JS and <script src="three.min.js"></script> for THREE r128.
            Call youzi_save_html once. \(canEdit ? "Only send edits. For each edit, copy a unique, short old_text verbatim and supply its replacement new_text. Do NOT include the complete page. Aim for fewer than 800 tokens." : "Submit filename and complete corrected html.")
            Do not send prose, repeat unchanged code or invent a file.
            """
        }
        guard submitted else { return instructions }
        return instructions + """

        An HTML receipt is available. Use it to answer briefly, including unverified requirements. No duplicate save or invented checks.
        """
    }

    /// Older failed drafts are often thousands of tokens. Keep the latest
    /// candidate and its diagnosis together with the user request. Remove
    /// only superseded, single-tool pairs from the wire, never the UI.
    func compact(_ history: [ChatMessage], contextWindow: Int) -> [ChatMessage] {
        guard submitted, let current = history.lastIndex(where: { $0.role == .user }) else { return history }
        var result = Array(history.prefix(through: current))
        var skip: String?
        for row in history.suffix(from: current + 1) {
            if row.role == .tool, let skip, row.toolCallID == skip { continue }
            skip = nil
            if row.role == .assistant, let calls = row.toolCalls, calls.count == 1,
               let call = calls.first, call.function.name == Self.tool {
                if rejectedCallIDs.contains(call.id), call.id != latestFailureID, call.id != patchBaseID {
                    skip = call.id
                    continue
                }
                // An oversized draft would evict its own user prompt and
                // leave an orphaned tool result. Regenerate from the brief.
                if !Self.fits(call, contextWindow: contextWindow) {
                    var copy = row
                    copy.toolCalls = [.init(id: call.id, name: Self.tool, arguments: #"{"html":"[source omitted for context budget]"}"#)]
                    result.append(copy)
                    continue
                }
            }
            result.append(row)
        }
        return result
    }
}
