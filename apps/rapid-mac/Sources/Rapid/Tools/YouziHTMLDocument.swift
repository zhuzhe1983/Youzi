import CryptoKit
import Foundation

/// A source-only request keeps its exact bytes. For runnable pages a small
/// set of *literal*, versioned imports can be fulfilled without a network.
enum YouziHTMLDocument {
    static let threeDigest = "9274bbcec8d96168626c732b5d31c775aa8cfb7eaa0599bec0c175908a2c1ce2"
    static let imports: Set<String> = [
        "three.min.js", "./three.min.js",
        "https://cdnjs.cloudflare.com/ajax/libs/three.js/r128/three.min.js",
        "https://cdn.jsdelivr.net/npm/three@0.128.0/build/three.min.js",
        "https://unpkg.com/three@0.128.0/build/three.min.js",
    ]

    static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    static func embeddedThree() -> String? {
        let script: URL?
        let notice: URL?
        if Bundle.main.bundleURL.pathExtension == "app" {
            script = Bundle.main.url(forResource: "three.min", withExtension: "js")
            notice = Bundle.main.url(forResource: "three-LICENSE", withExtension: "txt", subdirectory: "Licenses")
        } else {
            let folder = URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent().deletingLastPathComponent()
                .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Vendor/three")
            script = folder.appendingPathComponent("three.min.js")
            notice = folder.appendingPathComponent("LICENSE")
        }
        guard let script, let notice, let bytes = try? Data(contentsOf: script),
              digest(bytes) == threeDigest,
              let license = try? String(contentsOf: notice, encoding: .utf8),
              license.contains("Permission is hereby granted"), !license.contains("*/"),
              !license.localizedCaseInsensitiveContains("</script") else { return nil }
        // Keep the replacement on one line so browser error locations still
        // point at the source the model supplied. r128 is a single IIFE.
        let library = String(decoding: bytes, as: UTF8.self)
        return ("/*\(license)*/" + library).replacingOccurrences(of: "\n", with: " ")
    }

    /// Do not infer a compatible version, rewrite dynamic JS, or fetch URLs.
    /// The tool accepts one plain script import. Everything else is left for
    /// the offline browser to check, including scripts with integrity/async.
    static func prepare(_ source: String) throws -> String {
        guard source.contains("three.min.js") else { return source }
        let tags = try NSRegularExpression(pattern:
            #"(?is)<!--.*?-->|<(textarea|title|style|script)\b[^>]*>.*?</\1\s*>"#)
        let plain = try NSRegularExpression(pattern:
            #"(?is)^<script\s+src\s*=\s*(["'])([^"']+)\1\s*>\s*</script\s*>$"#)
        let range = NSRange(source.startIndex..., in: source)
        var replace: Range<String.Index>?
        for tag in tags.matches(in: source, range: range) {
            guard let match = plain.firstMatch(in: source, options: .withTransparentBounds, range: tag.range),
                  let path = Range(match.range(at: 2), in: source), imports.contains(String(source[path])) else { continue }
            guard replace == nil else { throw YouziHTMLIssue.dependency }
            replace = Range(tag.range, in: source)
        }
        guard let replace else { return source }
        guard let library = embeddedThree() else { throw YouziHTMLIssue.libraryUnavailable }
        var result = source
        result.replaceSubrange(replace, with: "<script>\(library)</script>")
        return result
    }
}
