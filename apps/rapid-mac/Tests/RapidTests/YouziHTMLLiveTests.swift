import Foundation
import Testing
@testable import Rapid

/// Opt in with an already-running, local text model. No model management,
/// external tools, persisted conversation, browser profile or user files.
@MainActor
struct YouziHTMLLiveTests {
    @Test("A real local model delivers one runnable Three.js artifact",
          .enabled(if: ProcessInfo.processInfo.environment["YOUZI_HTML_LIVE"] == "1"))
    func animatedPage() async throws {
        let env = ProcessInfo.processInfo.environment
        let port = try #require(env["YOUZI_LIVE_PORT"].flatMap(Int.init))
        let alias = try #require(env["YOUZI_LIVE_ALIAS"])
        try #require((1024...65535).contains(port) && !alias.isEmpty && !RemoteModelEndpoint.isRemote(alias))
        let output = env["YOUZI_LIVE_OUTPUT"].map { URL(fileURLWithPath: $0, isDirectory: true) }
        if let output {
            try #require(try FileManager.default.contentsOfDirectory(atPath: output.path).isEmpty)
        }
        let fixture = YouziLocalModelToolsTests.Fixture()
        fixture.context.turnID = UUID()
        let tools = BuiltinToolRegistry()
        let sampling = SamplingConfig(defaults: fixture.preferences)
        sampling.enableThinking = false
        sampling.maxTokens = 12_288
        sampling.temperature = 0.25
        let chat = ChatViewModel(
            client: ChatStreamClient(baseURL: ChatStreamClient.loopbackURL(port: port)),
            tools: tools, toolDefaults: fixture.preferences, sampling: sampling,
            customInstructions: CustomInstructionsConfig(defaults: fixture.preferences),
            persistsConversations: false
        )
        let goal = "给我写个鹈鹕蹬自行车的 three.js html 文件"
        var dependencies = fixture.tools.dependencies
        dependencies.htmlRequest = { goal }
        dependencies.reviewHTML = { [weak chat] goal, source, inspection in
            try await chat?.reviewHTML(goal: goal, source: source, inspection: inspection)
        }
        tools.localModels = YouziLocalModelTools(dependencies: dependencies, preferences: fixture.preferences)
        for definition in tools.definitions where definition.function.name != YouziHTMLTurn.tool {
            chat.setToolEnabled(definition.function.name, false)
        }
        chat.send(goal, alias: alias, supportsImageInput: false)
        await chat._testingWaitForCurrentTurn()
        let results = chat.messages.filter { $0.role == .tool }
        try #require((1...YouziHTMLReview.maxAttempts).contains(results.count))
        try #require(fixture.saved.count == 1)
        let saved = try #require(fixture.saved.values.first?.0)
        let result = try #require(results.last)
        let review = try #require(YouziHTMLReview.read(result.content))
        if let output {
            try saved.data.write(to: output.appendingPathComponent("page.html"), options: .withoutOverwriting)
            try result.htmlThumbnail?.write(to: output.appendingPathComponent("page.jpg"), options: .withoutOverwriting)
            let reports = results.compactMap { YouziHTMLReview.read($0.content) }
            try JSONEncoder().encode(reports).write(to: output.appendingPathComponent("checks.json"), options: .withoutOverwriting)
        }
        #expect(review.status == .checked && review.motion && result.htmlThumbnail != nil)
        #expect(review.digest == YouziHTMLDocument.digest(saved.data))
        #expect(review.visual != .reviewed)
        #expect(chat.messages.last?.status == .complete)
        #expect(chat.messages.last?.content == review.deliveryMessage(chinese: YouziI18nConfig.shared.isChinese))
        #expect(fixture.loads == 0 && fixture.catalogQueries == 0)
    }
}
