import AppKit
import WebKit

/// A disposable run of the same sandbox used by the chat preview. A single
/// deadline includes rule compilation, JS, painting and all input probes.
@MainActor
final class YouziHTMLBrowser {
    private let controller: ArtifactPreviewController
    private let host: NSWindow
    private var completion: CheckedContinuation<YouziHTMLInspection, Never>?
    private var worker: Task<Void, Never>?
    private var watchdog: Task<Void, Never>?

    static func inspect(_ source: String, intent: YouziHTMLIntent,
                        timeout: Duration = .seconds(9)) async throws -> YouziHTMLInspection {
        try Task.checkCancellation()
        let session = YouziHTMLBrowser(source)
        let result = await session.inspect(intent, timeout: timeout)
        try Task.checkCancellation()
        return result
    }

    private init(_ source: String) {
        controller = ArtifactPreviewController(source: source, checking: true)
        host = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 960, height: 600),
                        styleMask: .borderless, backing: .buffered, defer: false)
        host.isReleasedWhenClosed = false
        controller.hostView.frame = host.contentView!.bounds
        host.contentView?.addSubview(controller.hostView)
        host.orderOut(nil)
    }

    private func inspect(_ intent: YouziHTMLIntent, timeout: Duration) async -> YouziHTMLInspection {
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                completion = continuation
                watchdog = Task { [weak self] in
                    try? await Task.sleep(for: timeout)
                    if !Task.isCancelled { self?.finish(.failed(.timeout)) }
                }
                worker = Task { [weak self] in
                    guard let self else { return }
                    do {
                        let result = try await run(intent)
                        finish(result)
                    } catch let issue as YouziHTMLIssue {
                        finish(.failed(issue))
                    } catch {
                        finish(.failed(.unavailable))
                    }
                }
            }
        } onCancel: {
            Task { @MainActor in self.finish(.failed(.unavailable)) }
        }
    }

    private func finish(_ result: YouziHTMLInspection) {
        guard let completion else { return }
        self.completion = nil
        watchdog?.cancel()
        worker?.cancel()
        worker = nil
        controller.teardown()
        host.close()
        completion.resume(returning: result)
    }

    private func run(_ intent: YouziHTMLIntent) async throws -> YouziHTMLInspection {
        try Task.checkCancellation()
        controller.start()
        while controller.state == .loading {
            try await Task.sleep(for: .milliseconds(25))
        }
        guard controller.state == .ready, let view = controller.webView else { throw YouziHTMLIssue.unavailable }
        try await Task.sleep(for: .milliseconds(230))
        let initial = try await read(view)
        if let issue = initial.issue { return .init(review: .failure(issue, line: initial.line)) }
        try await advance(view, duration: .milliseconds(70))
        let first = try await frame(view)
        try await advance(view, duration: .milliseconds(390))
        var second = try await frame(view)
        if intent.requiresMotion && second.changes(from: first) < 6 {
            // Allow for slower initialisation or a short opening hold.
            try await advance(view, duration: .milliseconds(520))
            second = try await frame(view)
        }
        let sample = try await read(view)
        if let issue = sample.issue { return .init(review: .failure(issue, line: sample.line)) }
        if intent.requiresCanvas {
            guard sample.canvas, let paint = try await view.evaluateJavaScript("window.__youziPaint()") as? String,
                  paint == "painted" || paint == "webgl" else { throw YouziHTMLIssue.canvas }
            if intent.requiresThree {
                let found = try await view.evaluateJavaScript("typeof THREE === 'object' && typeof THREE.WebGLRenderer === 'function'")
                guard found as? Bool == true, paint == "webgl" else { throw YouziHTMLIssue.three }
            }
        }
        var review = YouziHTMLReview(status: .checked)
        review.motion = second.changes(from: first) >= 6
        if review.motion { review.motionBoundsPercent = second.boundsOfChanges(from: first) }
        if !second.hasContent { review = .failure(.blank) }
        else if intent.requiresMotion && !review.motion { review = .failure(.motion) }
        else if sample.button || sample.canvas || intent.requiresInteraction || intent.tryKeyboard {
            review.responses = try await responses(in: view, sample: sample, intent: intent)
            review.missingInputs = intent.requestedInputs.filter { !review.responses.contains($0) }
            if intent.requiresInteraction && (review.responses.isEmpty || !review.missingInputs.isEmpty) {
                review.status = .repair
                review.issue = .interaction
            }
        }
        let final = try await read(view)
        if let issue = final.issue { review = .failure(issue, line: final.line) }
        return .init(review: review, thumbnail: first.hasContent ? first.jpeg : second.jpeg,
                     laterFrame: review.motion ? second.jpeg : nil)
    }

    private func advance(_ view: WKWebView, duration: Duration) async throws {
        let end = ContinuousClock.now + duration
        repeat {
            try Task.checkCancellation()
            do { _ = try await view.evaluateJavaScript("window.__youziFrame()") }
            catch { throw YouziHTMLIssue.javascript }
            try await Task.sleep(for: .milliseconds(20))
        } while .now < end
    }

    private func read(_ view: WKWebView) async throws -> YouziHTMLProbe.Sample {
        try Task.checkCancellation()
        let value = try await view.evaluateJavaScript("window.samplePage()", contentWorld: .defaultClient)
        guard let string = value as? String, string.utf8.count < 512 else { throw YouziHTMLIssue.unavailable }
        let sample = try JSONDecoder().decode(YouziHTMLProbe.Sample.self, from: Data(string.utf8))
        if sample.issue == nil, try await view.evaluateJavaScript("window.__youziLoggedError") as? Bool == true {
            throw YouziHTMLIssue.javascript
        }
        return sample
    }

    private func responses(in view: WKWebView, sample: YouziHTMLProbe.Sample,
                           intent: YouziHTMLIntent) async throws -> [YouziHTMLReview.Input] {
        var inputs = intent.requestedInputs
        var verified: [YouziHTMLReview.Input] = []
        if inputs.isEmpty {
            if intent.tryKeyboard { inputs.append(.keyboard) }
            if sample.button { inputs.append(.click) }
            if sample.canvas { inputs += [.drag, .wheel] }
            if intent.requiresInteraction && !intent.tryKeyboard { inputs.append(.keyboard) }
        }
        _ = try await view.evaluateJavaScript("window.__youziFrame(true)")
        try await Task.sleep(for: .milliseconds(85))
        // Sample past the slow start of ordinary CSS transitions. Both
        // samples use the same virtual interval, with no extra wall time.
        let inputInterval = 120
        func step(_ milliseconds: Int = 0) async throws -> Frame {
            try Task.checkCancellation()
            _ = try await view.evaluateJavaScript("window.__youziFrame(false,\(milliseconds))")
            try await Task.sleep(for: .milliseconds(65))
            return try await frame(view)
        }
        for (index, input) in inputs.enumerated() {
            // Let easing from the previous gesture settle before measuring
            // drift again. These are time samples in the disposable view.
            if index > 0 {
                _ = try await view.evaluateJavaScript("for(let n=0;n<8;n++)window.__youziFrame(false,60);true")
            }
            let before = try await step()
            let advancing = try await step(inputInterval)
            let control = try await step()
            let drift = control.changes(from: advancing)
            let acted = try await view.evaluateJavaScript("window.probeInput('\(input.rawValue)')", contentWorld: .defaultClient)
            let labelChanged = acted as? String == "label"
            guard acted as? Bool == true || labelChanged else { continue }
            let immediate = try await step()
            let change = immediate.changes(from: control)
            // Free-running timers and animation loops that advance a fixed
            // increment per draw must not by themselves count as a response.
            var responded = change > max(4, 3 * drift) || (labelChanged && change > 0)
            if !responded {
                // A smoothly interpolated camera does not move at dt=0.
                // Compare equal time steps with and without the input.
                let after = try await step(inputInterval)
                let natural = advancing.changes(from: before)
                responded = after.changes(from: immediate) > max(4, 3 * max(drift, natural))
            }
            if responded {
                verified.append(input)
                if intent.requestedInputs.isEmpty { break }
            }
        }
        return verified
    }

    private func frame(_ view: WKWebView) async throws -> Frame {
        try Task.checkCancellation()
        let config = WKSnapshotConfiguration()
        config.snapshotWidth = 640
        let snapshot = try await view.takeSnapshot(configuration: config)
        guard let image = snapshot.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            throw YouziHTMLIssue.unavailable
        }
        return try Frame(image)
    }

    /// Downsample actual viewport pixels, including canvas/SVG and CSS. Keep
    /// only a small JPEG in the transcript, never the page or its raw bitmap.
    struct Frame {
        let pixels: [UInt8]
        let jpeg: Data?

        init(_ image: CGImage) throws {
            func scaled(_ width: Int, _ height: Int) throws -> CGContext {
                guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                    bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { throw YouziHTMLIssue.unavailable }
                context.interpolationQuality = .medium
                context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
                return context
            }
            let sample = try scaled(320, 200)
            guard let data = sample.data, let thumb = try scaled(640, 400).makeImage() else { throw YouziHTMLIssue.unavailable }
            pixels = Array(UnsafeBufferPointer(start: data.assumingMemoryBound(to: UInt8.self), count: 320 * 200 * 4))
            let bytes = NSBitmapImageRep(cgImage: thumb).representation(using: .jpeg, properties: [.compressionFactor: 0.74])
            jpeg = bytes.flatMap { $0.count <= 128_000 ? $0 : nil }
        }

        var hasContent: Bool {
            var distinct = 0
            for i in stride(from: 0, to: pixels.count, by: 4) {
                if abs(Int(pixels[i]) - Int(pixels[0])) + abs(Int(pixels[i+1]) - Int(pixels[1]))
                    + abs(Int(pixels[i+2]) - Int(pixels[2])) > 30 {
                    distinct += 1
                    if distinct >= 4 { return true }
                }
            }
            return false
        }

        private func changedIndices(from other: Self, _ visit: (Int) -> Void) {
            for i in stride(from: 0, to: pixels.count, by: 4) {
                if abs(Int(pixels[i]) - Int(other.pixels[i])) + abs(Int(pixels[i+1]) - Int(other.pixels[i+1]))
                    + abs(Int(pixels[i+2]) - Int(other.pixels[i+2])) > 36 { visit(i / 4) }
            }
        }

        func changes(from other: Self) -> Int {
            var count = 0
            changedIndices(from: other) { _ in count += 1 }
            return count
        }

        func boundsOfChanges(from other: Self) -> [Int] {
            var left = 320, right = 0, top = 200, bottom = 0
            changedIndices(from: other) { p in
                left = min(left, p % 320)
                right = max(right, p % 320)
                top = min(top, p / 320)
                bottom = max(bottom, p / 320)
            }
            return [max(1, (right - left + 1) * 100 / 320), max(1, (bottom - top + 1) * 100 / 200)]
        }
    }
}
