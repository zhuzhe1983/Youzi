import Foundation
import Testing
@testable import Rapid

@MainActor
@Suite("Tool-loop budget integration", .serialized)
struct ToolLoopBudgetIntegrationTests {
    @Test("three tool rounds end in a tools-disabled synthesis answer")
    func cappedLoopSynthesizesInsteadOfFailing() async throws {
        ToolLoopBudgetProtocol.reset()
        let registry = CountingToolRegistry()
        let client = ChatStreamClient(
            baseURL: URL(string: "fake://tool-loop")!,
            session: ToolLoopBudgetProtocol.session()
        )
        let model = ChatViewModel(
            client: client,
            tools: registry,
            persistsConversations: false
        )

        model.send("Research this topic thoroughly", alias: "test-model")
        for _ in 0..<200 where model.isStreaming {
            try await Task.sleep(for: .milliseconds(10))
        }

        #expect(!model.isStreaming)
        #expect(registry.runCount == 3)
        #expect(ToolLoopBudgetProtocol.requestBodies.count == 4)
        #expect(model.messages.last?.content == "Here is the answer from the evidence.")
        #expect(model.messages.last?.status == .complete)
        #expect(model.lastError == nil)

        let finalBody = try #require(ToolLoopBudgetProtocol.requestBodies.last)
        let json = try #require(
            JSONSerialization.jsonObject(with: finalBody) as? [String: Any]
        )
        #expect(json["tools"] == nil)
        let messages = try #require(json["messages"] as? [[String: Any]])
        let system = try #require(messages.first)
        #expect((system["content"] as? String)?.contains("tool-use budget") == true)
    }

    @Test("Installing local tools does not expand an ordinary search loop")
    func installedLocalToolsKeepOrdinaryCap() async throws {
        ToolLoopBudgetProtocol.reset()
        let registry = CountingToolRegistry()
        registry.definitions += YouziLocalModelTools.definitions
        let model = ChatViewModel(
            client: ChatStreamClient(baseURL: URL(string: "fake://tool-loop")!, session: ToolLoopBudgetProtocol.session()),
            tools: registry, persistsConversations: false
        )
        model.send("Research", alias: "test-model")
        for _ in 0..<200 where model.isStreaming { try await Task.sleep(for: .milliseconds(10)) }
        #expect(!model.isStreaming && registry.runCount == 3)
        let body = try #require(ToolLoopBudgetProtocol.requestBodies.last)
        let json = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
        #expect(json["tools"] == nil)
    }

    @Test("A local workflow expands once to 24 calls and still caps batched requests")
    func localWorkflowBudget() async throws {
        ToolLoopBudgetProtocol.reset(batched: true, localLoop: true)
        let registry = CountingToolRegistry()
        registry.definitions += YouziLocalModelTools.definitions
        let model = ChatViewModel(
            client: ChatStreamClient(baseURL: URL(string: "fake://tool-loop")!, session: ToolLoopBudgetProtocol.session()),
            tools: registry, persistsConversations: false
        )
        model.send("Make a book", alias: "test-model")
        for _ in 0..<200 where model.isStreaming { try await Task.sleep(for: .milliseconds(10)) }
        #expect(!model.isStreaming && registry.runCount == 24)
        let body = try #require(ToolLoopBudgetProtocol.requestBodies.last)
        let json = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
        #expect(json["tools"] == nil)
        #expect(model.messages.filter { $0.role == .tool && $0.content.contains("budget exhausted") }.count == 2)
    }

    @Test("raw calls in the tools-disabled final round fail without more execution")
    func finalArtifactFails() async throws {
        ToolLoopBudgetProtocol.reset(rawFinal: true)
        let registry = CountingToolRegistry()
        let model = ChatViewModel(
            client: ChatStreamClient(baseURL: URL(string: "fake://tool-loop")!, session: ToolLoopBudgetProtocol.session()),
            tools: registry, persistsConversations: false
        )
        model.send("Research", alias: "test-model")
        for _ in 0..<200 where model.isStreaming { try await Task.sleep(for: .milliseconds(10)) }
        #expect(!model.isStreaming)
        #expect(registry.runCount == 3)
        #expect(ToolLoopBudgetProtocol.requestBodies.count == 4)
        #expect(model.messages.last?.status == .failed)
        #expect(model.messages.last?.toolCallArtifactSuppressed == true)
        #expect(model.lastError != nil)
    }

    @Test("a batched response cannot execute past the three-call budget")
    func batchedCallsAreCappedIndividually() async throws {
        ToolLoopBudgetProtocol.reset(batched: true)
        let registry = CountingToolRegistry()
        let model = ChatViewModel(
            client: ChatStreamClient(
                baseURL: URL(string: "fake://tool-loop")!,
                session: ToolLoopBudgetProtocol.session()
            ),
            tools: registry,
            persistsConversations: false
        )

        model.send("Research several sources", alias: "test-model")
        for _ in 0..<200 where model.isStreaming {
            try await Task.sleep(for: .milliseconds(10))
        }

        #expect(!model.isStreaming)
        #expect(registry.runCount == 3)
        #expect(ToolLoopBudgetProtocol.requestBodies.count == 2)
        #expect(model.messages.last?.content == "Here is the answer from the evidence.")
        let toolRows = model.messages.filter { $0.role == .tool }
        #expect(toolRows.count == 5)
        #expect(toolRows.filter { $0.content.contains("budget exhausted") }.count == 2)
    }

    @Test("A rejected HTML draft forces a repair, saves once and keeps previews local")
    func htmlRepair() async throws {
        let (model, fixture) = await runHTML(["broken", "fixed"])
        #expect(ToolLoopBudgetProtocol.requestBodies.count == 3)
        #expect(fixture.saved.values.map { $0.0.data } == [Data("fixed".utf8)])
        let rows = model.messages.filter { $0.role == .tool }
        #expect(rows.map(\.status) == [.failed, .complete])
        #expect(rows.last?.htmlThumbnail == Data([1,2,3]))
        let second = try #require(JSONSerialization.jsonObject(with: ToolLoopBudgetProtocol.requestBodies[1]) as? [String: Any])
        let tools = try #require(second["tools"] as? [[String: Any]])
        #expect(tools.count == 1)
        let choice = try #require(second["tool_choice"] as? [String: Any])
        #expect((choice["function"] as? [String: String])?["name"] == "youzi_save_html")
        let final = String(decoding: try #require(ToolLoopBudgetProtocol.requestBodies.last), as: UTF8.self)
        // A successful patch needs its base and replacement for the
        // requested explanation. The local JPEG must never be sent.
        #expect(final.contains("old_text") && !final.contains("AQID") && final.contains("fixed"))
        #expect(model.messages.last?.status == .complete)
    }

    @Test("HTML cannot finish with unsupported success prose or run past its repair allowance")
    func htmlFailure() async {
        for drafts in [["broken"], ["a", "b", "c", "fixed"]] {
            let (model, fixture) = await runHTML(drafts)
            #expect(fixture.saved.isEmpty)
            #expect(model.messages.last?.status == .failed)
            #expect(model.messages.last?.content.contains("HTML") == true)
            #expect(model.messages.last?.content.contains("Here is the answer") == false)
            #expect(ToolLoopBudgetProtocol.requestBodies.count == (drafts.count == 1 ? 2 : 3))
        }
    }

    @Test("A direct HTML delivery reports only native evidence and needs no extra model round")
    func htmlDelivery() async throws {
        let goal = "给我写个鹈鹕蹬自行车的 three.js html 文件"
        let (model, fixture) = await runHTML(["broken", "fixed"], goal: goal)
        #expect(ToolLoopBudgetProtocol.requestBodies.count == 2)
        #expect(fixture.saved.count == 1)
        let review = try #require(model.messages.last(where: { $0.role == .tool }).flatMap { YouziHTMLReview.read($0.content) })
        #expect(model.messages.last?.content == review.deliveryMessage(chinese: YouziI18nConfig.shared.isChinese))
        #expect(model.messages.last?.status == .complete)
        #expect(!YouziHTMLTurn.isSinglePageRequest("写网页并介绍用法"))
        #expect(!YouziHTMLTurn.isSinglePageRequest("How does the HTML interpreter work?"))
    }

    private func runHTML(_ drafts: [String], goal: String = "Create an HTML file and explain it") async -> (ChatViewModel, YouziLocalModelToolsTests.Fixture) {
        ToolLoopBudgetProtocol.reset()
        ToolLoopBudgetProtocol.htmlDrafts = drafts
        let fixture = YouziLocalModelToolsTests.Fixture()
        var dependencies = fixture.tools.dependencies
        dependencies.inspectHTML = { source, _ in
            source == "fixed" ? .init(review: .init(status: .checked), thumbnail: Data([1,2,3])) : .failed(.syntax)
        }
        let tools = BuiltinToolRegistry()
        tools.localModels = YouziLocalModelTools(dependencies: dependencies, preferences: fixture.preferences)
        let model = ChatViewModel(
            client: ChatStreamClient(baseURL: URL(string: "fake://tool-loop")!, session: ToolLoopBudgetProtocol.session()),
            tools: tools, toolDefaults: fixture.preferences, persistsConversations: false
        )
        model.send(goal, alias: "test-model")
        await model._testingWaitForCurrentTurn()
        return (model, fixture)
    }
}

