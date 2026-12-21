import Foundation
import Testing
@testable import Rapid

@Suite("Model service port checks and recommendations")
struct ModelServicePortDraftTests {
    private let suite = "ModelServicePortDraft.\(UUID())"

    @Test("The other editor follows a saved change without losing an unfinished draft")
    func sharedPreference() throws {
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var settings = ModelServicePortDraft(defaults: defaults, environment: [:])
        var tools = ModelServicePortDraft(defaults: defaults, environment: [:])
        settings.text = "8412"
        settings.check(ownedPort: nil) { _ in true }
        #expect(settings.canSave)
        let saved = settings.save(ownedPort: nil) { _ in true }
        #expect(saved)
        #expect(!settings.canSave)
        tools.reload(keepingEdits: true)
        #expect(tools.text == "8412")

        tools.text = "84"
        tools.check(ownedPort: nil) { _ in true }
        #expect(!tools.canSave)
        settings.text = "8420"
        let changed = settings.save(ownedPort: nil) { _ in true }
        #expect(changed)
        tools.reload(keepingEdits: true)
        #expect(tools.text == "84")
        #expect(tools.savedText == "8420")
        #expect(tools.hasChanges)
        tools.reload()
        #expect(tools.text == "8420")
        #expect(!tools.hasChanges)
    }

    @Test("Inspecting and editing a port cannot silently change the saved number")
    func fixedPort() throws {
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(8001, forKey: ModelServicePreference.portKey)
        var draft = ModelServicePortDraft(defaults: defaults, environment: [:])
        #expect(draft.text == "8001")
        draft.check(ownedPort: 8001) { _ in false }
        #expect(draft.status == .available(8001))
        draft.text = "8000"
        let probe: (Int) -> Bool = { ![8000, 8002].contains($0) }
        draft.check(ownedPort: 8001, isAvailable: probe)
        #expect(draft.status == .conflict(port: 8000, recommendation: 8003))
        #expect(draft.hasChanges)
        #expect(!draft.canSave)
        let busy = draft.save(ownedPort: 8001, isAvailable: probe)
        #expect(!busy)
        let stale = draft.save(recommendation: 8010, ownedPort: 8001, isAvailable: probe)
        #expect(!stale)
        #expect(draft.savedText == "8001")
        let saved = draft.save(recommendation: 8003, ownedPort: 8001, isAvailable: probe)
        #expect(saved)
        #expect(!draft.hasChanges)
        #expect(draft.text == "8003")
        #expect(ModelServicePreference.candidatePorts(environment: [:], defaults: defaults) == [8003])
    }

    @Test("Manual save validates again, including edited numbers, range limits and a new occupant")
    func manualSave() throws {
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var draft = ModelServicePortDraft(defaults: defaults, environment: [:])
        for input in ["0", "-1", "1.5", "abc", "1023", "65536", String(Int.max)] {
            draft.text = input
            let saved = draft.save(ownedPort: nil) { _ in Issue.record("Invalid input reached the socket probe"); return true }
            #expect(!saved)
            #expect(draft.status == .invalid)
            #expect(draft.savedText.isEmpty)
        }
        for port in [1024, 65535] {
            draft.text = " \(port) "
            draft.check(ownedPort: nil) { _ in true }
            #expect(draft.status == .available(port))
            let raced = draft.save(ownedPort: nil) { $0 != port }
            #expect(!raced)
            #expect(draft.savedText != String(port))
            let saved = draft.save(ownedPort: nil) { _ in true }
            #expect(saved)
            #expect(draft.text == String(port))
            #expect(draft.savedText == String(port))
        }
    }

    @Test("The recommendation search is bounded and skips invalid or duplicate ports")
    func boundedSearch() {
        var visited: [Int] = []
        let exhausted = PortAllocator.recommendation(excluding: [8000]) { visited.append($0); return false }
        #expect(exhausted == nil)
        #expect(visited.first == 8001)
        #expect(!visited.contains(8000))
        #expect(visited.count == Set(visited).count)
        #expect(visited.count <= 30)
        for failed in [1, 65535, Int.max] {
            let fallback = PortAllocator.recommendation(excluding: [failed]) {
                #expect(ModelServicePreference.portRange.contains($0))
                return true
            }
            #expect(fallback == 8000)
        }
    }

    @Test("Clearing a legacy port restores automatic fallback, with advice only when the whole range is busy")
    func automaticPort() throws {
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("8042", forKey: PortAllocator.storedPortKey)
        var draft = ModelServicePortDraft(defaults: defaults, environment: [:])
        #expect(draft.text == "8042")
        draft.text = " "
        draft.check(ownedPort: nil) { $0 == 8010 }
        #expect(draft.status == .conflict(port: nil, recommendation: 8010))
        #expect(draft.savedText == "8042")
        let saved = draft.save(ownedPort: nil) { $0 == 8002 }
        #expect(saved)
        #expect(draft.status == .available(8002))
        #expect(draft.isAutomatic)
        #expect(ModelServicePreference.candidatePorts(environment: [:], defaults: defaults) == Array(8000...8009))
        draft.check(ownedPort: nil) { _ in false }
        #expect(draft.status == .conflict(port: nil, recommendation: nil))
    }

    @Test("An environment override is checked without letting the editor overwrite preferences")
    func override() throws {
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(8200, forKey: ModelServicePreference.portKey)
        var draft = ModelServicePortDraft(defaults: defaults, environment: ["RAPID_DESKTOP_PORT": " 8300 "])
        draft.check(ownedPort: nil) { $0 == 8301 }
        #expect(draft.text == "8300")
        #expect(draft.status == .conflict(port: 8300, recommendation: 8301))
        let accepted = draft.save(recommendation: 8301, ownedPort: nil) { _ in true }
        #expect(!accepted)
        #expect(ModelServicePreference.port(in: defaults) == 8200)
    }

    @MainActor @Test("Only a live child owns a port. Saving dismisses only the matching kind of failure")
    func activeServer() {
        let server = ServerManager(testingState: .starting(alias: "local"), activePort: 8001)
        #expect(server.ownedServicePort == nil)
        server._testInstallChild(ProcessGroupChild.testStub())
        #expect(server.ownedServicePort == 8001)
        server._testSetState(.ready(alias: "local"))
        server.didSaveServicePort()
        #expect(server.ownedServicePort == 8001)
        #expect(server.state == .ready(alias: "local"))
        server._testClearChild()
        #expect(server.ownedServicePort == nil)
        server.reportUnavailablePorts(alias: "local", candidates: [8001], chinese: false, environment: [:]) { _ in false }
        #expect(server.portFailure?.message.contains("a free port") == true)
        server.didSaveServicePort()
        #expect(server.portFailure == nil)
        #expect(server.state == .idle)
        let unrelated = ServerState.crashed(alias: "local", message: "Out of memory")
        server._testSetState(unrelated)
        server.didSaveServicePort()
        #expect(server.state == unrelated)
    }
}
