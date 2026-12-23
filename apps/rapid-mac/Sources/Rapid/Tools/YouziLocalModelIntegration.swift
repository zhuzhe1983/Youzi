import Foundation

extension YouziLocalModelTools {
    /// Preserve alias-keyed settings while addressing older runtimes by HF ID.
    static func synthesizeLocally(text: String, entry: ModelEntry, voice: String?, port: Int,
                                  bearer: String?, client: AudioClient = AudioClient(), speed: Double? = nil) async throws -> SynthesizedAudio {
        let modelID = speechModelID(entry)
        let available = try await client.voices(model: modelID, port: port, bearer: bearer)
        let resolvedVoice: String?
        if let voice {
            // Language names (e.g. Chinese) are not speaker IDs. Never send an
            // invented speaker to the runtime or silently replace a requested one.
            guard let canonical = available.first(where: { $0.caseInsensitiveCompare(voice) == .orderedSame }) else {
                throw Failure.invalid_voice
            }
            resolvedVoice = canonical
        } else {
            resolvedVoice = client.generationDefaults.voice(for: entry.alias, available: available)
        }
        return try await client.synthesize(text: text, model: modelID, voice: resolvedVoice, speed: speed, port: port, bearer: bearer)
    }

    /// Weak captures avoid app → chat → tools → app cycles. Every call captures
    /// its task before awaits; changing the selected chat cannot redirect output.
    static func desktop(server: ServerManager, chat: ChatViewModel, product: YouziProductModel, downloads: DownloadManager,
                        contextOverride: Context? = nil, speechSpeed: Double? = nil) -> YouziLocalModelTools {
        YouziLocalModelTools(dependencies: Dependencies(
            catalog: { [weak server, weak downloads] in
                guard let server else { throw Failure.catalog_unavailable }
                let remote = server.remoteModelSettings.document.models.filter(\.enabled).map(\.entry)
                guard let binary = server.binaryPath else {
                    if remote.isEmpty { throw Failure.catalog_unavailable }
                    return remote
                }
                let media = await ModelCatalog.scenarioMediaEntries(binary: binary)
                if media == nil, remote.isEmpty { throw Failure.catalog_unavailable }
                let chat = await ModelCatalogCache.shared.entries(binary: binary, generation: downloads?.cacheGeneration ?? 0)
                return YouziScenarioModels.merge(chat: chat, media: (media ?? []) + remote)
            },
            snapshot: { [weak server] in
                await server?.refreshResidency()
                return server?.residency ?? .empty
            },
            load: { [weak server] entry in
                guard let server, server.servingAlias != nil else { return false }
                return await server.ensureServing(alias: entry.alias, hfPath: entry.hfRepo,
                    residencyEligible: true, requestIsMedia: true, mediaKind: entry.kind)
            },
            image: { [weak server] prompt, entry, options in
                guard let server, entry.isRemote || server.servingAlias != nil else { throw Failure.model_not_ready }
                let images = try await ImageClient().generate(prompt: prompt, model: entry.alias, size: options.size,
                    count: 1, seed: options.seed, steps: options.steps, guidance: options.guidance,
                    negativePrompt: options.negativePrompt, port: server.activePort, bearer: server.activeBearer)
                guard let image = images.first else { throw Failure.generation_failed }
                return image
            },
            speech: { [weak server] text, entry, voice in
                guard let server, entry.isRemote || server.servingAlias != nil else { throw Failure.model_not_ready }
                var client = AudioClient()
                if entry.isRemote { client.expectedRemoteConfiguration = server.remoteModelSettings.document.model(alias: entry.alias) }
                return try await synthesizeLocally(text: text, entry: entry, voice: voice,
                    port: server.activePort, bearer: server.activeBearer, client: client, speed: speechSpeed)
            },
            context: { [weak chat, weak product] in
                if let contextOverride { return contextOverride }
                guard let chat, let product,
                      let task = product.tasks.first(where: { $0.conversationID == chat.activeConversationID }) else { return nil }
                return Context(taskID: task.id, projectID: task.projectID, turnID: chat.messages.last(where: { $0.role == .user })?.id)
            },
            save: { [weak product] data, name, contentType, kind, context in
                guard let product, product.task(id: context.taskID) != nil,
                      let artifact = product.createArtifact(data: data, named: name, contentTypeIdentifier: contentType,
                        kind: kind, taskID: context.taskID, projectID: context.projectID, generation: context.generation) else { throw Failure.file_unavailable }
                return Saved(artifactID: artifact.id, fileID: artifact.fileID, name: artifact.title)
            },
            read: { [weak product] id, context in
                guard let product, let artifact = product.artifact(id: id), artifact.taskID == context.taskID,
                      let file = product.file(for: artifact), case .appManaged = file.location,
                      artifact.kind == .image || artifact.kind == .audio else { throw Failure.file_unavailable }
                return try product.withFileURL(id: file.id) { url in
                    let size = try url.resourceValues(forKeys: [.fileSizeKey, .isSymbolicLinkKey])
                    guard size.isSymbolicLink != true, let count = size.fileSize, count <= YouziStorybook.maxAssetBytes else { throw Failure.output_too_large }
                    let data = try Data(contentsOf: url, options: .mappedIfSafe)
                    return Asset(id: artifact.id, name: artifact.title, kind: artifact.kind,
                                 mime: artifact.kind == .image ? "image/png" : "audio/wav", data: data)
                }
            },
            video: { [weak server] input, entry in
                guard let server else { throw Failure.model_not_ready }
                let runner = try videoRunner(entry, server: server)
                return try await runner.generate(input, entry: entry)
            },
            videoCapabilities: { [weak server] entry in
                guard let server else { throw Failure.model_not_ready }
                let runner = try videoRunner(entry, server: server)
                return try await runner.describe(entry)
            },
            source: { [weak server] entry in
                guard let server else { throw Failure.model_not_ready }
                if entry.isRemote {
                    guard let config = server.remoteModelSettings.document.model(alias: entry.alias),
                          let address = YouziGenerationSource.safeServer(config.baseURL) else { throw Failure.source_changed }
                    return .init(location: .remote, modelAlias: entry.alias, modelName: config.displayName,
                                 modelID: config.modelID, server: address)
                }
                return .local(entry, port: server.activePort)
            },
            videoResult: { [weak server] input, entry in
                guard let server else { throw Failure.model_not_ready }
                return try await videoRunner(entry, server: server).generateResult(input, entry: entry)
            },
            voices: { [weak server] entry in
                guard let server else { throw Failure.model_not_ready }
                return try await AudioClient().voices(model: speechModelID(entry),
                    port: server.activePort, bearer: server.activeBearer)
            },
            htmlRequest: { [weak chat] in chat?.messages.last(where: { $0.role == .user })?.content ?? "" },
            reviewHTML: { [weak chat] goal, source, inspection in
                try await chat?.reviewHTML(goal: goal, source: source, inspection: inspection)
            }
        ))
    }
    static func videoRunner(_ entry: ModelEntry, server: ServerManager) throws -> YouziLocalVideoTool {
        var client = VideoClient(session: VideoClient.toolSession)
        if let endpoint = try server.remoteModelSettings.repository.endpoint(alias: entry.alias, slot: .video) {
            client.remoteEndpoint = endpoint
            return YouziLocalVideoTool(client: client, session: { [weak server] in
                guard let server,
                      let current = try? server.remoteModelSettings.repository.endpoint(alias: entry.alias, slot: .video),
                      current.configuration == endpoint.configuration, current.apiKey == endpoint.apiKey else { return nil }
                // The client owns the captured remote endpoint. No local port
                // or key is used, and a provider change invalidates this job.
                return .init(epoch: 0, port: 0, bearer: "")
            }, reportedModel: endpoint.modelID)
        }
        return YouziLocalVideoTool(client: client, session: { [weak server] in
            guard let server, server.servingAlias != nil, let bearer = server.activeBearer else { return nil }
            return .init(epoch: server.activeSessionGeneration, port: server.activePort, bearer: bearer)
        })
    }

}
