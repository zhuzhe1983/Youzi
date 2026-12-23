import Foundation
import Testing
@testable import Rapid

@MainActor
@Suite("Verified HTML delivery", .serialized)
struct YouziHTMLDeliveryTests {
    typealias Fixture = YouziLocalModelToolsTests.Fixture

    private func call(_ source: String, name: String = "test.html") throws -> ToolCall {
        let data = try JSONEncoder().encode(["filename": name, "html": source])
        return .init(id: UUID().uuidString, name: "youzi_save_html", arguments: String(decoding: data, as: UTF8.self))
    }

    @Test func onlyAcceptedCandidateIsSaved() async throws {
        let f = Fixture()
        var d = f.tools.dependencies
        d.htmlRequest = { "动画" }
        var runs = 0
        d.inspectHTML = { source, intent in
            #expect(intent.requiresMotion)
            runs += 1
            if source.contains("broken") { return .init(review: .failure(.reference, line: 7)) }
            return .init(review: .init(status: .checked, motion: true, responses: [.click]), thumbnail: Data([1,2,3]))
        }
        let registry = BuiltinToolRegistry()
        registry.localModels = YouziLocalModelTools(dependencies: d, preferences: f.preferences)
        let bad = try await registry.run(call("broken"))
        #expect(bad.isError && f.saved.isEmpty)
        #expect(bad.htmlInspection?.review.line == 7)
        #expect(YouziHTMLReview.read(bad.content)?.canRepair == true)
        #expect(try YouziLocalModelToolsTests().json(bad)["saved"] as? Bool == false)
        let good = try await registry.run(call("fixed"))
        #expect(!good.isError && f.saved.count == 1 && runs == 2)
        let review = try #require(YouziHTMLReview.read(good.content))
        #expect(review.attempt == 2 && review.status == .checked && review.motion)
        #expect(review.responses == [.click] && review.digest == YouziHTMLDocument.digest(Data("fixed".utf8)))
        #expect(good.htmlInspection?.thumbnail == Data([1,2,3]))
        #expect(!good.content.contains("AQID"))
        #expect(f.saved.values.first?.0.data == Data("fixed".utf8))
        #expect(f.loads == 0 && f.catalogQueries == 0)
    }

    @Test func sameFailureStopsEvenIfRenamedAndNextTurnCanRecover() async throws {
        let f = Fixture()
        var d = f.tools.dependencies
        var runs = 0
        d.inspectHTML = { _, _ in runs += 1; return .failed(.syntax) }
        let tools = YouziLocalModelTools(dependencies: d, preferences: f.preferences)
        for index in 1...5 {
            let r = try await tools.run(call(index < 4 ? "invalid" : "changed", name: "draft\(index).html"))
            #expect(r.isError)
            #expect(r.htmlInspection?.review.canRepair == (index < 3))
        }
        #expect(runs == 1 && f.saved.isEmpty)
        f.context.turnID = UUID()
        let next = try await tools.run(call("changed"))
        #expect(runs == 2 && next.htmlInspection?.review.attempt == 1)
    }

    @Test func reviewerAdvisesOnceAndCannotOverrideRuntimeFailure() async throws {
        let f = Fixture()
        var d = f.tools.dependencies
        var reviews = 0
        d.inspectHTML = { source, _ in source == "bad" ? .failed(.javascript) : .init(review: .init(status: .checked)) }
        d.reviewHTML = { _, _, _ in reviews += 1; return .init(verdict: .geometry, sawFrames: false) }
        let tools = YouziLocalModelTools(dependencies: d, preferences: f.preferences)
        let invalid = try await tools.run(call("bad"))
        #expect(invalid.isError && reviews == 0)
        let first = try await tools.run(call("first"))
        #expect(first.isError && first.htmlInspection?.review.issue == .geometry && f.saved.isEmpty)
        let second = try await tools.run(call("improved"))
        #expect(!second.isError && f.saved.count == 1 && reviews == 2)
        #expect(second.htmlInspection?.review.visual == .concern)
    }

    @Test func lostReviewDoesNotEraseAnEarlierConcern() async throws {
        let f = Fixture()
        var d = f.tools.dependencies
        d.inspectHTML = { _, _ in .init(review: .init(status: .checked, motion: true)) }
        d.reviewHTML = { _, source, _ in
            source == "first" ? .init(verdict: .geometry, sawFrames: false) : nil
        }
        let tools = YouziLocalModelTools(dependencies: d, preferences: f.preferences)
        let first = try await tools.run(call("first"))
        #expect(first.isError && f.saved.isEmpty)
        let second = try await tools.run(call("revised"))
        let evidence = try #require(YouziHTMLReview.read(second.content))
        #expect(evidence.visual == .unconfirmed && evidence.issue == .geometry)
        #expect(evidence.deliveryMessage(chinese: true).contains("未能确认"))
        #expect(evidence.deliveryMessage(chinese: false).contains("unconfirmed"))
        #expect(!second.isError && f.saved.count == 1)
    }

