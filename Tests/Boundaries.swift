import Foundation
import Testing

@testable import ReviewCore

@Test func ndkCertificateRequiresCorrectNameVersionAndRegularFile() throws {
    let f = try Fixture()
    let root = "Library/Android/sdk/ndk/"
    let suffix = "/toolchains/llvm/prebuilt/darwin-x86_64/python3/lib/python3.11/site-packages/pip/_vendor/certifi/cacert.pem"
    for i in 1...7 {
        let version = "27.\(i)"
        let prefix = root + version
        let desc = i == 3 ? "Unrelated" : "Android NDK"
        try f.file(prefix + "/source.properties", "Pkg.Desc = \(desc)\nPkg.Revision = \(i == 2 ? "28.1" : version)")
        if i == 4 {
            try f.link("Work", prefix + suffix)
        } else if i == 5 {
            try f.file(prefix + "/other/cacert.pem")
        } else {
            try f.file(prefix + suffix)
        }
        if i == 6 { try f.file(prefix + "/other.pem") }
        if i == 7 { try f.file(prefix + "/.git/index") }
    }
    f.scan()
    #expect(f.rows.count == 1)
    #expect(f.row(root + "27.1")?.state == .check)
}

@Test func gradleExceptionsDoNotBypassOtherProtections() throws {
    let f = try Fixture()
    let transform = "/transforms/" + String(repeating: "a", count: 32) + "/transformed/"
    for path in [
        "8.1/cc-keystore/gradle.keystore", "8.2" + transform + "library/a.pem", "8.3" + transform + "credentials/header.h",
        "8.4/wrong/gradle.keystore", "8.5/cc-keystore/private.keystore", "8.6" + transform + "foo/.git/HEAD",
        "8.7/transforms/invalid/transformed/a.key", "jars-1/cc-keystore/gradle.keystore", "9.0/cc-keystore/gradle.keystore/wrong",
    ] {
        try f.file(".gradle/caches/" + path)
    }
    try f.link("Work", ".gradle/caches/9.1/cc-keystore/gradle.keystore")
    try f.file("Work/build.gradle")
    try f.file("Work/build/outputs/private.tfstate.backup")
    f.scan()
    #expect(f.rows.filter { $0.state == .ready }.count == 3)
    #expect(f.row("Work/build")?.state == .check)
    #expect(f.rows.count == 4)
}

@Test func uvMarkerOnlyAtExactRelativeLocation() throws {
    for i in 0...7 {
        let f = try Fixture()
        let root = ".cache/uv"
        if i != 4 { try f.file(root + "/CACHEDIR.TAG") }
        let marker = root + "/sdists-v9/.git"
        switch i {
        case 1: try f.file(marker, "gitdir: elsewhere")
        case 2: try f.folder(marker)
        case 3: try f.link("Work", marker)
        case 5: try f.file(root + "/sdists-vx/.git", "")
        case 6: try f.file(root + "/other/sdists-v9/.git", "")
        case 7: try f.file(root + "/sdists-v10/.git", "")
        default: try f.file(marker, "")
        }
        f.scan()
        #expect(f.rows.count == (i == 0 || i == 7 ? 1 : 0))
        if let item = f.rows.first?.item {
            var r = Review()
            r.items = [item]
            r.running = [.python]
            #expect(r.rows()[0].state == .blocked)
        }
    }
}

@Test func onlyListedSimulatorKeychainsAtExactPath() throws {
    let f = try Fixture()
    var list = [[String: Any]]()
    for i in 0...4 {
        let id = UUID().uuidString
        let path = Rule.devices + "/" + id
        try f.file(path + "/device.plist")
        if i == 1 {
            try f.link("Work", path + "/data/Library/Keychains")
        } else {
            try f.file(path + (i == 2 ? "/wrong" : "/data/Library") + "/Keychains/login.db")
        }
        if i == 3 { try f.file(path + "/data/private.pem") }
        if i != 4 {
            list.append([
                "udid": id, "dataPath": f.home + "/" + path + "/data", "isAvailable": true, "state": "Shutdown",
                "name": "Example",
            ])
        }
    }
    f.config.inventory?.devices = try JSONSerialization.data(withJSONObject: ["devices": ["ios": list]])
    f.scan()
    #expect(f.rows.count == 1)
    #expect(f.rows.first?.item.reason == "Its apps, test data and saved logins are deleted for good")
}

@Test func exactHomeProtectionsAndPackageHeaders() throws {
    let f = try Fixture()
    for relative in [
        "Library/Keychains/login.keychain-db", ".gem/credentials", ".cargo/credentials.toml", ".cargo/bin/tool",
        ".android/adbkey.pub", ".gradle/init.d/init.gradle", "Library/Developer/Xcode/UserData/KeyBindings/a",
        ".m2/settings.xml", ".pub-cache/credentials.json", ".npmrc", ".docker/config.json",
    ] {
        #expect(!Guardrail.permits(f.home + "/" + relative, home: f.home))
    }
    let root = Rule.derivedRoot + "/Example-" + String(repeating: "a", count: 28)
    try f.file(root + "/Build/security/credentials.h")
    try f.file(root + "/Build/credentials/definitions.h")
    try f.file(root + "/Build/test.pem")
    try f.file("Library/Caches/pip/cert.pem")
    try f.file("Library/Developer/Xcode/UserData/Previews/private.pem")
    f.scan()
    #expect(f.rows.count == 2)
    #expect(f.row(root)?.state == .unknown)
}

@Test func dockerUnprovenIsShownAndNeverCounted() throws {
    let f = try Fixture()
    f.config.inventory = Inventory(dockerUnavailable: true)
    f.scan()
    #expect(f.issues.contains(.unavailable("Can't confirm that Docker runs on this Mac")))
    #expect(f.rows.isEmpty)
}

@Test func newlyInitializedGitWithoutIndex() throws {
    let f = try Fixture()
    try f.file("Work/Package.swift")
    try f.file("Work/.build/output")
    try f.file("Work/.gitignore", ".build/\n")
    try f.git(["init", "--quiet", "--template="])
    f.config.inventory?.git = { LocalTools.gitStatus($0, $1) }
    f.scan()
    #expect(f.row("Work/.build")?.state == .ready)
}
