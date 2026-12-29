import SwiftUI

func sizeText(_ bytes: Int64, _ about: Bool = false) -> String {
    let gb = Double(bytes) / 1e9
    let prefix = about && bytes > 0 ? "about " : ""
    if bytes == 0 { return "0 GB" }
    if bytes < 1_000 { return prefix + "\(bytes) B" }
    if bytes < 1_000_000 { return prefix + "\(Int((gb*1e6).rounded())) KB" }
    if gb < 1 { return prefix + "\(Int((gb*1e3).rounded())) MB" }
    return prefix + gb.formatted(.number.precision(.fractionLength(0...(gb < 10 ? 1 : 0)))) + " GB"
}

func displayPath(_ path: String, home: String) -> String {
    path.inside(home) ? "~" + String(path.dropFirst(home.count)) : path
}

extension Color {
    init(rgb: Int) {
        self.init(.sRGB, red: Double(rgb >> 16) / 255, green: Double((rgb >> 8) & 255) / 255, blue: Double(rgb & 255) / 255)
    }
}

struct Palette {
    let dark: Bool
    let contrast: Bool
    var window: Color { Color(rgb: dark ? 0x1e1f22 : 0xfbfbfa) }
    var bar: Color { Color(rgb: dark ? 0x25272b : 0xf3f4f5) }
    var card: Color { Color(rgb: dark ? 0x2a2c31 : 0xffffff) }
    var text: Color { Color(rgb: dark ? 0xeef0f4 : 0x1b1f27) }
    var muted: Color { Color(rgb: contrast ? (dark ? 0xd5d9e1 : 0x3a404c) : (dark ? 0xaab0bc : 0x585f6d)) }
    var line: Color { Color(rgb: contrast ? (dark ? 0x8a909c : 0x8a909c) : (dark ? 0x35373d : 0xe2e4e8)) }
    var disabled: Color { Color(rgb: dark ? 0x35373d : 0xe2e4e8) }
    var note: Color { Color(rgb: dark ? 0x26303e : 0xeef4fb) }
    var hover: Color { Color(rgb: dark ? 0x292b30 : 0xf0f1f3) }
}

extension Use {
    var label: String {
        switch self {
        case .shared: return ""
        case .unknown: return "Last use unknown"
        case .old(let date), .recent(let date): return "Used " + date.formatted(.relative(presentation: .named))
        }
    }
}

struct Cluster: Identifiable {
    let id: String
    var name: String
    let rows: [Row]
    var selected: [Row] { rows.filter(\.selected) }
    var check: Bool { rows[0].item.check }
    var reason: String {
        let item = rows[0].item
        if item.unavailableSimulator { return "Apps and test data cannot be recovered" }
        if let blocked = rows[0].blocker { return blocked }
        if check { return item.reason ?? item.rule.after }
        return item.use.label
    }

    static func make(_ rows: [Row]) -> [Cluster] {
        let sameName = Dictionary(grouping: Set(rows.compactMap(\.item.project)), by: \.leaf)
        let groups = Dictionary(grouping: rows) { row -> String in
            if let project = row.item.project { return "project/\(project)/\(row.item.check)" }
            if row.item.unavailableSimulator { return "unavailable-simulators" }
            return row.id
        }
        return groups.map { id, items in
            let sorted = items.ordered
            let item = sorted[0].item
            var name = item.name
            if let project = item.project {
                name = project.leaf
                if sameName[project.leaf, default: []].count > 1 { name += " (\(project.parent.leaf))" }
                if item.check { name += ", build files" }
            }
            if item.unavailableSimulator { name = "\(items.count) simulator\(items.count == 1 ? "" : "s") your Xcode can’t open" }
            return Cluster(id: id, name: name, rows: sorted)
        }.sorted {
            if $0.rows[0].item.unavailableSimulator != $1.rows[0].item.unavailableSimulator {
                return $0.rows[0].item.unavailableSimulator
            }
            return $0.rows.size == $1.rows.size ? $0.id < $1.id : $0.rows.size > $1.rows.size
        }
    }
}

extension Array where Element == Row {
    var estimated: Bool { contains { $0.item.approximate } }
    var label: String { allSatisfy { $0.item.bytes == nil } && !isEmpty ? "Not known" : sizeText(size, estimated) }
}

struct GroupViewData: Identifiable {
    let id: Group
    let rows: [Row]
    let totals: Summary
    let issues: [Issue]
    let clusters: [Cluster]
    let unfinished: Bool
    let choose: Bool
    var weight: Int64 { rows.filter { !$0.item.check && $0.item.use.ready }.size }
    var amount: String {
        if id == .docker && issues.contains(.unavailable("Can't confirm that Docker runs on this Mac")) { return "Not checked" }
        if rows.isEmpty || rows.allSatisfy({ $0.item.bytes == nil }) { return "Not known" }
        let selected = rows.filter(\.selected)
        let part = selected.label
        guard totals.possible > totals.selected else { return part }
        let all = rows.filter { $0.selected || (!$0.item.check && $0.item.use.ready) }
        let short = part.hasSuffix(" GB") && all.label.hasSuffix(" GB") ? String(part.dropLast(3)) : part
        return short + " of " + all.label
    }

    @MainActor static func make(_ model: Session, _ rows: [Row]) -> [GroupViewData] {
        let groups = Group.allCases.map { g in
            let all = rows.filter { $0.item.group == g }
            return GroupViewData(
                id: g, rows: all, totals: Summary(all),
                issues: (model.issues[g] ?? []).sorted { $0.text < $1.text },
                clusters: model.expanded.contains(g.rawValue) ? Cluster.make(all) : [],
                unfinished: !model.finished.contains(g), choose: g == .projects && model.folders.isEmpty)
        }
        if model.scanning { return groups }
        return groups.sorted { $0.weight > $1.weight }
    }
    var visible: Bool { !rows.isEmpty || !issues.isEmpty || unfinished || choose }
}

struct Tick: View {
    let label: String
    let on: Bool
    let mixed: Bool
    let enabled: Bool
    let action: () -> Void
    var body: some View {
        // Two values let the system checkbox draw and announce a mixed state.
        // Only the first binding commits a change.
        Toggle(
            label, sources: [Binding(get: { on }, set: { _ in action() }), Binding(get: { mixed || on }, set: { _ in })],
            isOn: \.self
        )
        .toggleStyle(.checkbox).labelsHidden().disabled(!enabled)
        .frame(width: 24, height: 28)
    }
}

struct BrickKey: View {
    var loose = false
    @Environment(\.colorScheme) var scheme
    var body: some View {
        RoundedRectangle(cornerRadius: 2)
            .fill(Color(rgb: loose ? (scheme == .dark ? 0xd48c62 : 0xce7042) : (scheme == .dark ? 0x6b7385 : 0x6e7787)))
            .frame(width: 18, height: 9)
            .overlay { if !loose { Circle().fill(.white).frame(width: 3, height: 3) } }
            .rotationEffect(.degrees(loose ? -7 : 0)).accessibilityHidden(true)
    }
}