    @Test func sourceOnlyAndPreferencesNeverExecuteOrRewrite() async throws {
        for prompt in ["请只保存源代码，不要执行", "make a page"] {
            let f = Fixture()
            var d = f.tools.dependencies
            d.htmlRequest = { prompt }
            f.preferences.set(!prompt.hasPrefix("make"), forKey: YouziHTMLIntent.enabledKey)
            d.inspectHTML = { _, _ in Issue.record("source-only ran"); return .failed(.unavailable) }
            d.reviewHTML = { _, _, _ in Issue.record("source-only was reviewed"); return nil }
            let tools = YouziLocalModelTools(dependencies: d, preferences: f.preferences)
            let source = "<script src='three.min.js'></script><script>while(true){}</script>"
            let result = try await tools.run(call(source))
            #expect(!result.isError && result.htmlInspection?.review.status == .sourceOnly)
            #expect(f.saved.values.first?.0.data == Data(source.utf8))
        }
    }

    @Test func switchAndCancellationCannotPublish() async throws {
        for cancel in [false, true] {
            let f = Fixture()
            var d = f.tools.dependencies
            d.inspectHTML = { _, _ in
                if cancel { withUnsafeCurrentTask { $0?.cancel() } }
                else { f.context.turnID = UUID() }
                return .init(review: .init(status: .checked))
            }
            let tools = YouziLocalModelTools(dependencies: d, preferences: f.preferences)
            let request = try call("candidate")
            let result = await Task { await tools.run(request) }.value
            #expect(result.isError && f.saved.isEmpty)
            #expect(result.content.contains(cancel ? "cancelled" : "task_unavailable"))
        }
    }

    @Test func reviewerPrivacyAndVerdicts() throws {
        let inspection = YouziHTMLInspection(review: .init(status: .checked), thumbnail: Data([1,2,3]))
        func request(_ name: String, vision: Bool) -> ChatStreamClient.Request? {
            YouziHTMLReviewer.request(goal: "page", source: "<h1>Hello</h1>", inspection: inspection,
                                      alias: name, vision: vision, contextWindow: 12_000)
        }
        #expect(request("youzi-remote/provider", vision: true) == nil)
        let text = try #require(request("qwen4-35b", vision: false))
        #expect(text.imageMessageID == nil && text.tools == nil)
        let vision = try #require(request("local-vision", vision: true))
        #expect(vision.imageMessageID != nil && vision.tools == nil)
        #expect(YouziHTMLReviewer.verdict("**判断: GEOMETRY**") == .geometry)
        #expect(YouziHTMLReviewer.verdict("COMPOSITION\n") == .composition)
        #expect(YouziHTMLReviewer.verdict("subject, do something else") == nil)
        #expect(YouziHTMLReviewer.verdict("unknown") == nil)
    }

    @Test func measuredBoundsCanGuideRepairsWithoutDecidingTheVerdict() {
        var review = YouziHTMLReview(status: .checked, motion: true, motionBoundsPercent: [6, 18])
        #expect(review.repairHint == nil && !review.canRepair)
        review.issue = .geometry
        review.status = .repair
        #expect(review.repairHint?.contains("6% of viewport width and 18% of height") == true)
        review.motionBoundsPercent = [87, 70]
        #expect(review.repairHint == YouziHTMLIssue.geometry.hint)
    }

