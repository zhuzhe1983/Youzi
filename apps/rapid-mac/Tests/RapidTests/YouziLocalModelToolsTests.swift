import Foundation
import Testing
@testable import Rapid

@MainActor
@Suite("Youzi local multimodal tools", .serialized)
struct YouziLocalModelToolsTests {
    @MainActor final class Fixture {
        let image = ModelEntry(alias: "local-image", hfRepo: "local/image", sizeOnDisk: "4 GiB", cached: true, kind: .image, imageCapability: .generation)
        let video = ModelEntry(alias: "local-video", hfRepo: "local/video", sizeOnDisk: "8 GiB", cached: true, kind: .video, videoCapabilities: [.textToVideo, .imageToVideo])
        let speech = ModelEntry(alias: "local-voice", hfRepo: "local/voice", sizeOnDisk: "1 GiB", cached: true, kind: .audio, audioCapability: .speech)
        let missing = ModelEntry(alias: "missing", hfRepo: "local/missing", sizeOnDisk: nil, cached: false, kind: .image, imageCapability: .generation)
        var context = YouziLocalModelTools.Context(taskID: UUID(), projectID: nil)
        var ready: Set<String> = []
        var additionalModels: [ModelEntry] = []
        var generatedWith: [String] = []
        let suite = "YouziModelToolPolicy." + UUID().uuidString
        lazy var preferences = UserDefaults(suiteName: suite)!
        deinit { UserDefaults.standard.removePersistentDomain(forName: suite) }
        var loads = 0
        var catalogQueries = 0
        var snapshotQueries = 0
        var savedContentTypes: [String] = []
        var generations = 0
        var capturedSize: String?
        var capturedImage: ImageGenerationOptions?
        var imageParameters: ImageGenerationParameters?
        var capturedVoice: String?
        var inspectedVideoModels: [String] = []
        var capturedVideo: YouziLocalVideoTool.Input?
        var videoHook: (() -> Void)?
        var saved: [UUID: (YouziLocalModelTools.Asset, YouziLocalModelTools.Context)] = [:]
        var imageError: ImageClientError?
        var loadFails = false
        let png = Data([137, 80, 78, 71, 13, 10, 26, 10, 0])
        let wav = Data("RIFF0000WAVE0000".utf8)
        lazy var tools = YouziLocalModelTools(dependencies: .init(
            catalog: { [self] in catalogQueries += 1; return [image, speech, missing] + additionalModels },
            snapshot: { [self] in snapshotQueries += 1; return snapshot },
            load: { [self] entry in loads += 1; if loadFails { return false }; ready.insert(entry.alias); return true },
            image: { [self] prompt, entry, options in generatedWith.append(entry.alias); generations += 1; capturedSize = options.size; capturedImage = options; if let imageError { throw imageError }; return GeneratedImage(pngData: png, prompt: prompt, isEdit: false, parameters: imageParameters) },
            speech: { [self] _, entry, voice in generatedWith.append(entry.alias); generations += 1; capturedVoice = voice; return SynthesizedAudio(data: wav, contentType: "audio/wav") },
            context: { [self] in context },
            save: { [self] data, name, contentType, kind, context in
                let id = UUID()
                savedContentTypes.append(contentType)
                saved[id] = (.init(id: id, name: name, kind: kind, mime: kind == .image ? "image/png" : "audio/wav", data: data), context)
                return .init(artifactID: id, fileID: UUID(), name: name)
            },
            read: { [self] id, context in
                guard let (asset, owner) = saved[id], owner.taskID == context.taskID else { throw YouziLocalModelTools.Failure.file_unavailable }
                return asset
            },
            video: { [self] input, entry in
                capturedVideo = input; generatedWith.append(entry.alias); generations += 1; videoHook?()
                return Data([0, 0, 0, 20]) + Data("ftypisom0000".utf8)
            },
            videoCapabilities: { [self] entry in
                inspectedVideoModels.append(entry.alias)
                let json = """
                {"model":"\(entry.alias)","family":"ltx-2.3","modes":["text-to-video"],"limits":{
                "size":{"type":"fixed","values":["512x512"]},
                "seconds":{"minimum":1,"maximum":4,"default":4},"fps":{"minimum":24,"maximum":24,"default":24,"fixed":true},
                "frames":{"minimum":9,"maximum":121,"step":8,"offset":1},
                "workload":{"metric":"pixel_frames","maximum":100000000,"dimension_rounding":"ceil_to_64"}}}
                """
                return try JSONDecoder().decode(VideoCapabilities.self, from: Data(json.utf8)).validated()
            }
        ), preferences: preferences)
        var snapshot: ModelResidencySnapshot {
            ModelResidencySnapshot(memoryLimitBytes: 100, memoryUsedBytes: 30, memoryAvailableBytes: 70,
                idleTTLSeconds: 0, loadsTotal: loads, evictionsTotal: 0,
                models: ([image] + additionalModels).filter { ready.contains($0.alias) }.map { Self.resident($0.alias, path: $0.hfRepo ?? $0.alias) },
                audioLanes: ready.contains(speech.alias) ? [.init(lane: "tts", model: speech.hfRepo, state: "busy")] : [])
        }
        static func resident(_ alias: String, path: String, state: String = "resident") -> ResidentModelStatus {
            .init(id: alias, modelPath: path, aliases: ["other-alias"], modality: "image", state: state,
                  pinned: true, primary: false, activeRequests: 0, estimatedBytes: 30, measuredBytes: nil, idleSeconds: 0)
        }
        func call(_ name: String, _ args: [String: Any] = [:]) async throws -> ToolCallResult {
            let json = String(decoding: try JSONSerialization.data(withJSONObject: args), as: UTF8.self)
            return await tools.run(ToolCall(id: UUID().uuidString, name: name, arguments: json))
        }
    }

