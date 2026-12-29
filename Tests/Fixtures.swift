import Foundation
import Testing

@testable import ReviewCore

// Temporary, unique homes. No test constructs Inputs.local or touches real settings.
final class Fixture {
    let home = "/private/tmp/devgc-\(UUID().uuidString)"
    let fm = FileManager.default
    var config: Inputs
    var rows: [Row] = []
    var issues = Set<ReviewCore.Issue>()
    var events = [Event]()

    init() throws {
        config = Inputs(home: home, roots: [home + "/Work"], now: Date().addingTimeInterval(20 * 86400))
        try folder("Work")
    }

    func folder(_ relative: String) throws {
        try fm.createDirectory(atPath: home + "/" + relative, withIntermediateDirectories: true)
    }

    func file(_ relative: String, _ contents: String = "data") throws {
        try folder(relative.parent)
        try Data(contents.utf8).write(to: URL(filePath: home + "/" + relative))
    }

    func link(_ target: String, _ relative: String) throws {
        try folder(relative.parent)
        try fm.createSymbolicLink(atPath: home + "/" + relative, withDestinationPath: home + "/" + target)
    }

    func scan() {
        events = []
        issues = []
        var review = Review()
        Scan(config) { event in
            self.events.append(event)
            if case .found(let item) = event { review.items.append(item) }
            if case .issue(_, let issue) = event { self.issues.insert(issue) }
        }.run()
        rows = review.rows()
    }

    func row(_ relative: String) -> Row? { rows.first { $0.id == home + "/" + relative } }

    func git(_ args: [String]) throws {
        let tool = Process()
        tool.executableURL = URL(filePath: LocalTools.git)
        tool.environment = ["PATH": "/usr/bin:/bin", "HOME": home, "GIT_CONFIG_GLOBAL": "/dev/null", "GIT_CONFIG_NOSYSTEM": "1"]
        tool.arguments = ["-C", home + "/Work", "-c", "core.hooksPath=/dev/null"] + args
        try tool.run()
        tool.waitUntilExit()
        try #require(tool.terminationStatus == 0)
    }
}

@Test func markersAndLocks() throws {
    let f = try Fixture()
    let targets = [
        ("package.json", "node_modules"), ("package.json", ".next"), ("package.json", ".nuxt"), ("package.json", ".turbo"),
        ("settings.gradle.kts", "build"), ("settings.gradle", "build"), ("build.gradle", "build"),
        ("build.gradle.kts", ".gradle"),
        ("pubspec.yaml", "build"), ("pubspec.yaml", ".dart_tool"), ("Package.swift", ".build"), ("pom.xml", "target"),
        ("Cargo.toml", "target"), ("requirements.txt", ".venv"), ("pyproject.toml", ".venv"), ("Podfile", "Pods"),
    ]
    for (index, pair) in targets.enumerated() {
        let prefix = "Work/\(index)/"
        try f.file(prefix + pair.0)
        try f.file(prefix + pair.1 + "/file")
    }
    for path in ["build/file", "dist/file", "node_modules/file", "Pods/file", "target/file", "venv/file", "Library/file"] {
        try f.file("Work/" + path)
    }
    try f.file("Work/15/Podfile.lock")
    try f.file("Work/missing/Podfile")
    try f.file("Work/missing/Pods/file")
    try f.file("Work/fake/build/file")
    try f.link("Work/4/settings.gradle.kts", "Work/fake/build.gradle")
    f.scan()
    #expect(f.rows.count == targets.count)
    #expect(f.row("Work/0/node_modules")?.state == .check)
    #expect(f.rows.filter { $0.state == .check }.count == 3)
    #expect(f.rows.allSatisfy { $0.selected == !$0.item.check })
    try f.file("Work/0/yarn.lock")
    f.scan()
    #expect(f.row("Work/0/node_modules")?.state == .ready)
}

