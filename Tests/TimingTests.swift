import Foundation
import Testing

@testable import ReviewCore

@Test func timingRequiresOptInAndKnownConditions() {
    let first = ScanTiming.Mode.afterRestart.rawValue
    let roots = ["Fixture"]
    #expect(ScanTiming.mode(previousRoots: nil, roots: roots, firstAttempt: true, flag: nil) == nil)
    #expect(ScanTiming.mode(previousRoots: nil, roots: roots, firstAttempt: true, flag: "1") == .unknown)
    #expect(ScanTiming.mode(previousRoots: nil, roots: roots, firstAttempt: true, flag: first) == .afterRestart)
    #expect(ScanTiming.mode(previousRoots: nil, roots: roots, firstAttempt: false, flag: first) == .unknown)
    #expect(ScanTiming.mode(previousRoots: roots, roots: [], firstAttempt: false, flag: first) == .unknown)
    #expect(ScanTiming.mode(previousRoots: roots, roots: roots, firstAttempt: false, flag: "1") == .repeatScan)
}

@Test func timingPreservesResultsAndRechecksProtection() throws {
    let f = try Fixture()
    try f.file("Work/build.gradle")
    try f.file("Work/build/artifact")
    f.scan()
    let expected = try #require(f.row("Work/build"))
    func measured() -> [Row] {
        var review = Review()
        Scan(f.config, timing: .repeatScan) {
            if case .found(let item) = $0 { review.items.append(item) }
        }.run()
        return review.rows()
    }
    let rows = measured()
    #expect(rows.map(\.id) == [expected.id])
    #expect(rows.first?.item.bytes == expected.item.bytes)
    #expect(rows.first?.selected == true)
    try f.file("Work/build/output.ipa")
    #expect(measured().first?.state == .check)
    try f.file("Work/build/nested/.git/HEAD")
    #expect(measured().isEmpty)
}
