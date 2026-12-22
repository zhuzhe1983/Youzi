import Foundation
import Darwin

/// Probe Youzi's configured port or walk the automatic candidates. A foreign
/// listener must never share a port with the sidecar. An HTTP connection
/// opened during model startup could otherwise stay connected to that listener
/// even after the sidecar binds to loopback.
enum PortAllocator {
    /// 10-port window. 7659-7668 is R M L X on a phone keypad — a
    /// port almost nothing else wants, unlike 8000 which every
    /// gateway and FastAPI dev server claims. 8000…8009 is kept as
    /// a legacy fallback after the 7659 window so existing
    /// `http://127.0.0.1:8000` clients keep working without a rebind.
    static let defaultCandidatePorts: [Int] = Array(7659...7668)
    static let legacyFallbackPorts: [Int] = Array(8000...8009)

    /// Youzi tries 8000...8009 unless a preference or RAPID_DESKTOP_PORT
    /// pins the service to one port.
    ///
    /// #455 — test-harness isolation only. When several dogfood-isolated
    /// copies of the .app run in parallel on one host they otherwise all
    /// fall back to the same 8000-8009 window, and ``PortSweep``'s
    /// bundle-id-agnostic ``isRapidOwnedCommand`` predicate lets one copy
    /// reap another's sidecar at :8001/:8002 (a respawn war). A per-copy
    /// ``RAPID_DESKTOP_PORT`` pins each to its own port so the harness is
    /// hermetic without ``pkill`` round-trips. Unset env → byte-identical
    /// production behaviour. ``RAPID_PORT`` is deliberately NOT honoured
    /// — it collides with rapid-mlx's own ``--port`` CLI semantics;
    /// ``RAPID_DESKTOP_PORT`` is the disambiguated name.
    static var candidatePorts: [Int] {
        ModelServicePreference.candidatePorts(environment: ProcessInfo.processInfo.environment)
    }

    /// UserDefaults key for the GUI-persisted port. Nil means
    /// "use the default window" (fresh install, or user cleared it).
    static let storedPortKey = "rapid.desktop.port"

    static func storedPort() -> Int? {
        // GUI stores as string via AppStorage; legacy/env may have stored int.
        if let s = UserDefaults.standard.string(forKey: storedPortKey),
           let p = Int(s.trimmingCharacters(in: .whitespaces)),
           (1...65_535).contains(p) { return p }
        let v = UserDefaults.standard.integer(forKey: storedPortKey)
        guard v != 0, (1...65_535).contains(v) else { return nil }
        return v
    }

    /// Test seam — resolve the candidate window from an injected
    /// environment dictionary. Production goes through the
    /// ``candidatePorts`` computed property with the live process
    /// environment. Priority: env var > GUI-stored port > default
    /// window (7659…7668 plus 8000…8009 legacy fallback). A bad value
    /// is ignored rather than crashing the spawn.
    static func resolveCandidatePorts(environment: [String: String]) -> [Int] {
        if let raw = environment["RAPID_DESKTOP_PORT"],
           let port = Int(raw.trimmingCharacters(in: .whitespaces)),
           (1...65_535).contains(port) {
             return [port]
        }
        if let s = storedPort() {
            return [s]
        }
        return defaultCandidatePorts + legacyFallbackPorts
    }

    /// Returns the first port in ``candidatePorts`` that ``rapid-mlx``
    /// can bind to, or ``nil`` if every candidate is held by a
    /// foreign process.
    static func allocate(candidates: [Int] = candidatePorts, host: String = "127.0.0.1") -> Int? {
        for candidate in candidates {
            // Sweep rapid-owned orphans on THIS candidate before
            // probing. A foreign process is left untouched (the
            // ownership-verified sweep is the load-bearing guard
            // against killing user dev servers) — the bind probe
            // below will then fail and we'll walk to the next.
            PortSweep.sweep(port: candidate)
            if canBind(port: candidate, host: host) {
                return candidate
            }
        }
        return nil
    }

    /// Settings and recommendations must never run the orphan sweep in allocate().
    static func availableForService(_ port: Int) -> Bool {
        canBind(port: port, host: "127.0.0.1")
    }

    /// Prefer a nearby number, then the familiar desktop ranges. Exclude every
    /// failed candidate even if a listener exits between the two checks.
    static func recommendation(
        excluding failed: [Int], isAvailable: (Int) -> Bool = availableForService
    ) -> Int? {
        let range = ModelServicePreference.portRange
        let last = failed.max() ?? 0
        let nearby = range.contains(last) ? (1...10).map { last + $0 } : []
        var seen = Set(failed)
        for port in nearby + legacyFallbackPorts + defaultCandidatePorts
        where range.contains(port) && seen.insert(port).inserted {
            if isAvailable(port) { return port }
        }
        return nil
    }

    /// On Darwin SO_REUSEADDR lets a loopback bind succeed alongside an
    /// existing wildcard listener. During a cold start the desktop can then
    /// keep polling that other service over a persistent HTTP connection.
    static func canBind(port: Int, host: String) -> Bool {
        guard (1...65_535).contains(port) else { return false }
        let address = inet_addr(host)
        guard address != INADDR_NONE else { return false }
        let result = probeBind(port: port, address: address, reuse: false)
        guard result == EADDRINUSE else { return result == 0 }

        // TIME_WAIT after a quick restart also blocks an exclusive bind.
        // With reuse enabled test both exact addresses independently. A live
        // listener on either one still blocks its own address.
        return probeBind(port: port, address: address, reuse: true) == 0
            && (address == INADDR_ANY || probeBind(port: port, address: INADDR_ANY, reuse: true) == 0)
    }

    /// Bind only. These probes never call listen, connect or pass their file
    /// descriptors to the server. The service itself stays on 127.0.0.1.
    private static func probeBind(port: Int, address: in_addr_t, reuse: Bool) -> Int32 {
        let sock = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP)
        guard sock >= 0 else { return errno }
        defer { close(sock) }
        if reuse {
            var yes: Int32 = 1
            guard setsockopt(sock, SOL_SOCKET, SO_REUSEADDR, &yes,
                             socklen_t(MemoryLayout<Int32>.size)) == 0 else { return errno }
        }

        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = UInt16(port).bigEndian
        addr.sin_addr.s_addr = address
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        return withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.bind(sock, sockPtr, socklen_t(MemoryLayout<sockaddr_in>.size)) == 0 ? 0 : errno
            }
        }
    }
}