    func json(_ result: ToolCallResult) throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: Data(result.content.utf8)) as? [String: Any])
    }
    func pending(_ store: YouziModelApprovalStore) async throws -> YouziModelApprovalStore.Request {
        for _ in 0..<200 {
            if let request = store.pending { return request }
            try await Task.sleep(for: .milliseconds(5))
        }
        throw YouziLocalModelTools.Failure.generation_failed
    }

    @Test("HTML pages preserve their executable source and return a task-owned file receipt without model discovery")
    func saveHTML() async throws {
        let f = Fixture()
        let html = """
        <!doctype html><meta charset="utf-8"><title>2048 小游戏</title>
        <style>button { color: orange; }</style>
        <button id="tile">2</button>
        <script>document.querySelector('#tile').onclick = e => e.target.textContent *= 2;</script>

        """
        let result = try await f.call("youzi_save_html", ["filename": "2048小游戏.html", "html": html])
        let receipt = try json(result)
        let id = try #require((receipt["artifact_id"] as? String).flatMap(UUID.init(uuidString:)))
        let saved = try #require(f.saved[id])
        #expect(!result.isError && receipt["saved"] as? Bool == true)
        #expect(receipt["filename"] as? String == "2048小游戏.html")
        #expect((receipt["file_id"] as? String).flatMap(UUID.init(uuidString:)) != nil)
        #expect(saved.0.data == Data(html.utf8) && saved.0.kind == .document)
        #expect(saved.1 == f.context && f.savedContentTypes == ["public.html"])
        #expect(f.catalogQueries == 0 && f.snapshotQueries == 0)
        #expect(f.loads == 0 && f.generations == 0 && f.tools.approval.pending == nil)
    }

    @Test("HTML saving rejects paths, hidden files, non-HTML extensions and ambiguous names",
          arguments: ["../a.html", "/tmp/a.html", "folder/a.html", "folder\\a.html",
                      ".hidden.html", ".html", "a.txt", "a:page.html", "a\n.html",
                      " a.html", "a.html "])
    func invalidHTMLName(name: String) async throws {
        let f = Fixture()
        let result = try await f.call("youzi_save_html", ["filename": name, "html": "<html>hello</html>"])
        #expect(result.isError && f.saved.isEmpty && f.catalogQueries == 0)
        #expect(try json(result)["saved"] == nil)
    }

    @Test("HTML content is bounded by UTF-8 bytes, not characters or the old media argument cap")
    func htmlSizeBoundary() async throws {
        let f = Fixture()
        let allowed = "<!doctype html>" + String(repeating: "x", count: 140_000)
        #expect(!(try await f.call("youzi_save_html", ["filename": "large.html", "html": allowed])).isError)
        let tooLarge = String(repeating: "中", count: YouziLocalModelTools.maxHTMLBytes / 3 + 1)
        let result = try await f.call("youzi_save_html", ["filename": "too-large.html", "html": tooLarge])
        #expect(result.isError && f.saved.count == 1)
        #expect(try json(result)["error"] as? String == "output_too_large")
    }

    @Test("HTML saving rejects malformed content, unknown fields and missing task context without a false receipt")
    func htmlFailures() async throws {
        let f = Fixture()
        for args: [String: Any] in [
            ["filename": "a.html", "html": " \n\t"],
            ["filename": "a.html", "html": "<html>\0</html>"],
            ["filename": "a.html", "html": 123],
            ["filename": "a.html", "html": "<html>hello</html>", "path": "/tmp/a.html"],
        ] {
            #expect((try await f.call("youzi_save_html", args)).isError)
        }
        var dependencies = f.tools.dependencies
        dependencies.context = { nil }
        let unavailable = YouziLocalModelTools(dependencies: dependencies, preferences: f.preferences)
        let missingTask = await unavailable.run(.init(id: "missing-task", name: "youzi_save_html",
            arguments: #"{"filename":"a.html","html":"<html>hello</html>"}"#))
        #expect(missingTask.isError && f.saved.isEmpty)
        dependencies.context = { f.context }
        dependencies.save = { _, _, _, _, _ in throw YouziLocalModelTools.Failure.file_unavailable }
        let failedSave = await YouziLocalModelTools(dependencies: dependencies, preferences: f.preferences)
            .run(.init(id: "failed-save", name: "youzi_save_html",
                arguments: #"{"filename":"a.html","html":"<html>hello</html>"}"#))
        #expect(failedSave.isError && f.saved.isEmpty)
        #expect(try json(failedSave)["saved"] == nil)
    }

    @Test("Image controls are per-call and receipts use actual reported values")
    func imageParameters() async throws {
        let f = Fixture(); f.ready.insert(f.image.alias)
        let settings = f.preferences.dictionaryRepresentation()
        f.imageParameters = .init(seed: 321, steps: 40, size: "768x512", guidance: 1, negativePromptApplied: false, elapsedMs: 1234)
        let result = try await f.call("youzi_generate_image", ["model": f.image.alias, "prompt": "moon", "size": "768x512", "seed": 321, "steps": 40, "guidance": 1])
        #expect(!result.isError)
        #expect(f.capturedImage == .init(size: "768x512", seed: 321, steps: 40, guidance: 1))
        let receipt = try #require(try json(result)["generation"] as? [String: Any])
        #expect(receipt["seed"] as? Int == 321 && receipt["steps"] as? Int == 40)
        #expect(receipt["parameters_reported"] as? Bool == true)
        #expect(receipt["negative_prompt_applied"] as? Bool == false)
        #expect(receipt["elapsed_ms"] as? Int == 1234)
        #expect(NSDictionary(dictionary: settings).isEqual(to: f.preferences.dictionaryRepresentation()))
        f.imageParameters = nil
        let oldRuntime = try await f.call("youzi_generate_image", ["model": f.image.alias, "prompt": "moon", "seed": 7])
        let unknown = try #require(try json(oldRuntime)["generation"] as? [String: Any])
        #expect(unknown["parameters_reported"] as? Bool == false && unknown["seed"] == nil)
        #expect(f.capturedImage?.steps == nil && f.capturedImage?.guidance == nil)
    }

    @Test("Common image dimensions align once and the receipt tells the user")
    func flexibleImageSize() async throws {
        let f = Fixture(); f.ready.insert(f.image.alias)
        let result = try await f.call("youzi_generate_image", ["model": f.image.alias, "prompt": "moon", "size": "1920x1080"])
        #expect(!result.isError && f.generations == 1)
        #expect(f.capturedImage?.size == "1920x1088")
        let generation = try #require(try json(result)["generation"] as? [String: Any])
        #expect(generation["requested_size"] as? String == "1920x1080")
        #expect(generation["effective_size"] as? String == "1920x1088")
        #expect(generation["size_adjusted"] as? Bool == true)
        #expect((generation["notice"] as? String)?.contains("Tell the user") == true)
        let shown = try #require(YouziChatArtifactReceipt.sizeAdjustment(content: result.content))
        #expect(shown.requested == "1920×1080" && shown.effective == "1920×1088")
        #expect(YouziImageSize(" 1920 × 1080 ")?.effective == "1920x1088")
        #expect(YouziImageSize("1920*1080")?.effective == "1920x1088")
        #expect(YouziImageSize("1024x1024")?.adjusted == false)
        #expect(YouziImageSize("1344x768")?.effective == "1344x768")
        #expect(YouziImageSize("512x530")?.effective == "512x528")
        #expect(YouziImageSize("1x9999")?.effective == "256x2048")
        for bad in ["0x1080", "-1x1080", "9999999x512", "one x two", "1.5x1024", "512x512x512"] {
            let failure = try await f.call("youzi_generate_image", ["model": f.image.alias, "prompt": "moon", "size": bad])
            #expect(failure.isError && failure.content.contains("invalid_image_size"))
            #expect(YouziLocalModelTools.failureMessage(content: failure.content, chinese: true)?.contains("尺寸") == true)
        }
        #expect(f.generations == 1)
    }

    @Test("Invalid image controls fail before startup approval or generation")
    func invalidImageParameters() async throws {
        let f = Fixture()
        let invalid: [[String: Any]] = [["seed": -1], ["seed": 2147483648], ["seed": true], ["seed": "42"], ["seed": 1.5], ["steps": 0], ["steps": 51], ["steps": 2.5], ["steps": false], ["guidance": -1], ["guidance": 21], ["guidance": true], ["guidance": NSNull()], ["negative_prompt": ""], ["negative_prompt": String(repeating: "x", count: 4001)]]
        for extra in invalid {
            var args: [String: Any] = ["model": f.image.alias, "prompt": "moon"]
            args.merge(extra) { _, new in new }
            let result = try await f.call("youzi_generate_image", args)
            #expect(result.isError && result.content.contains("invalid_arguments"))
        }
        #expect(f.loads == 0 && f.generations == 0 && f.tools.approval.pending == nil)
    }

    @Test("CFG and negative prompt forward together; rejection is not a GPU failure")
    func imageCFG() async throws {
        let f = Fixture(); f.ready.insert(f.image.alias)
        let result = try await f.call("youzi_generate_image", ["model": f.image.alias, "prompt": "moon", "seed": 0, "steps": 1, "guidance": 2.5, "negative_prompt": "blur"])
        #expect(!result.isError)
        #expect(f.capturedImage == .init(seed: 0, steps: 1, guidance: 2.5, negativePrompt: "blur"))
        f.imageError = .http(status: 400, message: "private server details")
        let failed = try await f.call("youzi_generate_image", ["model": f.image.alias, "prompt": "moon"])
        #expect(failed.isError && failed.content.contains("image_parameters_unsupported"))
        #expect(!failed.content.contains("private server details"))
        #expect(f.saved.count == 1)
    }

    @Test("Discovery reports downloaded and actual ready states without changing models")
    func discovery() async throws {
        let f = Fixture(); f.ready.insert(f.speech.alias)
        let result = try await f.call("youzi_models")
        #expect(!result.isError)
        let models = try #require(try json(result)["models"] as? [[String: Any]])
        #expect(models.count == 3)
        #expect(models.first { $0["model"] as? String == f.speech.alias }?["ready"] as? Bool == true)
        #expect(models.first { $0["model"] as? String == f.missing.alias }?["downloaded"] as? Bool == false)
        #expect(f.loads == 0 && f.generations == 0)
        #expect(!result.content.lowercased().contains("bearer"))
    }

    @Test("Missing models never download; on-demand generation asks before loading")
    func missingAndStopped() async throws {
        let f = Fixture()
        let missing = try await f.call("youzi_generate_image", ["model": "missing", "prompt": "moon"])
        #expect(missing.content.contains("model_not_downloaded"))
        let task = Task { try await f.call("youzi_generate_image", ["model": f.image.alias, "prompt": "moon"]) }
        let request = try await pending(f.tools.approval)
        #expect(f.loads == 0 && f.generations == 0)
        f.tools.approval.resolve(id: request.id, allow: true)
        #expect(try await !task.value.isError)
        #expect(f.loads == 1 && f.generations == 1)
        #expect(YouziResidentServicePreference.selected(in: f.preferences).isEmpty)
    }

    @Test("Omitted models use the automatic pool; explicit requests never fall back")
    func automaticRouting() async throws {
        let f = Fixture()
        f.ready = [f.image.alias, f.speech.alias]
        let absent = try await f.call("youzi_generate_image", ["prompt": "moon"])
        #expect(absent.content.contains("automatic_model_unavailable"))
        #expect(f.loads == 0 && f.generations == 0)
        YouziResidentServicePreference.setAliases([f.image.alias], for: .image, in: f.preferences)
        YouziResidentServicePreference.setAliases([f.speech.alias], for: .speech, in: f.preferences)
        let image = try await f.call("youzi_generate_image", ["prompt": "moon"])
        let speech = try await f.call("youzi_synthesize_speech", ["text": "moon"])
        #expect(!image.isError && !speech.isError)
        #expect(f.loads == 0 && f.generations == 2 && f.tools.approval.pending == nil)
        let unknown = try await f.call("youzi_generate_image", ["model": "missing", "prompt": "moon"])
        #expect(unknown.content.contains("model_not_downloaded"))
        let wrongScene = try await f.call("youzi_generate_image", ["model": f.speech.alias, "prompt": "moon"])
        #expect(wrongScene.content.contains("capability_not_supported"))
        let blank = try await f.call("youzi_generate_image", ["model": "", "prompt": "moon"])
        #expect(blank.content.contains("invalid_arguments"))
        #expect(f.generations == 2)
        let discovery = try json(try await f.call("youzi_models"))
        let rows = try #require(discovery["models"] as? [[String: Any]])
        let row = try #require(rows.first { $0["model"] as? String == f.image.alias })
        #expect(row["loading_policy"] as? String == "automatic")
        #expect(row["automatic_for"] as? [String] == ["image"])
        #expect(row["preferred_for"] as? [String] == ["image"])
        #expect(row["default_for"] as? [String] == row["preferred_for"] as? [String])
    }

    @Test("Configured preferred media runs remotely without loading local models", arguments: [RemoteModelSlot.image, .speech, .video])
    func remotePreferredMedia(_ slot: RemoteModelSlot) async throws {
        let f = Fixture()
        let remote = RemoteModelConfiguration(modelID: "provider-model", baseURL: "https://fixture.example/v1", slot: slot)
        f.additionalModels = [remote.entry]
        let doc = RemoteModelDocument(models: [remote], preferredModels: [slot.rawValue: remote.alias])
        f.preferences.set(try JSONEncoder().encode(doc), forKey: RemoteModelRepository.key)
        let name: String
        let args: [String: Any]
        switch slot {
        case .image: name = "youzi_generate_image"; args = ["prompt": "moon", "size": "1920x1080"]
        case .speech: name = "youzi_synthesize_speech"; args = ["text": "hello"]
        default: name = "youzi_generate_video"; args = ["prompt": "moon"]
        }
        let result = try await f.call(name, args)
        #expect(!result.isError)
        #expect(f.loads == 0 && f.tools.approval.pending == nil)
        if slot == .image {
            #expect(f.capturedSize == "1920x1080")
            #expect(f.generatedWith == [remote.alias])
            #expect(try await f.call(name, ["prompt": "moon", "steps": 20]).isError)
            #expect(f.generations == 1)
        }
        let rows = try #require(try json(try await f.call("youzi_models"))["models"] as? [[String: Any]])
        let row = try #require(rows.first { $0["model"] as? String == remote.alias })
        #expect(row["source"] as? String == "remote")
        #expect(row["ready"] as? Bool == false)
        #expect(row["preferred_for"] as? [String] == [slot.rawValue])
        #expect(row["automatic_for"] as? [String] == [])
    }

    @Test("Ready preferred models avoid allocations; explicit on-demand models remain exact")
    func reuseVersusExplicit() async throws {
        let f = Fixture()
        let resident = ModelEntry(alias: "already-loaded", hfRepo: "local/loaded", sizeOnDisk: "2 GiB", cached: true, kind: .image, imageCapability: .generation)
        f.additionalModels = [resident]
        f.ready = [resident.alias]
        YouziResidentServicePreference.setAliases([resident.alias, f.image.alias], for: .image, in: f.preferences)
        #expect(try await !f.call("youzi_generate_image", ["prompt": "moon"]).isError)
        #expect(f.generatedWith == [resident.alias] && f.loads == 0)
        // Remove the stopped model from the pool. An explicit request can still
        // use it, but only after approval, without replacing the pool member.
        YouziResidentServicePreference.setAliases([resident.alias], for: .image, in: f.preferences)
        let task = Task { try await f.call("youzi_generate_image", ["model": f.image.alias, "prompt": "moon"]) }
        let request = try await pending(f.tools.approval)
        #expect(request.alias == f.image.alias)
        f.tools.approval.resolve(id: request.id, allow: true)
        #expect(try await !task.value.isError)
        #expect(f.generatedWith == [resident.alias, f.image.alias])
        #expect(f.loads == 1 && f.ready.contains(resident.alias))
        #expect(YouziResidentServicePreference.aliases(for: .image, in: f.preferences) == [resident.alias])
    }

    @Test("Declining on-demand generation cannot cause fallback or repeated approval")
    func onDemandDenial() async throws {
        let f = Fixture()
        let args: [String: Any] = ["model": f.image.alias, "prompt": "moon"]
        let task = Task { try await f.call("youzi_generate_image", args) }
        let request = try await pending(f.tools.approval)
        f.tools.approval.resolve(id: request.id, allow: false)
        #expect(try await task.value.failureKind == .userDeclined)
        #expect(try await f.call("youzi_generate_image", args).failureKind == .userDeclined)
        #expect(f.loads == 0 && f.generations == 0 && f.tools.approval.pending == nil)
    }

    @Test("Invalid generation arguments never ask for startup")
    func invalidBeforeStartup() async throws {
        let f = Fixture()
        let invalid = try await f.call("youzi_generate_image", ["model": f.image.alias, "prompt": "moon", "approved": true])
        #expect(invalid.content.contains("invalid_arguments"))
        #expect(f.loads == 0 && f.tools.approval.pending == nil)
    }

    @Test("Human approval is required and cannot be supplied as a tool argument")
    func approval() async throws {
        let f = Fixture()
        let spoof = try await f.call("youzi_load_model", ["model": f.image.alias, "reason": "book", "approved": true])
        #expect(spoof.isError && f.loads == 0)
        let task = Task { try await f.call("youzi_load_model", ["model": f.image.alias, "reason": "Illustrations for your book"]) }
        let request = try await pending(f.tools.approval)
        #expect(f.loads == 0)
        f.tools.approval.resolve(id: request.id, allow: true)
        let result = try await task.value
        #expect(!result.isError && f.loads == 1)
        #expect(try json(result)["ready"] as? Bool == true)
        let again = try await f.call("youzi_load_model", ["model": f.image.alias, "reason": "same book"])
        #expect(!again.isError && f.loads == 1 && f.tools.approval.pending == nil)
    }

    @Test("Denial is not retried within the same user turn; a new turn may ask")
    func denial() async throws {
        let f = Fixture()
        let args: [String: Any] = ["model": f.speech.alias, "reason": "narration"]
        let task = Task { try await f.call("youzi_load_model", args) }
        let request = try await pending(f.tools.approval)
        f.tools.approval.resolve(id: request.id, allow: false)
        #expect(try await task.value.failureKind == .userDeclined)
        #expect(try await f.call("youzi_load_model", args).content.contains("user_declined"))
        #expect(f.loads == 0 && f.tools.approval.pending == nil)
        f.context.turnID = UUID()
        let next = Task { try await f.call("youzi_load_model", args) }
        let second = try await pending(f.tools.approval)
        f.tools.approval.resolve(id: second.id, allow: true)
        #expect(try await !next.value.isError)
    }

    @Test("Image runtime failures remain actionable without leaking the server body")
    func imageRuntimeDiagnostic() async throws {
        let f = Fixture()
        f.ready.insert(f.image.alias)
        f.imageError = .http(status: 500, message: "There is no Stream(gpu, 5) in current thread. /private/secret sk-private")
        let result = try await f.call("youzi_generate_image", ["model": f.image.alias, "prompt": "a red square"])
        #expect(result.isError && result.content.contains("image_worker_failed"))
        #expect(!result.content.contains("/private") && !result.content.contains("sk-private"))
        #expect(f.saved.isEmpty && f.generations == 1)
        for chinese in [true, false] {
            let text = try #require(YouziLocalModelTools.failureMessage(content: result.content, chinese: chinese))
            #expect(!text.contains("secret") && !text.contains("sk-private"))
        }
        #expect(YouziLocalModelTools.imageFailure(.emptyResponse) == .image_empty_output)
        #expect(YouziLocalModelTools.imageFailure(.http(status: 400, message: "bad size")) == .image_parameters_unsupported)
        #expect(YouziLocalModelTools.imageFailure(.notReady) == .model_not_ready)
    }

    @Test("Cancelling approval releases the tool and never loads a model")
    func cancellation() async throws {
        let f = Fixture()
        let task = Task { try await f.call("youzi_load_model", ["model": f.image.alias, "reason": "illustration"]) }
        _ = try await pending(f.tools.approval)
        task.cancel()
        #expect(try await task.value.content.contains("cancelled"))
        #expect(f.loads == 0 && f.tools.approval.pending == nil)
    }

    @Test("A delayed dismissal cannot deny a newer approval request")
    func staleApprovalDismissal() async throws {
        let store = YouziModelApprovalStore()
        let first = Task { await store.request(alias: "image", reason: "page", diskSize: nil) }
        let old = try await pending(store)
        store.resolve(id: old.id, allow: true)
        #expect(await first.value)
        let second = Task { await store.request(alias: "speech", reason: "narration", diskSize: nil) }
        let current = try await pending(store)
        store.resolve(id: old.id, allow: false)
        #expect(store.pending?.id == current.id)
        store.resolve(id: current.id, allow: true)
        #expect(await second.value)
    }

    @Test("A failed startup is never reported ready")
    func failedLoad() async throws {
        let f = Fixture(); f.loadFails = true
        let task = Task { try await f.call("youzi_load_model", ["model": f.image.alias, "reason": "illustration"]) }
        let request = try await pending(f.tools.approval)
        f.tools.approval.resolve(id: request.id, allow: true)
        #expect(try await task.value.content.contains("load_failed"))
        #expect(f.ready.isEmpty)
    }

    @Test("Native function dispatch produces image, narration and a real HTML artifact")
    func storybookWorkflow() async throws {
        let f = Fixture(); f.ready = [f.image.alias, f.speech.alias]
        let registry = BuiltinToolRegistry(); registry.localModels = f.tools
        let executor = NativeToolCallExecutor(registry: registry)
        func execute(_ name: String, _ args: [String: Any]) async throws -> ToolCallResult {
            let raw = String(decoding: try JSONSerialization.data(withJSONObject: args), as: UTF8.self)
            return await executor.execute(ToolCall(id: UUID().uuidString, name: name, arguments: raw), advertised: registry.definitions)
        }
        let image = try await execute("youzi_generate_image", ["model": f.image.alias, "prompt": "Tang poet looking at the moon, ink illustration"])
        let voice = try await execute("youzi_synthesize_speech", ["model": f.speech.alias, "text": "床前明月光，疑是地上霜。"])
        let imageID = try #require(try json(image)["artifact_id"] as? String)
        let voiceID = try #require(try json(voice)["artifact_id"] as? String)
        let book = try await execute("youzi_create_storybook", ["title": "静夜思", "pages": [["heading": "月光", "text": "床前明月光，疑是地上霜。", "image_id": imageID, "audio_id": voiceID]]])
        #expect(!image.isError && !voice.isError && !book.isError)
        #expect(f.generations == 2 && f.capturedSize == nil && f.capturedVoice == nil)
        let document = try #require(f.saved.values.first { $0.0.name.hasSuffix(".html") }?.0)
        let html = String(decoding: document.data, as: UTF8.self)
        #expect(html.contains("data:image/png;base64,"))
        #expect(html.contains("data:audio/wav;base64,"))
        #expect(html.contains("<audio controls"))
        #expect(html.contains("床前明月光"))
        #expect(html.contains("default-src 'none'"))
        #expect(f.saved.values.allSatisfy { $0.1.taskID == f.context.taskID })
    }

    @Test("Native video function dispatch saves an MP4 to the originating task, not the newly selected task")
    func videoWorkflow() async throws {
        let f = Fixture(); f.additionalModels = [f.video]; f.ready = [f.video.alias]
        let owner = f.context
        f.videoHook = { f.context = .init(taskID: UUID(), projectID: nil) }
        YouziResidentServicePreference.setAliases([f.video.alias], for: .video, in: f.preferences)
        let registry = BuiltinToolRegistry(); registry.localModels = f.tools
        let executor = NativeToolCallExecutor(registry: registry)
        let call = ToolCall(id: "video-call", name: "youzi_generate_video", arguments: #"{"prompt":"A moonlit lake"}"#)
        let result = await executor.execute(call, advertised: registry.definitions)
        #expect(!result.isError && result.toolCallID == call.id)
        #expect(f.loads == 0 && f.generatedWith == [f.video.alias])
        #expect(f.capturedVideo?.size == nil && f.capturedVideo?.seconds == nil)
        let saved = try #require(f.saved.values.first)
        #expect(saved.0.kind == .video && saved.0.name.hasSuffix(".mp4"))
        #expect(saved.1.taskID == owner.taskID && saved.1.projectID == owner.projectID && saved.1.turnID == owner.turnID)
        #expect(saved.1.taskID != f.context.taskID && saved.1.generation?.operation == .video)
        #expect(try json(result)["artifact_id"] as? String == saved.0.id.uuidString)
    }

    @Test("Native capabilities dispatch exposes exact supported presets without loading")
    func videoCapabilitiesDispatch() async throws {
        let f = Fixture(); f.additionalModels = [f.video]; f.ready = [f.video.alias]
        YouziResidentServicePreference.setAliases([f.video.alias], for: .video, in: f.preferences)
        let registry = BuiltinToolRegistry(); registry.localModels = f.tools
        let executor = NativeToolCallExecutor(registry: registry)
        let call = ToolCall(id: "video-capabilities", name: "youzi_video_capabilities", arguments: "{}")
        let result = await executor.execute(call, advertised: registry.definitions)
        #expect(!result.isError && result.toolCallID == call.id)
        let value = try json(result)
        #expect(value["model"] as? String == f.video.alias)
        let presets = try #require(value["presets"] as? [[String: Any]])
        #expect(presets.first?["size"] as? String == "512x512")
        #expect(presets.first?["seconds"] as? [Int] == [1, 2, 4])
        #expect(f.inspectedVideoModels == [f.video.alias])
        #expect(f.loads == 0 && f.generations == 0 && f.saved.isEmpty && f.tools.approval.pending == nil)
    }

    @Test("Video uses only the automatic pool or an explicitly approved on-demand model")
    func videoPoolAndApproval() async throws {
        let f = Fixture(); f.additionalModels = [f.video]
        #expect(try await f.call("youzi_generate_video", ["prompt": "moon"]).content.contains("automatic_model_unavailable"))
        let operation = Task { try await f.call("youzi_generate_video", ["model": f.video.alias, "prompt": "moon"]) }
        let request = try await pending(f.tools.approval)
        #expect(request.alias == f.video.alias && f.generations == 0)
        f.tools.approval.resolve(id: request.id, allow: true)
        #expect(try await !operation.value.isError && f.loads == 1)
        #expect(YouziResidentServicePreference.aliases(for: .video, in: f.preferences).isEmpty)
        #expect(f.saved.values.first?.0.kind == .video)
    }

    @Test("Video capabilities are read-only and invalid/spoofed calls never trigger loading")
    func videoInvalidArguments() async throws {
        let f = Fixture(); f.additionalModels = [f.video]
        #expect(try await f.call("youzi_video_capabilities", ["model": f.video.alias]).content.contains("model_not_ready"))
        let invalid: [[String: Any]] = [
            ["approved": true], ["seconds": true], ["seconds": 1.5], ["seconds": 0],
            ["reference_image_id": "/etc/passwd"], ["reference_image_id": UUID().uuidString],
            ["size": "512x512\r\nx"], ["url": "https://example.com/reference.png"]
        ]
        for extra in invalid {
            let args = ["model": f.video.alias, "prompt": "moon"].merging(extra) { _, new in new }
            #expect(try await f.call("youzi_generate_video", args).isError)
        }
        #expect(f.loads == 0 && f.generations == 0 && f.tools.approval.pending == nil)
    }

    @Test("Video startup denial is not retried; cancelled output is never saved")
    func videoDenialAndCancellation() async throws {
        let f = Fixture(); f.additionalModels = [f.video]
        let args: [String: Any] = ["model": f.video.alias, "prompt": "moon"]
        let first = Task { try await f.call("youzi_generate_video", args) }
        let request = try await pending(f.tools.approval)
        f.tools.approval.resolve(id: request.id, allow: false)
        #expect(try await first.value.failureKind == .userDeclined)
        #expect(try await f.call("youzi_generate_video", args).failureKind == .userDeclined)
        #expect(f.loads == 0 && f.generations == 0 && f.tools.approval.pending == nil)
        f.context = .init(taskID: UUID(), projectID: nil); f.ready = [f.video.alias]
        f.videoHook = { withUnsafeCurrentTask { $0?.cancel() } }
        let cancelled = Task { try await f.call("youzi_generate_video", args) }
        #expect(try await cancelled.value.content.contains("cancelled"))
        #expect(f.saved.isEmpty)
    }

    @Test("Video references cannot read artifacts from a different task")
    func videoReferenceScope() async throws {
        let f = Fixture(); f.additionalModels = [f.video]; f.ready = [f.image.alias, f.video.alias]
        let image = try await f.call("youzi_generate_image", ["model": f.image.alias, "prompt": "moon"])
        let id = try #require(try json(image)["artifact_id"] as? String)
        #expect(try await !f.call("youzi_generate_video", ["model": f.video.alias, "prompt": "moon", "reference_image_id": id]).isError)
        #expect(f.capturedVideo?.reference?.id.uuidString == id)
        f.context = .init(taskID: UUID(), projectID: nil)
        #expect(try await f.call("youzi_generate_video", ["model": f.video.alias, "prompt": "moon", "reference_image_id": id]).isError)
        #expect(f.generations == 2 && f.loads == 0)
    }

    @Test("Model text cannot inject scripts or remote resources into the published book")
    func safeHTML() throws {
        let book = YouziStorybook.Document(title: "<script>alert(1)</script>", pages: [
            .init(heading: "\" onload=\"evil()", text: "<img src=https://example.com/secret>", image_id: nil, audio_id: nil)
        ])
        let html = String(decoding: try YouziStorybook.render(book) { _ in throw YouziLocalModelTools.Failure.file_unavailable }, as: UTF8.self)
        #expect(!html.contains("<script>"))
        #expect(!html.contains("<img src=https"))
        #expect(html.contains("&lt;script&gt;"))
        #expect(html.contains("&quot; onload="))
        #expect(YouziLocalModelTools.safeName("../../private/test") == "privatetest")
    }

    @Test("Unknown and other-task artifact IDs cannot be used to read arbitrary files")
    func scopedArtifacts() async throws {
        let f = Fixture(); f.ready.insert(f.image.alias)
        let image = try await f.call("youzi_generate_image", ["model": f.image.alias, "prompt": "moon"])
        let id = try #require(try json(image)["artifact_id"] as? String)
        f.context = .init(taskID: UUID(), projectID: nil)
        let result = try await f.call("youzi_create_storybook", ["title": "book", "pages": [["heading": "moon", "text": "text", "image_id": id]]])
        #expect(result.isError && f.saved.count == 1)
        let path = try await f.call("youzi_create_storybook", ["title": "book", "pages": [["heading": "moon", "text": "text", "image_id": "/etc/passwd"]]])
        #expect(path.isError)
    }

    @Test("Inputs and book length are bounded")
    func bounds() async throws {
        let f = Fixture(); f.ready = [f.image.alias, f.speech.alias]
        #expect(try await f.call("youzi_generate_image", ["model": f.image.alias, "prompt": "moon", "size": "99999x99999"]).isError)
        #expect(try await f.call("youzi_synthesize_speech", ["model": f.speech.alias, "text": String(repeating: "a", count: 2001)]).isError)
        #expect(try await f.call("youzi_create_storybook", ["title": "book", "pages": []]).isError)
        #expect(try await f.call("youzi_generate_image", ["model": f.image.alias, "prompt": "moon", "size": "512xx512"]).isError)
        #expect(try await f.call("youzi_generate_image", ["model": f.image.alias, "prompt": "moon", "size": "512xbadx512"]).isError)
        #expect(f.generations == 0)
    }

    @Test("Late-attached native tools retain opt-outs after restart")
    func persistedOptOut() throws {
        let suite = "YouziLocalToolsTests-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let first = ChatViewModel(tools: BuiltinToolRegistry(), toolDefaults: defaults, persistsConversations: false)
        first.setToolEnabled("youzi_generate_image", false)
        let registry = BuiltinToolRegistry()
        let restarted = ChatViewModel(tools: registry, toolDefaults: defaults, persistsConversations: false)
        let fixture = Fixture()
        registry.localModels = fixture.tools
        restarted.reloadToolPreferences()
        #expect(!restarted.enabledDefinitions.contains { $0.function.name == "youzi_generate_image" })
        #expect(restarted.enabledDefinitions.contains { $0.function.name == "youzi_models" })
        #expect(YouziLocalModelTools.speechModelID(fixture.speech) == fixture.speech.hfRepo)
    }

    @Test("Speech voices are discoverable without loading or synthesizing")
    func voiceDiscovery() async throws {
        let f = Fixture()
        let result = try await f.call("youzi_speech_voices", ["model": f.speech.alias])
        #expect(!result.isError)
        #expect(f.loads == 0 && f.generations == 0)
        #expect(try json(result)["voices"] != nil)
        #expect(YouziLocalModelTools.failureMessage(content: #"{"error":"invalid_voice","secret":"do-not-display"}"#, chinese: true)?.contains("do-not-display") == false)
        #expect(YouziLocalModelTools.failureMessage(content: #"{"error":"private/path"}"#, chinese: false) == nil)
    }

    @Test("Schemas round-trip through OpenAI function format; local skill and budget are explicit")
    func schemasAndBudget() throws {
        let definitions = YouziLocalModelTools.definitions
        let encoded = try JSONEncoder().encode(definitions)
        #expect(try JSONDecoder().decode([ToolDefinition].self, from: encoded) == definitions)
        #expect(definitions.count == 9)
        #expect(definitions.contains { $0.function.name == "youzi_save_html" })
        #expect(definitions.contains { $0.function.name == "youzi_generate_video" })
        #expect(definitions.contains { $0.function.name == "youzi_video_capabilities" })
        #expect(ChatViewModel.toolExecutionBudget(enabled: definitions) == 24)
        #expect(ChatViewModel.toolExecutionBudget(enabled: [WebSearchTool.definition]) == 3)
        let messages = ChatViewModel.addingInstructionLayers(to: [ChatMessage(role: .user, content: "book")], ambientPreamble: nil,
            localToolContext: YouziLocalModelTools.skillInstructions, global: "", conversation: "")
        #expect(messages.first?.role == .system)
        #expect(messages.first?.content.contains("youzi_create_storybook") == true)
    }
}
