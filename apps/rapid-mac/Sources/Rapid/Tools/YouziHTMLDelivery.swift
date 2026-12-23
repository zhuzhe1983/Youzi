import Foundation

/// Stages a candidate in memory. Only a checked page or an explicit
/// source-only request can reach the existing task artifact writer.
@MainActor
final class YouziHTMLDelivery {
    typealias Tools = YouziLocalModelTools
    private var turn: Tools.Context?
    private var failures = 0
    private var previousIssue: YouziHTMLIssue?
    private var previousCandidate: String?
    private var draft: (name: String, source: String)?
    private var priorConcern: YouziHTMLIssue?

    /// Same constraint as the upstream chat patch tool, narrowed to one
    /// in-memory draft. No filesystem paths or arbitrary previous files.
    func repair(_ args: [String: Any], id: String, context: Tools.Context, dependencies: Tools.Dependencies,
                preferences: UserDefaults) async throws -> ToolCallResult {
        try Task.checkCancellation()
        guard turn == context, failures == 1, let draft,
              !YouziHTMLIntent(dependencies.htmlRequest()).sourceOnly,
              preferences.object(forKey: YouziHTMLIntent.enabledKey) as? Bool != false
        else { throw Tools.Failure.invalid_arguments }
        guard Set(args.keys).isSubset(of: ["filename", "edits"]),
              args["filename"] == nil || args["filename"] as? String == draft.name,
              let edits = args["edits"] as? [[String: String]],
              let page = Self.applying(edits, to: draft.source) else {
            return reject(.failed(.patch), id: id, candidate: YouziHTMLDocument.digest(Data(draft.source.utf8)))
        }
        return try await submit(page, filename: draft.name, id: id, context: context,
                                dependencies: dependencies, preferences: preferences)
    }

    static func applying(_ edits: [[String: String]], to source: String) -> String? {
        guard (1...12).contains(edits.count) else { return nil }
        var data = Data(source.utf8)
        var changes: [(Range<Int>, Data)] = []
        for edit in edits {
            guard edit.count == 2, let old = edit["old_text"], let new = edit["new_text"],
                  !old.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  old != new, !new.contains("\0") else { return nil }
            let needle = Data(old.utf8)
            guard let range = data.range(of: needle), range == data.range(of: needle, options: .backwards),
                  !changes.contains(where: { $0.0.overlaps(range) }) else { return nil }
            changes.append((range, Data(new.utf8)))
        }
        for (range, bytes) in changes.sorted(by: { $0.0.lowerBound > $1.0.lowerBound }) {
            data.replaceSubrange(range, with: bytes)
        }
        guard data.count <= Tools.maxHTMLBytes, let result = String(data: data, encoding: .utf8),
              !result.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return result
    }

    func submit(_ source: String, filename: String, id: String, context: Tools.Context,
                dependencies: Tools.Dependencies, preferences: UserDefaults) async throws -> ToolCallResult {
        try Task.checkCancellation()
        if context != turn {
            turn = context
            resetAttempts()
        }
        let goal = dependencies.htmlRequest()
        let intent = YouziHTMLIntent(goal)
        let enabled = preferences.object(forKey: YouziHTMLIntent.enabledKey) as? Bool ?? true
        let candidate = YouziHTMLDocument.digest(Data(source.utf8))
        if intent.sourceOnly || !enabled {
            return try save(source, filename: filename, id: id, context: context, dependencies: dependencies,
                            inspection: .init(review: .init(status: .sourceOnly)))
        }
        guard failures < YouziHTMLReview.maxAttempts else {
            return reject(.failed(previousIssue ?? .unavailable), id: id, candidate: candidate)
        }
        if previousCandidate == candidate, let previousIssue {
            return reject(.failed(previousIssue), id: id, candidate: candidate, repeated: true)
        }
        draft = (filename, source)
        let page: String
        var inspection: YouziHTMLInspection
        do {
            page = try YouziHTMLDocument.prepare(source)
            inspection = try await dependencies.inspectHTML(page, intent)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return reject(.failed(error as? YouziHTMLIssue ?? .unavailable), id: id, candidate: candidate)
        }
        try Task.checkCancellation()
        guard dependencies.context() == context else { throw Tools.Failure.task_unavailable }
        guard inspection.review.status == .checked else {
            return reject(inspection, id: id, candidate: candidate)
        }
        // A local review can request one revision. It cannot
        // overrule a browser failure or create an unbounded subjective loop.
        if let feedback = try await dependencies.reviewHTML(goal, source, inspection) {
            try Task.checkCancellation()
            guard dependencies.context() == context else { throw Tools.Failure.task_unavailable }
            if let concern = feedback.verdict.concern {
                inspection.review.visual = .concern
                inspection.review.issue = concern
                if priorConcern == nil && failures + 1 < YouziHTMLReview.maxAttempts {
                    priorConcern = concern
                    inspection.review.status = .repair
                    return reject(inspection, id: id, candidate: candidate)
                }
            } else {
                inspection.review.visual = feedback.sawFrames ? .reviewed : .codeReviewed
            }
        } else if let priorConcern {
            inspection.review.visual = .unconfirmed
            inspection.review.issue = priorConcern
        }
        return try save(page, filename: filename, id: id, context: context, dependencies: dependencies,
                        inspection: inspection)
    }

    private func resetAttempts() {
        failures = 0
        previousIssue = nil
        previousCandidate = nil
        draft = nil
        priorConcern = nil
    }

    private func reject(_ inspection: YouziHTMLInspection, id: String, candidate: String,
                        repeated: Bool = false) -> ToolCallResult {
        var inspection = inspection
        failures = min(failures + 1, YouziHTMLReview.maxAttempts)
        previousCandidate = candidate
        previousIssue = inspection.review.issue
        inspection.review.attempt = failures
        let retry = inspection.review.canRepair
        let hint = repeated ? "The candidate is unchanged. " : ""
        return receipt([
            "saved": false, "error": "html_check_failed", "retry": retry,
            "action": retry ? hint + "Fix the issue and call youzi_save_html now. Prefer exact edits when offered."
                : "Stop. Report what could not be verified. No file was saved."
        ], id: id, inspection: inspection, failed: true)
    }

    private func save(_ source: String, filename: String, id: String, context: Tools.Context,
                      dependencies: Tools.Dependencies, inspection: YouziHTMLInspection) throws -> ToolCallResult {
        try Task.checkCancellation()
        guard dependencies.context() == context else { throw Tools.Failure.task_unavailable }
        let bytes = Data(source.utf8)
        let saved = try dependencies.save(bytes, filename, "public.html", .document, context)
        var inspection = inspection
        inspection.review.attempt = failures + 1
        inspection.review.digest = YouziHTMLDocument.digest(bytes)
        resetAttempts()
        return receipt(["saved": true, "artifact_id": saved.artifactID.uuidString,
                        "file_id": saved.fileID.uuidString, "filename": saved.name,
                        "location": "My Files / current task"], id: id, inspection: inspection, failed: false)
    }

    private func receipt(_ fields: [String: Any], id: String, inspection: YouziHTMLInspection,
                         failed: Bool) -> ToolCallResult {
        var object = fields
        object["verification"] = inspection.review.object
        let json = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        return ToolCallResult(toolCallID: id, content: String(decoding: json ?? Data(), as: UTF8.self),
                              isError: failed, failureKind: failed ? .toolFailed : nil, htmlInspection: inspection)
    }
}