@MainActor
private final class CountingToolRegistry: ToolRegistry {
    private(set) var runCount = 0

    var definitions = [
        ToolDefinition(
            name: "lookup",
            description: "Look up evidence",
            parameters: .object(["type": .string("object")])
        )
    ]

    func run(_ call: ToolCall) async -> ToolCallResult {
        runCount += 1
        return ToolCallResult(
            toolCallID: call.id,
            content: "Evidence item \(runCount)"
        )
    }
}

private final class ToolLoopBudgetProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var requestBodies: [Data] = []
    nonisolated(unsafe) static var sendsBatchedCalls = false

    nonisolated(unsafe) static var rawFinal = false
    nonisolated(unsafe) static var localLoop = false
    nonisolated(unsafe) static var htmlDrafts: [String] = []

    static func reset(batched: Bool = false, rawFinal: Bool = false, localLoop: Bool = false) {
        htmlDrafts = []
        Self.localLoop = localLoop
        Self.rawFinal = rawFinal
        requestBodies = []
        sendsBatchedCalls = batched
    }

    static func session() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ToolLoopBudgetProtocol.self]
        return URLSession(configuration: config)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let body = readBody(from: request)
        Self.requestBodies.append(body)
        let requestNumber = Self.requestBodies.count
        let response = HTTPURLResponse(
            url: request.url!,
            statusCode: 200,
            httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "text/event-stream"]
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)

        let stream: String
        if requestNumber <= Self.htmlDrafts.count {
            let source = Self.htmlDrafts[requestNumber - 1]
            let arguments = requestNumber == 2
                ? #"{\"edits\":[{\"old_text\":\"\#(Self.htmlDrafts[0])\",\"new_text\":\"\#(source)\"}]}"#
                : #"{\"filename\":\"page.html\",\"html\":\"\#(source)\"}"#
            stream = """
            data: {"choices":[{"delta":{"tool_calls":[{"index":0,"id":"call_\(requestNumber)","type":"function","function":{"name":"youzi_save_html","arguments":"\(arguments)"}}]},"finish_reason":"tool_calls"}]}

            data: [DONE]

            """
        } else if Self.sendsBatchedCalls, requestNumber == 1 {
            let toolName = Self.localLoop ? "youzi_models" : "lookup"
            let calls = (1...(Self.localLoop ? 26 : 5)).map { index in
                "{\"index\":\(index - 1),\"id\":\"call_\(index)\",\"type\":\"function\",\"function\":{\"name\":\"\(toolName)\",\"arguments\":\"{}\"}}"
            }.joined(separator: ",")
            stream = """
            data: {"choices":[{"delta":{"tool_calls":[\(calls)]},"finish_reason":"tool_calls"}]}

            data: [DONE]

            """
        } else if Self.htmlDrafts.isEmpty, !Self.sendsBatchedCalls, requestNumber <= 3 {
            stream = """
            data: {"choices":[{"delta":{"tool_calls":[{"index":0,"id":"call_\(requestNumber)","type":"function","function":{"name":"lookup","arguments":"{}"}}]},"finish_reason":"tool_calls"}]}

            data: [DONE]

            """
        } else if Self.rawFinal {
            stream = """
            data: {"choices":[{"delta":{"content":"<tool_call><function=lookup><parameter=query>test</parameter></function></tool_call>"},"finish_reason":"stop"}]}

            data: [DONE]

            """
        } else {
            stream = """
            data: {"choices":[{"delta":{"content":"Here is the answer from the evidence."},"finish_reason":"stop"}]}

            data: [DONE]

            """
        }
        client?.urlProtocol(self, didLoad: Data(stream.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}

    private func readBody(from request: URLRequest) -> Data {
        guard let input = request.httpBodyStream else { return request.httpBody ?? Data() }
        input.open()
        defer { input.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while input.hasBytesAvailable {
            let count = input.read(&buffer, maxLength: buffer.count)
            guard count > 0 else { break }
            data.append(buffer, count: count)
        }
        return data
    }
}