    @Test func scopedEditsRecheckTheWholePage() async throws {
        let f = Fixture()
        var d = f.tools.dependencies
        var inspected: [String] = []
        d.inspectHTML = { source, _ in
            inspected.append(source)
            return source.contains("broken") ? .failed(.javascript) : .init(review: .init(status: .checked))
        }
        let tools = YouziLocalModelTools(dependencies: d, preferences: f.preferences)
        let repair = ToolCall(id: "fix", name: "youzi_save_html", arguments:
            #"{"edits":[{"old_text":"broken()","new_text":"draw()"},{"old_text":"标题","new_text":"更新后的标题"}]}"#)
        #expect((await tools.run(repair)).isError)
        let source = "<h1>标题</h1><script>broken()</script>"
        let expected = "<h1>更新后的标题</h1><script>draw()</script>"
        let request = try call(source)
        let result = await tools.run(request)
        var turn = YouziHTMLTurn()
        turn.record(result, for: request)
        #expect(turn.definitions([]).isEmpty && turn.forcedTool([]) == nil)
        let enabled = turn.definitions(YouziLocalModelTools.definitions)
        let definition = try #require(enabled.first)
        let normalized = try #require(NativeToolCallExecutor.normalized(repair, for: definition))
        let fixed = await tools.run(normalized)
        #expect(!fixed.isError && inspected == [source, expected])
        #expect(f.saved.values.first?.0.data == Data(expected.utf8))
        let followup = YouziHTMLTurn().compact([
            .init(role: .user, content: "Create a page"),
            .init(role: .assistant, toolCalls: [request]),
            .init(role: .tool, content: result.content, status: .failed, toolCallID: request.id),
            .init(role: .assistant, toolCalls: [normalized]),
            .init(role: .tool, content: fixed.content, toolCallID: normalized.id),
            .init(role: .assistant, content: "Saved"),
            .init(role: .user, content: "What function draws the page?")
        ], contextWindow: 4096)
        try #require(followup.count == 5)
        let savedCall = try #require(followup[1].toolCalls?.first)
        let projected = try JSONDecoder().decode([String: String].self, from: Data(savedCall.function.arguments.utf8))
        #expect(projected["html"] == expected && savedCall.id == normalized.id)
        #expect(followup[2].content == fixed.content && inspected.count == 2)
        #expect((await tools.run(repair)).isError && f.saved.count == 1)
        _ = await tools.run(request)
        f.context.turnID = UUID()
        #expect((await tools.run(repair)).isError && f.saved.count == 1)
    }

    @Test func editsAreAtomicExactAndBounded() {
        func edit(_ a: String, _ b: String) -> [String: String] { ["old_text": a, "new_text": b] }
        for edits in [
            [edit("aa", "x")], [edit(" ", "x")], [edit("aab", "x"), edit("abc", "y")],
            [edit("missing", "x")], [edit("bc", "\0")], [edit("bc", "bc")],
            [edit("bc", String(repeating: "a", count: 256_000))],
        ] {
            #expect(YouziHTMLDelivery.applying(edits, to: "aaabc") == nil)
        }
    }

    @Test func onlySmallReceiptGoesOnTheWire() throws {
        let msg = ChatMessage(role: .tool, content: "saved", toolCallID: "one", htmlThumbnail: Data([1,2,3]))
        let restored = try JSONDecoder().decode(ChatMessage.self, from: JSONEncoder().encode(msg))
        #expect(restored.htmlThumbnail == msg.htmlThumbnail && restored.imageAttachments.isEmpty)
        let request = ChatStreamClient.Request(alias: "local", messages: [restored], supportsImageInput: true)
        let json = String(decoding: try JSONEncoder().encode(request.messages), as: UTF8.self)
        #expect(!json.contains("AQID") && !json.contains("htmlThumbnail") && json.contains("saved"))
    }

    @Test func oversizedDraftKeepsTheBriefAndRequestsARewrite() throws {
        let draft = try call(String(repeating: "x", count: 12_000))
        let rejected = ToolCallResult(toolCallID: draft.id, content: "failed", isError: true,
                                      htmlInspection: .failed(.javascript))
        var turn = YouziHTMLTurn()
        turn.record(rejected, for: draft, contextWindow: 4096)
        let enabled = turn.definitions(YouziLocalModelTools.definitions)
        #expect(enabled.count == 1 && enabled.first?.function.name == "youzi_save_html")
        #expect(!turn.guidance(default: "").contains("old_text"))
        let history: [ChatMessage] = [
            .init(role: .user, content: "Make an HTML game"),
            .init(role: .assistant, content: "", toolCalls: [draft]),
            .init(role: .tool, content: "failed", toolCallID: draft.id)
        ]
        let compact = turn.compact(history, contextWindow: 4096)
        #expect(compact.map(\.role) == [.user, .assistant, .tool])
        #expect(compact[1].toolCalls?.first?.id == draft.id)
        #expect(compact[1].toolCalls?.first?.function.arguments.contains("omitted") == true)
        #expect(history[1].toolCalls?.first?.function.arguments == draft.function.arguments)
    }

    @Test func followupPreservesBriefAndReceiptWithoutRejectedDrafts() async throws {
        let f = Fixture()
        var d = f.tools.dependencies
        d.inspectHTML = { source, _ in
            source.contains("broken") ? .failed(.syntax) : .init(review: .init(status: .checked))
        }
        let tools = YouziLocalModelTools(dependencies: d, preferences: f.preferences)
        let large = String(repeating: "x", count: 12_000)
        var rows: [ChatMessage] = [.init(role: .user, content: "Create a trail map")]
        for source in ["broken1" + large, "broken2", "<p>trail</p>" + large] {
            let request = try call(source)
            let reply = await tools.run(request)
            rows.append(.init(role: .assistant, toolCalls: [request]))
            rows.append(.init(role: .tool, content: reply.content,
                              status: reply.isError ? .failed : .complete, toolCallID: request.id))
        }
        rows.append(.init(role: .assistant, content: "Saved"))
        let unknown = YouziContextUsageRing(messages: rows, alias: "unknown-alias")
        #expect(unknown.contextWindow == nil)
        #expect(unknown.estimatedTokens > 3000 && unknown.estimatedTokens < 4100)
        let known = YouziContextUsageRing(messages: rows, alias: "qwen3-4b", serverContextWindow: 4096)
        #expect(known.contextWindow == 4096 && known.estimatedTokens < 1000)
        let fallback = YouziContextUsageRing(messages: [], alias: "qwen3-4b", serverContextWindow: 0)
        #expect(fallback.contextWindow == ModelInfoCatalog.contextWindowFallback(forAlias: "qwen3-4b"))

        rows.append(.init(role: .user, content: "Which file was saved?"))
        let compact = YouziHTMLTurn().compact(rows, contextWindow: 4096)
        let wire = ChatViewModel.trimMessagesForContextWindow(compact, contextWindow: 4096)
        try #require(wire.map(\.role) == [.user, .assistant, .tool, .assistant, .user])
        #expect(wire.first?.content == "Create a trail map")
        #expect(wire[1].toolCalls?.first?.function.arguments.contains("omitted") == true)
        #expect(wire[1].toolCalls?.first?.id == wire[2].toolCallID)
        #expect(wire[2].content == rows[6].content && wire[2].content.contains("test.html"))
        #expect(rows[5].toolCalls?.first?.function.arguments.contains(large) == true)
        let roomy = YouziHTMLTurn().compact(rows, contextWindow: 32_768)
        #expect(roomy.count == 5 && roomy[1].toolCalls?.first?.function.arguments.contains(large) == true)
        #expect(f.saved.count == 1)

        // Incomplete, mixed and mismatched turns stay in their original form.
        var mismatch = rows
        mismatch[2].toolCallID = "another-call"
        #expect(YouziHTMLTurn().compact(mismatch, contextWindow: 4096).count == rows.count)
        var mixed = rows
        mixed[1].content = "A separate explanation"
        #expect(YouziHTMLTurn().compact(mixed, contextWindow: 4096).count == rows.count)
        var privateRow = rows
        privateRow[1].wireVisibility = .transcriptOnly
        #expect(YouziHTMLTurn().compact(privateRow, contextWindow: 4096).count == rows.count)
        let unfinished = Array(rows.prefix(7))
        #expect(YouziHTMLTurn().compact(unfinished, contextWindow: 4096).count == unfinished.count)
    }

    @Test func previewRequiresTheExactCheckedArtifact() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("youzi-html-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = YouziDomainStore(fileURL: root.appendingPathComponent("domain.json"))
        let access = YouziWorkspaceAccessCoordinator(managedRoot: root.appendingPathComponent("workspaces"))
        let files = YouziManagedFileStore(root: root.appendingPathComponent("files"), workspaceAccess: access)
        let product = YouziProductModel(store: store, workspaceAccess: access, fileStore: files)
        let task = try #require(product.createTaskDraft(title: "HTML", request: "Make a page"))
        let bytes = Data("<h1>Hello</h1>".utf8)
        let saved = try #require(product.createArtifact(data: bytes, named: "page.html",
            contentTypeIdentifier: "public.html", kind: .document, taskID: task.id))
        var review = YouziHTMLReview(status: .sourceOnly, digest: YouziHTMLDocument.digest(bytes))
        #expect(throws: Error.self) { try YouziHTMLPreview.load(saved, review: review, product: product) }
        review.status = .checked
        let preview = try YouziHTMLPreview.load(saved, review: review, product: product)
        #expect(preview.id == saved.id && Data(preview.source.utf8) == bytes)
        try product.withFileURL(id: saved.fileID) { try Data("<h1>Changed</h1>".utf8).write(to: $0) }
        #expect(throws: Error.self) { try YouziHTMLPreview.load(saved, review: review, product: product) }
    }
}