@Test func parentWorkspaceLockMustCoverChildAndStayWithinRoot() throws {
    let f = try Fixture()
    try f.file("Work/package.json", #"{"workspaces":["apps/*"]}"#)
    try f.file("Work/yarn.lock")
    for path in ["apps/a", "outside"] {
        try f.file("Work/" + path + "/package.json", "{}")
        try f.file("Work/" + path + "/node_modules/a")
    }
    f.scan()
    #expect(f.row("Work/apps/a/node_modules")?.state == .ready)
    #expect(f.row("Work/outside/node_modules")?.state == .check)
    f.config.roots = [f.home + "/Work/apps"]
    f.scan()
    #expect(f.row("Work/apps/a/node_modules")?.state == .check)
}

@Test func privateAndReleaseBuilds() throws {
    let f = try Fixture()
    let names = [
        "outputs/a/mapping.txt", "other/app.aab", "release/app.apk", "app-release.apk", "app.ipa", "app.xcarchive/Info.plist",
        "other/report.symbols", ".env.local", "foo.jks", "foo.keystore", "foo.pem", "foo.pfx", "foo.p12", "foo.key",
    ]
    for (id, name) in names.enumerated() {
        try f.file("Work/\(id)/build.gradle")
        try f.file("Work/\(id)/build/" + name)
    }
    try f.file("Work/0/.gradle/cache")
    for name in [".env.template", ".env.example", ".env.sample", "app-debug.apk"] { try f.file("Work/clean/build/" + name) }
    try f.file("Work/clean/pubspec.yaml")
    f.scan()
    #expect(f.rows.filter { $0.state == .check && !$0.selected }.count == names.count)
    #expect(f.row("Work/0/.gradle")?.selected == true)
    #expect(f.row("Work/clean/build")?.state == .ready)
    #expect(f.row("Work/0/build")?.item.reason == "Contains a release build")
}

@Test func protectedChildrenAndGitExceptions() throws {
    let f = try Fixture()
    for name in ["plain", "nested", "gitfile", "history", "state", "secret", "cloud", "bare"] {
        try f.file("Work/" + name + "/Package.swift")
    }
    for path in [
        "plain/.build/checkouts/repo/.git/HEAD", "plain/.build/repositories/lib/.git",
        "plain/.build/checkouts/key.pem", "nested/.build/sub/.git/HEAD", "gitfile/.build/.git", "history/.build/LocalHistory/x",
        "state/.build/secrets.tfstate.backup", "secret/.build/.ssh/config", "cloud/.build/Dropbox/a",
        "bare/.build/repo/HEAD", "bare/.build/repo/objects/x", "bare/.build/repo/refs/y",
    ] { try f.file("Work/" + path) }
    for path in ["Podfile", "Podfile.lock", "Pods/password.p12", "package.json", "package-lock.json", "node_modules/foo/a.key"] {
        try f.file("Work/" + path)
    }
    let data = Rule.derivedRoot + "/Demo-" + String(repeating: "a", count: 28)
    try f.file(data + "/SourcePackages/checkouts/repo/.git/HEAD")
    try f.file(data + "/SourcePackages/repositories/repo/.git")
    try f.file(data + "/Build/a.mobileprovision")
    try f.file(".cargo/git/checkouts/source/.git/HEAD")
    try f.file(".cargo/registry/cache/keys.pem")
    try f.file(".cargo/registry/src/other/.git")
    f.scan()
    #expect(f.rows.count == 7)
    #expect(f.row(data) != nil)
    #expect(f.row("Work/plain/.build") != nil)
    #expect(f.rows.allSatisfy { !$0.item.check })
}

@Test func symlinksOverlapsAndHardlinks() throws {
    let f = try Fixture()
    for name in ["a", "b", "c"] {
        try f.file("Work/" + name + "/package.json")
        try f.file("Work/" + name + "/yarn.lock")
    }
    try f.file("Other/package.json")
    try f.file("Other/node_modules/file")
    try f.link("Other/node_modules", "Work/a/node_modules")
    try f.link("Other", "Work/External")
    try f.file("Work/b/node_modules/file", String(repeating: "abc", count: 8192))
    try f.link("Other", "Work/b/node_modules/link")
    try f.folder("Work/c/node_modules")
    let file = f.home + "/Work/b/node_modules/file"
    try f.fm.linkItem(atPath: file, toPath: f.home + "/Work/c/node_modules/file")
    let bytes = try Directory.at(file.parent).metadata("file").allocated
    f.config.roots += [f.home + "/Work/b", f.home + "/Work/b"]
    f.scan()
    #expect(f.rows.count == 2)
    #expect(f.rows.size == bytes)
    #expect(f.row("Work/a/node_modules") == nil)
    #expect(try String(contentsOfFile: f.home + "/Other/node_modules/file", encoding: .utf8) == "data")
    f.config.roots = [f.home + "/Work/a/node_modules"]
    f.scan()
    #expect(f.rows.isEmpty)
    #expect(!Guardrail.permits(f.home + "/Work/../Other", home: f.home))
    #expect(!Guardrail.permits("/Volumes/External/Project", home: f.home))
}

@Test func actualGitTrackedUnignoredAndAncestor() throws {
    let f = try Fixture()
    try #require(LocalTools.trusted(LocalTools.git))
    for name in ["tracked", "unignored", "ignored", "-odd ; echo $HOME"] {
        try f.file("Work/sub/" + name + "/build.gradle")
        try f.file("Work/sub/" + name + "/build/file")
    }
    try f.file("Work/.gitignore", "sub/ignored/build/\n")
    try f.git(["init", "--quiet", "--template="])
    try f.git(["add", "--", "sub/tracked/build/file"])
    f.config.inventory?.git = { LocalTools.gitStatus($0, $1) }
    f.config.roots = [f.home + "/Work/sub"]
    f.scan()
    #expect(f.rows.count == 3)
    #expect(f.row("Work/sub/tracked/build") == nil)
    #expect(f.row("Work/sub/ignored/build")?.state == .ready)
    #expect(f.row("Work/sub/unignored/build")?.state == .check)
    f.config.inventory?.git = { _, _ in .uncertain }
    f.scan()
    #expect(f.rows.isEmpty)
}

@Test func deniedAndUnselected() throws {
    let f = try Fixture()
    try f.file("Work/build.gradle")
    try f.file("Work/build/blocked/file")
    try f.fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: f.home + "/Work/build/blocked")
    f.scan()
    #expect(f.issues.contains(.denied))
    #expect(f.rows.first?.state == .blocked)
    #expect(f.rows.first?.item.bytes == nil)
    f.config.roots = []
    f.scan()
    #expect(f.rows.isEmpty)
    f.config.roots = [
        f.home, f.home + "/Library", f.home + "/Desktop", f.home + "/Documents", f.home + "/Dropbox/Projects",
        f.home + "/Library/CloudStorage/foo", f.home + "/.codex", f.home + "/.claude", f.home + "/.cursor", f.home + "/notHere",
    ]
    f.scan()
    #expect(f.rows.isEmpty)
    #expect(f.issues.contains(.unsafeRoot))
    #expect(f.issues.contains(.missing))
}
