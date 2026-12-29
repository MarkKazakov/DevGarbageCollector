import Foundation

struct WallData: Sendable {
    enum Style: Sendable { case solid, marked, held, loose, dotted }
    struct Cell: Sendable {
        var style: Style
        var group: Group?
    }
    let unit: Int64
    let count: Int
    let cells: [Cell]
    let looseCount: Int
    let sun: Double
    let description: String

    init(disk: Disk, rows: [Row]) {
        let total = max(1, disk.total)
        let units: [Int64] = [250_000_000, 500_000_000, 1_000_000_000, 2_000_000_000, 4_000_000_000, 8_000_000_000]
        let scale = units.min { abs(Double(total) / Double($0) - 1000) < abs(Double(total) / Double($1) - 1000) }!
        unit = scale
        count = max(24, Int((Double(total) / Double(scale)).rounded()))
        let totals = Summary(rows)
        let used = max(0, total - disk.free - totals.selected - totals.check)
        sun = (Double(disk.free) + Double(totals.ready) / 2) / Double(total)
        var segments = [(Cell, Int64)]()
        func add(_ style: Style, _ size: Int64, _ group: Group? = nil) {
            if size > 0 { segments.append((Cell(style: style, group: group), size)) }
        }
        add(.solid, used)
        for style in [Style.marked, .held, .dotted, .loose] {
            for g in Group.allCases.reversed() {
                let part = Summary(rows.filter { $0.item.group == g })
                switch style {
                case .marked: add(style, part.check, g)
                case .held: add(style, part.selectedFolder, g)
                case .dotted: add(style, part.selectedTool, g)
                case .loose: add(style, part.selected - part.selectedFolder - part.selectedTool, g)
                case .solid: break
                }
            }
        }
        // Balance rounding against the largest segment. Preserve tiny nonzero
        // categories and the total cell count even when storage is shared.
        let sky = disk.free == 0 ? 0 : max(1, Int((Double(disk.free) / Double(scale)).rounded()))
        let target = max(segments.count, count - sky)
        var amounts = segments.map { max(1, Int((Double($0.1) / Double(scale)).rounded())) }
        var difference = target - amounts.reduce(0, +)
        while difference != 0, let index = amounts.indices.max(by: { amounts[$0] < amounts[$1] }) {
            let change = max(1 - amounts[index], difference)
            if change == 0 { break }
            amounts[index] += change
            difference -= change
        }
        cells = zip(segments, amounts).flatMap { Array(repeating: $0.0.0, count: $0.1) }
        looseCount = cells.filter { $0.style == .loose || $0.style == .dotted }.count
        func amount(_ bytes: Int64) -> String {
            ByteCountFormatter.string(fromByteCount: bytes, countStyle: .decimal)
        }
        let selected = rows.contains { $0.selected && $0.item.approximate } ? "about " : ""
        let check = rows.contains { !$0.selected && $0.item.check && $0.item.approximate } ? "about " : ""
        description =
            "\(amount(used)) in use, \(check)\(amount(totals.check)) to check, \(selected)\(amount(totals.selected)) selected, \(amount(disk.free)) free."
    }
}
