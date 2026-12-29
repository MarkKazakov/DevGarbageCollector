import Foundation
import Testing

@testable import ReviewCore

private func draft() -> Review {
    var review = Review()
    review.items = [
        Item(id: "a", rule: .derived, name: "A", paths: [], bytes: 10, use: .old(.distantPast)),
        Item(id: "b", rule: .gradle, name: "B", paths: [], bytes: 20, use: .recent(.now)),
        Item(id: "c", rule: .derived, name: "C", paths: [], bytes: 30, use: .unknown),
        Item(id: "d", rule: .archive, name: "D", paths: [], bytes: 40, use: .shared),
        Item(id: "e", rule: Rule.downloads[0], name: "E", paths: [], bytes: 50, use: .shared),
    ]
    return review
}

@Test func statesAndBulkActions() {
    var r = draft()
    #expect(r.rows().map(\.state) == [.ready, .recent, .unknown, .check, .ready])
    #expect(r.rows().filter(\.selected).size == 60)
    r.toggleGroup(r.rows())
    #expect(r.rows().filter(\.selected).isEmpty)
    #expect(Summary(r.rows()).ready == 60)
    r.selectReady(r.rows())
    #expect(Summary(r.rows()).allReady)
    #expect(r.rows().filter(\.selected).size == 60)
    r.set([r.rows()[0]], false)
    #expect(Summary(r.rows()).mixed)
    r.set(Array(r.rows()[1...3]), true)
    #expect(Summary(r.rows()).possible == 150)
    #expect(Summary(r.rows()).selected == 140)
    #expect(Summary(r.rows()).check == 0)
    r.toggleGroup(r.rows())
    #expect(Summary(r.rows()).selected == 150)
    r.toggleGroup(r.rows())
    #expect(Summary(r.rows()).selected == 0)
    r.set([r.rows()[2]], true)
    #expect(Summary(r.rows()).mixed)
    r.selectReady(r.rows())
    #expect(Summary(r.rows()).selected == 90)
    r.ignored["a"] = "A"
    #expect(Summary(r.rows()).ready == 50)
    #expect(r.rows().count == 4)
}

@Test func blockersRestoreDecisions() {
    var r = draft()
    r.set([r.rows()[3]], true)
    r.running.insert(.xcode)
    let blocked = r.rows()
    #expect(blocked[0].state == .blocked)
    #expect(blocked[3].state == .check)
    #expect(!blocked[3].enabled)
    #expect(Summary(blocked).possible == 60)
    #expect(Summary(blocked).ready == 50)
    #expect(Summary(blocked).selected == 50)
    #expect(Summary(blocked).check == 40)
    r.selectReady(blocked)
    r.running = []
    #expect(Summary(r.rows()).selected == 100)
    r.set([r.rows()[0]], false)
    r.running.insert(.xcode)
    r.running = []
    #expect(!r.rows()[0].selected)
}

@Test func changedItemsAndDates() {
    var r = draft()
    r.set([r.rows()[1], r.rows()[3]], true)
    r.items[0].use = .recent(.now)
    #expect(!r.rows()[0].selected)
    #expect(r.rows()[3].selected)
    r.items[3].reason = "Different"
    r.items[1].signature = 1
    #expect(!r.rows()[3].selected && !r.rows()[1].selected)
    r.set([r.rows()[0]], false)
    r.items[0].use = .shared
    #expect(!r.rows()[0].selected)
    let now = Date()
    let old = now.addingTimeInterval(-14 * 86400)
    let past = now.addingTimeInterval(-1)
    #expect(Use.determine(now: now, reliable: old, hint: nil) == .old(old))
    #expect(Use.determine(now: now, reliable: old, hint: past) == .recent(past))
    #expect(Use.determine(now: now, reliable: nil, hint: old) == .unknown)
    #expect(Use.determine(now: now, reliable: now.addingTimeInterval(1), hint: past) == .unknown)
}

@Test func storageAndWall() {
    var r = draft()
    r.items[0].bytes = 100
    r.items[0].privateSize = 95
    #expect(!r.items[0].approximate)
    r.items[0].privateSize = 94
    #expect(r.items[0].approximate)
    let disk = Disk(total: 994_000_000_000, free: 87_000_000_000)
    let wall = WallData(disk: disk, rows: r.rows())
    #expect(wall.unit == 1_000_000_000)
    #expect(wall.cells.count == 907)
    #expect(wall.looseCount == 2)
    #expect(wall.cells.contains { $0.style == .marked })
    r.set(r.rows(), true)
    let manual = WallData(disk: disk, rows: r.rows())
    #expect(manual.sun == wall.sun)
    #expect(manual.cells.contains { $0.style == .held })
    let small = WallData(disk: Disk(total: 512_000_000_000, free: 500_000_000), rows: r.rows())
    #expect(small.unit == 500_000_000)
    #expect(small.cells.count == 1023)
}

@Test func cancellationDropsIncompleteRows() async throws {
    let f = try Fixture()
    try f.file("Work/build.gradle")
    try f.file("Work/build/file")
    try f.file("Library/Caches/pip/file")
    let config = f.config
    let result = await Task.detached {
        var items = [Item]()
        var finished = Set<Group>()
        Scan(config) { event in
            if case .found(let item) = event {
                items.append(item)
                withUnsafeCurrentTask { $0?.cancel() }
            }
            if case .finished(let group) = event { finished.insert(group) }
        }.run()
        return (items, finished)
    }.value
    #expect(result.0.count == 1)
    #expect(result.1.isEmpty)
}
