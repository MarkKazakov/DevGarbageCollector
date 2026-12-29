import Foundation

struct Inputs: Sendable {
    var home: String
    var roots: [String] = []
    var now = Date()
    var environment: [String: String] = [:]
    var customDerived: String?
    var ignored: Set<String> = []
    var inventory: Inventory? = Inventory()

    static func local(roots: [String], ignored: Set<String> = []) -> Inputs {
        let domain = "com.apple.dt.Xcode" as CFString
        let path = CFPreferencesCopyAppValue("IDECustomDerivedDataLocation" as CFString, domain) as? String
        let style = CFPreferencesCopyAppValue("IDEDerivedDataLocationStyle" as CFString, domain) as? String
        let custom = style == "Default" ? nil : path
        let keys = [
            "GRADLE_USER_HOME", "ANDROID_HOME", "ANDROID_SDK_ROOT", "NPM_CONFIG_CACHE", "npm_config_cache", "DOCKER_HOST",
            "DOCKER_CONTEXT", "DOCKER_CONFIG", "DOCKER_TLS_VERIFY",
        ]
        return Inputs(
            home: NSHomeDirectory(), roots: roots,
            environment: ProcessInfo.processInfo.environment.filter { keys.contains($0.key) }, customDerived: custom,
            ignored: ignored, inventory: nil)
    }
}

enum Event: Sendable {
    case found(Item)
    case issue(Group, Issue)
    case started(Group)
    case finished(Group)
}

struct Reference {
    var name: String
    var date: Date?
    var custom = false
}

// A fresh worker owns all traversal state. It publishes only complete rows.
final class Scan {
    let input: Inputs
    let emit: (Event) -> Void
    var counted = Set<ino_t>()
    var seen = Set<ino_t>()
    private var accepted = Set<String>()
    private var ancestors = Set<String>()
    private(set) var exclusions: [(rule: String, path: String, reason: String)] = []
    var projects = [String: Date]()
    var references = [String: [Reference]]()
    var cacheDates = [String: Date]()
    var home: String { input.home }

    private let timing: ScanTiming?

    init(_ input: Inputs, timing mode: ScanTiming.Mode? = nil, emit: @escaping (Event) -> Void) {
        let timing = mode.map(ScanTiming.init)
        self.input = input
        self.timing = timing
        self.emit = { event in
            timing?.observe(event)
            emit(event)
        }
    }

    func timed<T>(_ phase: ScanTiming.Phase, _ work: () throws -> T) rethrows -> T {
        guard let timing else { return try work() }
        let start = ContinuousClock.now
        defer { timing.record(phase, elapsed: .now - start) }
        return try work()
    }

    func run() {
        defer { timing?.finish() }
        for group in Group.allCases {
            if Task.isCancelled { return }
            emit(.started(group))
            switch group {
            case .projects: scanProjects()
            case .xcode: scanXcode()
            case .android: scanAndroid()
            case .packages: scanDownloads()
            case .docker: scanDocker(input.inventory ?? LocalTools.engine(home, environment: input.environment))
            }
            if Task.isCancelled { return }
            emit(.finished(group))
        }
    }

    func path(_ fallback: String, custom: String?) -> String? {
        guard var value = custom, !value.isEmpty else { return home + "/" + fallback }
        if value.hasPrefix("~/") { value = home + String(value.dropFirst()) }
        while value.hasSuffix("/") { value.removeLast() }
        guard Guardrail.permits(value, home: home),
            !["Documents", "Desktop", "Downloads"].contains(where: { value.inside(home + "/" + $0) }),
            !input.roots.contains(where: { $0 == value || $0.inside(value) })
        else { return nil }
        return value
    }

    func directory(_ path: String, _ group: Group) -> Directory? {
        guard !Task.isCancelled, Guardrail.permits(path, home: home) else { return nil }
        do { return try Directory.at(path) } catch Failure.denied { emit(.issue(group, .denied)) } catch Failure.changed {
            emit(.issue(group, .changed))
        } catch {}
        return nil
    }

    func children(_ path: String, _ group: Group) -> [Directory] {
        guard let dir = directory(path, group) else { return [] }
        guard let names = try? dir.names() else {
            emit(.issue(group, .denied))
            return []
        }
        return names.compactMap { name in
            guard !Task.isCancelled, !name.hasPrefix("."), Guardrail.permits(path + "/" + name, home: home) else { return nil }
            do { return try dir.child(name) } catch Failure.denied { emit(.issue(group, .denied)) } catch {}
            return nil
        }
    }

    func allowed(_ path: String) -> Bool {
        guard Guardrail.permits(path, home: home), !input.ignored.contains(path),
            !input.roots.contains(where: { path.lowercased() == $0.lowercased() || $0.inside(path) }),
            !ancestors.contains(path.lowercased())
        else { return false }
        var current = path.lowercased()
        while current.count > home.count {
            if accepted.contains(current) { return false }
            current = current.parent
        }
        return true
    }

    @discardableResult
    func offer(
        _ rule: Rule, _ path: String, name: String? = nil, reliable: Date? = nil,
        reason: String? = nil, project: String? = nil, note: String? = nil,
        dated: Bool = false, newestInside: Bool = false, device: Bool = false, busy: Bool = false,
        managed: Bool = false
    ) -> Date? {
        guard !Task.isCancelled, timed(.checks, { allowed(path) }) else { return nil }
        var item = Item(
            id: path, rule: rule, name: name ?? rule.name, paths: [path], bytes: nil, use: .unknown, reason: reason,
            toolManaged: managed, unavailableSimulator: device, inUse: busy, project: project, note: note)
        do {
            let dir = try timed(.checks) { try Directory.at(path) }
            guard !seen.contains(dir.info.st_ino) else { return nil }
            var m = Measure()
            do { try timed(.walk) { try m.walk(dir, rule: rule, counted: counted) } } catch Failure.protected {
                exclusions.append((rule.name, path, m.omission ?? "Protected boundary"))
                return nil
            }
            guard !Task.isCancelled, (try? Directory.at(path).info.st_ino) == dir.info.st_ino else { throw Failure.changed }
            if m.release { item.reason = "Contains a release build" }
            if let sensitive = m.sensitive { item.reason = "Contains a file that may be private: " + sensitive }
            let date = newestInside ? max(m.newest, reliable ?? .distantPast) : reliable
            item.use =
                rule.policy == .shared && !dated && !item.check
                ? .shared : .determine(now: input.now, reliable: date, hint: dated && rule.group == .packages ? nil : m.newest)
            item.bytes = m.bytes
            item.privateSize = m.unique
            item.signature = m.signature
            counted.formUnion(m.links)
            seen.insert(dir.info.st_ino)
            accepted.insert(path.lowercased())
            var parent = path.parent.lowercased()
            while parent.count > home.count {
                ancestors.insert(parent)
                parent = parent.parent
            }
            emit(.found(item))
            return m.newest
        } catch Failure.denied {
            emit(.found(item))
            emit(.issue(rule.group, .denied))
        } catch Failure.changed { emit(.issue(rule.group, .changed)) } catch {}
        return nil
    }
}
