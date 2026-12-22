import Foundation
import Testing
import Darwin
@testable import Rapid

/// Contract for ``PortAllocator`` — the v0.5.6 fix for "rapid-mlx
/// crashed mid-chat because vite/jupyter holds :8000."
///
/// Exercise Darwin's real bind and listen behavior away from the live
/// model service. The allocator must work with orphan cleanup disabled.
@Suite("PortAllocator — v0.5.6 fallback contract")
struct PortAllocatorTests {

    /// A port of zero lets the kernel choose an unused port.
    private func listener(
        port: Int = 0, host: String = "127.0.0.1", reuseAddress: Bool = true
    ) throws -> (fd: Int32, port: Int) {
        var hints = addrinfo()
        hints.ai_flags = AI_NUMERICHOST | AI_NUMERICSERV
        hints.ai_socktype = SOCK_STREAM
        var result: UnsafeMutablePointer<addrinfo>?
        try #require(getaddrinfo(host, String(port), &hints, &result) == 0)
        let info = try #require(result)
        defer { freeaddrinfo(info) }
        let address = info.pointee
        let sock = socket(address.ai_family, SOCK_STREAM, IPPROTO_TCP)
        try #require(sock >= 0)
        do {
            var reuse: Int32 = reuseAddress ? 1 : 0
            let optionSize = socklen_t(MemoryLayout<Int32>.size)
            try #require(setsockopt(sock, SOL_SOCKET, SO_REUSEADDR, &reuse, optionSize) == 0)
            if address.ai_family == AF_INET6 {
                var only: Int32 = 0
                try #require(setsockopt(sock, IPPROTO_IPV6, IPV6_V6ONLY, &only, optionSize) == 0)
            }
            try #require(Darwin.bind(sock, address.ai_addr, address.ai_addrlen) == 0)
            try #require(Darwin.listen(sock, 1) == 0)
            var length = address.ai_addrlen
            try #require(getsockname(sock, address.ai_addr, &length) == 0)
            let port = address.ai_family == AF_INET6
                ? address.ai_addr.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { $0.pointee.sin6_port }
                : address.ai_addr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_port }
            return (sock, Int(UInt16(bigEndian: port)))
        } catch {
            close(sock)
            throw error
        }
    }

    private func pin(port: Int) -> (() -> Void)? {
        guard let socket = try? listener(port: port) else { return nil }
        return { close(socket.fd) }
    }

    @Test("Empty candidate list returns nil")
    func emptyCandidatesReturnsNil() {
        #expect(PortAllocator.allocate(candidates: [], host: "127.0.0.1") == nil)
    }

    @Test("First free port wins")
    func firstFreeWins() throws {
        // 60000 should be available on any sane CI host — pick a
        // fresh window so a prior failed test's leaked socket
        // doesn't poison us.
        let result = PortAllocator.allocate(
            candidates: [60_001, 60_002, 60_003],
            host: "127.0.0.1"
        )
        #expect(result == 60_001)
    }

    @Test("Foreign-held port is skipped, next port wins")
    func foreignHeldSkips() throws {
        // Pin :60010 with our own LISTEN socket. Since it's not a
        // rapid-mlx process, ``PortSweep`` won't kill it, and the
        // allocator's bind-probe will fail → walks to :60011.
        guard let release = pin(port: 60_010) else {
            Issue.record("Could not pin :60010 to set up the test")
            return
        }
        defer { release() }
        let result = PortAllocator.allocate(
            candidates: [60_010, 60_011, 60_012],
            host: "127.0.0.1"
        )
        #expect(result == 60_011)
    }

    @Test("All candidates busy returns nil")
    func allBusyReturnsNil() throws {
        guard let r1 = pin(port: 60_020),
              let r2 = pin(port: 60_021)
        else {
            Issue.record("Could not pin :60020/60021 to set up the test")
            return
        }
        defer { r1(); r2() }
        let result = PortAllocator.allocate(
            candidates: [60_020, 60_021],
            host: "127.0.0.1"
        )
        #expect(result == nil)
    }

    @Test("Loopback detects IPv4 and dual-stack listeners, with or without reuse",
          arguments: ["127.0.0.1", "0.0.0.0", "::"], [false, true])
    func listenerBlocksLoopback(host: String, reuseAddress: Bool) throws {
        let other = try listener(host: host, reuseAddress: reuseAddress)
        defer { close(other.fd) }
        #expect(!PortAllocator.availableForService(other.port))
        #expect(PortAllocator.recommendation(excluding: [other.port]) != other.port)
    }

    @Test("A wildcard listener blocks a pinned loopback port and automatic allocation skips it")
    func wildcardListenerConflictsWithLoopback() throws {
        let other = try listener(host: "0.0.0.0")
        defer { close(other.fd) }
        let spare = try listener()
        close(spare.fd)
        let host = "127.0.0.1"
        #expect(!PortAllocator.canBind(port: other.port, host: host))
        #expect(PortAllocator.allocate(candidates: [other.port], host: host) == nil)
        #expect(PortAllocator.allocate(candidates: [other.port, spare.port], host: host) == spare.port)
        #expect(fcntl(other.fd, F_GETFD) != -1)
    }

    @Test("A stopped service can immediately reuse its port while the old connection drains")
    func restartDuringTimeWait() throws {
        let host = "127.0.0.1"
        let port: Int
        do {
            let server = try listener()
            defer { close(server.fd) }
            port = server.port
            let client = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP)
            try #require(client >= 0)
            defer { close(client) }
            var addr = sockaddr_in()
            addr.sin_family = sa_family_t(AF_INET)
            addr.sin_port = UInt16(port).bigEndian
            addr.sin_addr.s_addr = inet_addr(host)
            addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            let result = withUnsafePointer(to: &addr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    connect(client, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
            try #require(result == 0)
            let peer = accept(server.fd, nil, nil)
            try #require(peer >= 0)
            // Close the server end first so its port enters TIME_WAIT.
            close(peer)
        }
        #expect(PortAllocator.canBind(port: port, host: host))
    }

    @Test("The editor detects a wildcard listener and rechecks a recommendation taken before the click")
    func checkAndSaveLiveRecommendation() throws {
        let name = "YouziPortEditor.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let other = try listener(host: "0.0.0.0")
        defer { close(other.fd) }
        defaults.set(other.port, forKey: ModelServicePreference.portKey)
        var draft = ModelServicePortDraft(defaults: defaults, environment: [:])
        draft.check(ownedPort: nil)
        guard case .conflict(let blocked, let suggested?) = draft.status else {
            Issue.record("Missing recommendation for a live wildcard listener")
            return
        }
        #expect(blocked == other.port)
        #expect(suggested != other.port)
        let newcomer = try listener(port: suggested)
        defer { close(newcomer.fd) }
        let accepted = draft.save(recommendation: suggested, ownedPort: nil)
        #expect(!accepted)
        #expect(ModelServicePreference.port(in: defaults) == other.port)
        #expect(draft.text == String(other.port))
        guard case .conflict(_, let replacement?) = draft.status else {
            Issue.record("The next available port should be offered")
            return
        }
        #expect(replacement != suggested)
        #expect(PortAllocator.availableForService(replacement))
        let saved = draft.save(recommendation: replacement, ownedPort: nil)
        #expect(saved)
        #expect(ModelServicePreference.port(in: defaults) == replacement)
        #expect(fcntl(other.fd, F_GETFD) != -1)
        #expect(fcntl(newcomer.fd, F_GETFD) != -1)
    }

    @MainActor
    @Test("A pinned-port failure reaches the affected chat and expires on the next state change")
    func pinnedPortFailureReachesChat() throws {
        let alias = "qwen4-35b"
        let server = ServerManager(testingState: .starting(alias: alias))
        server.reportUnavailablePorts(alias: alias, candidates: [8000], chinese: true, environment: [:]) { $0 == 8003 }
        let message = try #require(server.portFailureMessage(for: alias))
        #expect(message.contains("8000"))
        #expect(message.contains("8003"))
        #expect(message.contains("设置 → 模型服务"))
        #expect(server.portFailureMessage(for: "other-model") == nil)
        let chat = ChatViewModel(server: server, persistsConversations: false)
        chat.devSeedMessages([ChatMessage(role: .assistant, status: .streaming)])
        chat.finishWithStartupFailure(placeholderIndex: 0, alias: alias)
        #expect(chat.messages.first?.content == message)
        #expect(chat.messages.first?.status == .failed)
        #expect(!chat.isStreaming)
        server._testSetState(.starting(alias: alias))
        server._testSetState(.crashed(alias: alias, message: "unrelated failure"))
        #expect(server.portFailureMessage(for: alias) == nil)
        server.reportUnavailablePorts(alias: alias, candidates: PortAllocator.legacyFallbackPorts,
                                      chinese: false, environment: [:]) { $0 == 8010 }
        let automatic = try #require(server.portFailureMessage(for: alias))
        #expect(automatic.contains("Settings → Model service"))
        #expect(!automatic.contains("8000"))
        #expect(automatic.contains("8010"))
        server.reportUnavailablePorts(alias: alias, candidates: [8100], chinese: false,
                                      environment: ["RAPID_DESKTOP_PORT": "8100"]) { $0 == 8102 }
        let overridden = try #require(server.portFailureMessage(for: alias))
        #expect(overridden.contains("RAPID_DESKTOP_PORT"))
        #expect(overridden.contains("8100"))
        #expect(overridden.contains("8102"))
        #expect(!overridden.contains("Settings"))
    }

    @Test("canBind probes one port and reports honestly")
    func canBindHonest() throws {
        // Free port — canBind should report true.
        #expect(PortAllocator.canBind(port: 60_030, host: "127.0.0.1"))

        // Pinned port — canBind should report false.
        guard let release = pin(port: 60_031) else {
            Issue.record("Could not pin :60031 to set up the test")
            return
        }
        defer { release() }
        #expect(!PortAllocator.canBind(port: 60_031, host: "127.0.0.1"))
    }

    @Test("Youzi preserves its 8000 default independently of the upstream allocator window")
    func defaultWindow() {
        let name = "YouziPortDefaults.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        #expect(ModelServicePreference.candidatePorts(environment: [:], defaults: defaults) == Array(8000...8009))
        #expect(PortAllocator.defaultCandidatePorts == Array(7659...7668))
        #expect(PortAllocator.legacyFallbackPorts == Array(8000...8009))
    }

    // MARK: - #455 RAPID_DESKTOP_PORT override (test-harness isolation)

    @Test("RAPID_DESKTOP_PORT pins the candidate window to a single port")
    func envOverridePinsSinglePort() {
        let ports = PortAllocator.resolveCandidatePorts(
            environment: ["RAPID_DESKTOP_PORT": "8505"]
        )
        #expect(ports == [8505])
    }

    @Test("RAPID_DESKTOP_PORT surrounding whitespace is tolerated")
    func envOverrideTrimsWhitespace() {
        #expect(
            PortAllocator.resolveCandidatePorts(
                environment: ["RAPID_DESKTOP_PORT": "  9123 "]
            ) == [9123]
        )
    }

    @Test("Unset / invalid / out-of-range RAPID_DESKTOP_PORT falls back to the default window")
    func envOverrideFallsBackWhenInvalid() {
        let fallbacks: [[String: String]] = [
            [:],                                        // unset
            ["RAPID_DESKTOP_PORT": ""],                 // empty
            ["RAPID_DESKTOP_PORT": "not-a-number"],     // non-numeric
            ["RAPID_DESKTOP_PORT": "0"],                // below range
            ["RAPID_DESKTOP_PORT": "70000"],            // above 65535
            ["RAPID_DESKTOP_PORT": "-1"],               // negative
        ]
        for env in fallbacks {
            #expect(
                PortAllocator.resolveCandidatePorts(environment: env) == Array(7659...7668) + Array(8000...8009),
                "invalid override \(env) must fall back to the default window"
            )
        }
    }

    @Test("Invalid port and host inputs return false instead of trapping")
    func invalidProbeInputsReturnFalse() {
        #expect(!PortAllocator.canBind(port: -1, host: "127.0.0.1"))
        #expect(!PortAllocator.canBind(port: 70_000, host: "127.0.0.1"))
        #expect(!PortAllocator.canBind(port: 60_040, host: "not a host"))
    }
}

@Suite("PortSweep — port arg refactor (v0.5.6 prerequisite)")
struct PortSweepPortArgTests {

    @Test("Zero-arg sweep targets the default port")
    func zeroArgUsesDefault() {
        // The zero-arg form is just a one-line shim — the contract
        // we care about is that it routes to ``defaultPort``.
        // Behaviour-test by running it and asserting no crash; the
        // bigger ``isRapidOwnedCommand`` ownership semantics are
        // covered by ``PortSweepTests`` and unaffected here.
        _ = PortSweep.sweep()  // must not throw / crash
        #expect(PortSweep.defaultPort == 7659)
    }

    @Test("Back-compat shim: PortSweep.port == defaultPort")
    func backCompatShim() {
        // ``PortSweep.port`` is kept as a computed property so older
        // call sites that read ``PortSweep.port`` keep working
        // during the v0.5.6 migration window. The shim must point
        // at the same source of truth as ``defaultPort``.
        #expect(PortSweep.port == PortSweep.defaultPort)
    }
}
