import Foundation

struct Disk: Sendable {
    var total: Int64
    var free: Int64

    static func current(at path: String) -> Self {
        let values = try? URL(filePath: path).resourceValues(forKeys: [
            .volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey,
        ])
        let total = Int64(values?.volumeTotalCapacity ?? 0)
        return Disk(
            total: total,
            free: min(
                total, max(0, values?.volumeAvailableCapacityForImportantUsage ?? Int64(values?.volumeAvailableCapacity ?? 0))))
    }
}

enum Use: Equatable, Sendable {
    case shared, unknown
    case recent(Date)
    case old(Date)
    static func determine(now: Date, reliable: Date?, hint: Date?) -> Self {
        let latest = [reliable, hint].compactMap { $0 }.max()
        guard let latest, latest <= now else { return .unknown }
        if now.timeIntervalSince(latest) < 14 * 86400 { return .recent(latest) }
        if let reliable, reliable.timeIntervalSince1970 > 0 { return .old(reliable) }
        return .unknown
    }
    var ready: Bool {
        switch self {
        case .shared, .old: true
        default: false
        }
    }
}

enum State: Int, CaseIterable, Sendable { case ready, recent, unknown, blocked, check }

struct Item: Identifiable, Sendable {
    let id: String
    let rule: Rule
    var name: String
    var paths: [String]
    var bytes: Int64?
    var use: Use
    var reason: String?
    var toolManaged = false
    var unavailableSimulator = false
    var inUse = false
    var project: String?
    var privateSize: Int64?
    var signature = 0
    var note: String?
    var unmeasured: String?
    var approximate: Bool {
        guard let bytes else { return false }
        return privateSize.map { Double($0) < Double(bytes) * 0.95 } ?? true
    }
    var group: Group { rule.group }
    var check: Bool { rule.policy == .check || reason != nil }
    var route: Route { toolManaged ? .toolReview : check ? .folderReview : rule.route }
    var choiceKey: String { "\(id)|\(check ? reason ?? "check" : "safe")" }
}

struct Row: Identifiable, Sendable {
    var id: String { item.id }
    let item: Item
    let state: State
    let blocker: String?
    let selected: Bool
    var bytes: Int64 { item.bytes ?? 0 }
    var enabled: Bool { blocker == nil && item.bytes != nil }
}

struct Summary: Sendable {
    var ready: Int64 = 0
    var check: Int64 = 0
    var selected: Int64 = 0
    var possible: Int64 = 0
    var selectedFolder: Int64 = 0
    var selectedTool: Int64 = 0
    var allReady = false
    private var anySelected = false
    var mixed: Bool { anySelected && !allReady }
    init(_ rows: [Row]) {
        var on = 0
        var off = 0
        for r in rows {
            if r.state == .ready {
                ready += r.bytes
                if r.selected { on += 1 } else { off += 1 }
            }
            if r.selected {
                anySelected = true
                selected += r.bytes
                if r.item.route == .folderReview { selectedFolder += r.bytes }
                if r.item.route == .toolReview { selectedTool += r.bytes }
            } else if r.state == .check {
                check += r.bytes
            }
            if r.selected || (!r.item.check && r.item.use.ready) { possible += r.bytes }
        }
        allReady = on > 0 && off == 0
    }
}

struct Review: Sendable {
    var items: [Item] = []
    var running: Set<Tool> = []
    var ignored: [String: String] = [:]
    private(set) var choices: [String: String] = [:]
    private func fingerprint(_ item: Item) -> String {
        [item.choiceKey, String(item.signature), String(item.bytes ?? -1)].joined(separator: "|")
    }

    func rows() -> [Row] {
        items.compactMap { i in
            guard ignored[i.id] == nil else { return nil }
            let tool = i.rule.tools.intersection(running).map(\.rawValue).sorted().first
            let java = i.rule.tools.contains(.gradle) && running.contains(.java)
            let denied = i.unmeasured ?? "macOS did not allow access"
            let blocked: String? =
                i.bytes == nil
                ? denied
                : i.inUse
                    ? "This device is running"
                    : tool.map { "\($0) is open and using these files, so they stay." }
                        ?? (java ? "Java is running and may be using Gradle files." : nil)
            let state: State
            if i.check {
                state = .check
            } else if blocked != nil {
                state = .blocked
            } else if i.use.ready {
                state = .ready
            } else if i.use == .unknown {
                state = .unknown
            } else {
                state = .recent
            }
            return Row(
                item: i, state: state, blocker: blocked,
                selected: blocked == nil && choices[i.id] != "off" && (choices[i.id] == fingerprint(i) || state == .ready))
        }
    }

    mutating func set(_ rows: [Row], _ value: Bool) {
        for row in rows where row.enabled { choices[row.id] = value ? fingerprint(row.item) : "off" }
    }

    mutating func selectReady(_ rows: [Row]) { set(rows.filter { $0.state == .ready }, true) }

    mutating func toggleGroup(_ rows: [Row]) {
        let summary = Summary(rows)
        if summary.allReady || !rows.contains(where: { $0.state == .ready }) { set(rows, false) } else { selectReady(rows) }
    }
}

extension Array where Element == Row {
    var size: Int64 { reduce(0) { $0 + $1.bytes } }
    var ordered: [Row] {
        sorted {
            if $0.item.unavailableSimulator != $1.item.unavailableSimulator { return $0.item.unavailableSimulator }
            return $0.bytes == $1.bytes ? $0.id < $1.id : $0.bytes > $1.bytes
        }
    }
}

enum Issue: Hashable, Sendable {
    case denied, missing
    case unavailable(String)
    case dockerOffline, unsafeRoot, changed
    var text: String {
        switch self {
        case .denied: "macOS did not allow access"
        case .missing: "This folder is missing"
        case .unavailable(let text): text
        case .dockerOffline: "Docker isn’t running, so its size can’t be seen."
        case .unsafeRoot: "Choose a local project folder without links."
        case .changed: "A folder changed during the scan. Look again."
        }
    }
}
