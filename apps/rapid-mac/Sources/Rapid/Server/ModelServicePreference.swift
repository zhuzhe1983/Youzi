import Foundation

/// Zero keeps collision-safe automatic allocation; a configured port is pinned
/// rather than silently advertising one port and listening on another.
enum ModelServicePreference {
    static let anonymousInferenceKey = "youzi.models.service.anonymousInference.v1"
    static func allowsAnonymousInference(in defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: anonymousInferenceKey)
    }
    static let portKey = "youzi.models.service.port.v1"
    static let portRange = 1024...65535
    static func port(in defaults: UserDefaults = .standard) -> Int? {
        let value = defaults.integer(forKey: portKey)
        return portRange.contains(value) ? value : nil
    }
    static func environmentPort(in environment: [String: String]) -> Int? {
        guard let raw = environment["RAPID_DESKTOP_PORT"],
              let value = Int(raw.trimmingCharacters(in: .whitespaces)),
              (1...65535).contains(value) else { return nil }
        return value
    }
    static func candidatePorts(
        environment: [String: String], defaults: UserDefaults = .standard
    ) -> [Int] {
        // Do not infer an env override by comparing candidate arrays: the
        // upstream allocator now appends a legacy fallback window, making
        // that comparison always unequal and silently ignoring Youzi Save.
        if let override = environmentPort(in: environment) { return [override] }
        if let configured = port(in: defaults) { return [configured] }
        // Honor an explicit older Desktop setting, but retain Youzi's
        // existing 8000 default so this update does not break local clients.
        if let raw = defaults.string(forKey: PortAllocator.storedPortKey),
           let value = Int(raw.trimmingCharacters(in: .whitespaces)),
           (1...65535).contains(value) { return [value] }
        return PortAllocator.legacyFallbackPorts
    }
}

/// Both port editors share one draft. Only an explicit save or a click on a
/// recommendation changes the next launch. Never persist a partial number.
struct ModelServicePortDraft {
    enum Status: Equatable {
        case invalid
        case available(Int)
        case conflict(port: Int?, recommendation: Int?)
    }

    private let defaults: UserDefaults
    let environmentPort: Int?
    var text = ""
    private(set) var savedText = ""
    private(set) var status: Status = .invalid

    init(defaults: UserDefaults = .standard, environment: [String: String] = ProcessInfo.processInfo.environment) {
        self.defaults = defaults
        environmentPort = ModelServicePreference.environmentPort(in: environment)
        reload()
    }

    private var storedText: String {
        if let environmentPort { return String(environmentPort) }
        let ports = ModelServicePreference.candidatePorts(environment: [:], defaults: defaults)
        return ports.count == 1 ? String(ports[0]) : ""
    }

    var isAutomatic: Bool { text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    var hasChanges: Bool { environmentPort == nil && text != savedText }
    var canSave: Bool {
        if case .available = status { return hasChanges }
        return false
    }

    /// A change from the other window should not overwrite an unfinished edit.
    mutating func reload(keepingEdits: Bool = false) {
        let keepText = keepingEdits && hasChanges
        savedText = storedText
        if !keepText { text = savedText }
    }

    mutating func check(ownedPort: Int?, isAvailable: (Int) -> Bool = PortAllocator.availableForService) {
        let candidates: [Int]
        if let environmentPort {
            candidates = [environmentPort]
        } else if isAutomatic {
            candidates = PortAllocator.legacyFallbackPorts
        } else if let port = Int(text.trimmingCharacters(in: .whitespacesAndNewlines)),
                  ModelServicePreference.portRange.contains(port) {
            candidates = [port]
        } else {
            status = .invalid
            return
        }
        if let port = candidates.first(where: { $0 == ownedPort || isAvailable($0) }) {
            status = .available(port)
        } else {
            let next = PortAllocator.recommendation(excluding: candidates) { $0 != ownedPort && isAvailable($0) }
            status = .conflict(port: candidates.count == 1 ? candidates[0] : nil, recommendation: next)
        }
    }

    /// Recheck at click time. If the suggested port was taken, keep the
    /// original draft and refresh the suggestion without changing preferences.
    mutating func save(
        recommendation: Int? = nil, ownedPort: Int?,
        isAvailable: (Int) -> Bool = PortAllocator.availableForService
    ) -> Bool {
        guard environmentPort == nil else { return false }
        if let recommendation {
            guard case .conflict(_, recommendation) = status,
                  recommendation != ownedPort, isAvailable(recommendation) else {
                check(ownedPort: ownedPort, isAvailable: isAvailable)
                return false
            }
            text = String(recommendation)
            status = .available(recommendation)
        } else {
            check(ownedPort: ownedPort, isAvailable: isAvailable)
        }
        guard case .available(let port) = status else { return false }
        if isAutomatic {
            // Clearing the field must not resurrect a legacy Desktop pin.
            defaults.removeObject(forKey: PortAllocator.storedPortKey)
            defaults.removeObject(forKey: ModelServicePreference.portKey)
        } else {
            defaults.set(port, forKey: ModelServicePreference.portKey)
        }
        reload()
        return true
    }
}
