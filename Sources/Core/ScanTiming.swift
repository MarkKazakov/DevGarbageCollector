import Foundation

/// Optional, local validation only. One worker owns the counters. Never record
/// identifiers, paths, sizes, arguments, or names from the filesystem.
final class ScanTiming {
    enum Mode: String, Sendable {
        case unknown, repeatScan = "repeat", afterRestart = "first-after-restart"
    }

    static func mode(previousRoots: [String]?, roots: [String], firstAttempt: Bool,
                     flag: String? = ProcessInfo.processInfo.environment["DEVGC_TIMING"]) -> Mode? {
        guard flag == "1" || flag == Mode.afterRestart.rawValue else { return nil }
        if previousRoots == roots { return .repeatScan }
        // Only the operator can establish that this is the first scan after a Mac restart.
        if firstAttempt && flag == Mode.afterRestart.rawValue { return .afterRestart }
        return .unknown
    }

    private let mode: Mode
    private let start = ContinuousClock.now
    private var groupStart = ContinuousClock.now
    private var active: Group?
    private var firstMeasured: Duration?
    private(set) var walk: Duration = .zero
    private(set) var checks: Duration = .zero

    init(_ mode: Mode) { self.mode = mode }

    enum Phase { case walk, checks }
    func record(_ phase: Phase, elapsed: Duration) {
        switch phase {
        case .walk: walk += elapsed
        case .checks: checks += elapsed
        }
    }

    func observe(_ event: Event) {
        switch event {
        case .started(let group):
            active = group
            walk = .zero
            checks = .zero
            groupStart = .now
        case .found(let item):
            if firstMeasured == nil && item.bytes != nil { firstMeasured = .now - start }
        case .finished: finishGroup()
        case .issue: break
        }
    }

    private func finishGroup() {
        guard let active else { return }
        let total = ContinuousClock.now - groupStart
        let discovery = total - walk - checks
        print("[Scan timing] \(active.rawValue) total=\(total) discovery_and_other=\(discovery) sizing_with_nested_checks=\(walk) separate_checks=\(checks)")
        self.active = nil
    }

    func finish() {
        finishGroup()
        let first = firstMeasured.map(String.init(describing:)) ?? "unavailable"
        print("[Scan timing] \(mode.rawValue) total=\(ContinuousClock.now - start) first_measured=\(first) cancelled=\(Task.isCancelled)")
    }
}
