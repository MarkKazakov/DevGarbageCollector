import Foundation
import Testing

@testable import ReviewCore

@Test func appleInventoryAndProtectedUserData() throws {
    let f = try Fixture()
    let x = Rule.xcodeRoot
    let old = x + "/iOS DeviceSupport/17.9 (A)"
    let new = x + "/iOS DeviceSupport/iPhone14,2 17.10 (B)"
    for path in [
        old, new, x + "/watchOS DeviceSupport/9.1", x + "/UserData/KeyBindings",
        x + "/UserData/Previews", x + "/UserData/Provisioning Profiles", x + "/DerivedData/ModuleCache.noindex",
    ] {
        try f.file(path + "/file")
    }
    try f.file(x + "/Archives/2025-01-02/App.xcarchive/Info.plist")
    let derived = "Custom/Demo-" + String(repeating: "a", count: 28)
    try f.file(
        derived + "/info.plist",
        "<plist version=\"1.0\"><dict><key>WorkspacePath</key><string>" + f.home + "/Work/App.xcodeproj</string></dict></plist>")
    try f.file("Custom/not-a-project/file")
    try f.file("Work/code.swift")
    f.config.customDerived = f.home + "/Custom"
    f.scan()
    #expect(f.row(old)?.state == .ready)
    #expect(f.row(new)?.state == .check)
    #expect(f.rows.filter { $0.state == .check }.count == 3)
    #expect(f.row(derived)?.state == .ready)
    #expect(f.rows.count == 6)
    f.config.roots = []
    f.scan()
    #expect(f.row(derived)?.state == .unknown)
    f.config.customDerived = f.home
    f.scan()
    #expect(f.row(derived) == nil)
}

@Test func simulatorSystemsAreNeverReady() throws {
    let f = try Fixture()
    let id = UUID().uuidString
    let path = Rule.devices + "/" + id
    try f.file(path + "/device.plist")
    let info: [String: Any] = [
        "udid": id, "dataPath": f.home + "/" + path + "/data", "isAvailable": false, "name": "Test", "state": "Shutdown",
    ]
    f.config.inventory?.devices = try JSONSerialization.data(withJSONObject: ["devices": ["ios": [info]]])
    f.config.inventory?.systems = Data("{}".utf8)
    f.scan()
    #expect(f.rows.first?.item.unavailableSimulator == true)
    let runtime: [String: Any] = [
        "identifier": UUID().uuidString, "runtimeIdentifier": "ios", "sizeBytes": 4096, "state": "Unusable", "deletable": true,
    ]
    f.config.inventory?.systems = try JSONSerialization.data(withJSONObject: ["r": runtime])
    f.scan()
    #expect(f.row(path)?.item.reason == "Its simulator system isn't loaded")
    #expect(f.rows.count == 2)
    #expect(f.rows.allSatisfy { $0.state == .check && !$0.selected })
}

@Test func gradleLocationsWrappersAndAndroid() throws {
    let f = try Fixture()
    f.config.environment = ["GRADLE_USER_HOME": f.home + "/Tools/Gradle", "ANDROID_HOME": f.home + "/sdk"]
    for part in [
        "caches/8.1", "caches/jars-4", "caches/build-cache-1", "caches/transforms-3", "caches/modules-2", "caches/unknown",
        "jdks", "init.d", "wrapper/dists/gradle-8.1-bin", "wrapper/dists/other", "wrapper/dists/gradle-7.1-all",
    ] {
        try f.file("Tools/Gradle/" + part + "/file")
    }
    for file in [
        "Tools/Gradle/gradle.properties", ".android/debug.keystore", ".android/adbkey", ".m2/settings.xml", ".cargo/credentials",
        ".npmrc", ".docker/config.json", ".gradle/caches/9.1/a",
    ] { try f.file(file) }
    try f.file("Work/gradle/wrapper/gradle-wrapper.properties", "distributionUrl=https\\://custom.invalid/gradle-7.1-all.zip")
    for name in [
        "ndk/22", "ndk-bundle", "platforms/android-33", "build-tools/32.1", "system-images/android-33/google/arm64", "cmake/1.2",
    ] {
        try f.file("sdk/" + name + "/source.properties")
    }
    try f.file("sdk/ndk/missing-proof/file")
    try f.file(".android/avd/Pixel.avd/config.ini")
    f.scan()
    #expect(f.rows.count == 15)
    #expect(f.rows.filter(\.selected).count == 5)
    #expect(f.row("Tools/Gradle/wrapper/dists/gradle-7.1-all")?.state == .check)
    #expect(f.row("Tools/Gradle/wrapper/dists/gradle-8.1-bin")?.state == .ready)
    #expect(f.row("sdk/ndk/22")?.state == .check)
    #expect(f.row("sdk/cmake/1.2") == nil)
    try f.fm.setAttributes(
        [.modificationDate: f.config.now.addingTimeInterval(-300)], ofItemAtPath: f.home + "/Tools/Gradle/caches/8.1/file")
    f.scan()
    #expect(f.row("Tools/Gradle/wrapper/dists/gradle-8.1-bin")?.state == .recent)
}

@Test func editorChildrenRequireReliableInventory() throws {
    let f = try Fixture()
    for path in [
        "Library/Caches/Google/AndroidStudio2024.1", "Library/Caches/JetBrains/PhpStorm2023.2",
        "Library/Application Support/JetBrains/PhpStorm2023.2",
    ] {
        for child in ["LocalHistory", "caches", "index", "tmp", "preferences"] { try f.file(path + "/" + child + "/entry") }
    }
    f.config.inventory?.installedEditors = ["AndroidStudio2024.1"]
    f.scan()
    #expect(f.rows.count == 2)
    #expect(f.rows.allSatisfy { $0.state == .check && $0.id.contains("/Caches/JetBrains/") })
    f.config.inventory?.installedEditors = nil
    f.scan()
    #expect(f.rows.isEmpty)
}

@Test func packagePathsAndReferences() throws {
    let f = try Fixture()
    f.config.environment = ["npm_config_cache": f.home + "/npm-cache"]
    for r in Rule.downloads {
        if case .download(let paths) = r.evidence {
            for path in paths { try f.file(path + "/file") }
        }
    }
    try f.folder("npm-cache/_cacache/content-v2")
    try f.file("npm-cache/_logs/file")
    try f.file(".cocoapods/repos/master/file")
    f.scan()
    #expect(f.row("npm-cache/_cacache") == nil)
    #expect(f.row(".yarn/berry/cache")?.state == .unknown)
    #expect(f.row(".pub-cache/hosted")?.state == .unknown)
    #expect(f.row("Library/pnpm/store")?.enabled == false)
    #expect(f.row(".m2/repository")?.state == .check)
    #expect(f.row(".cocoapods/repos/master") == nil)
    try f.file("npm-cache/_cacache/index-v5/file")
    try f.file("Work/pubspec.yaml")
    try f.file("Work/package.json", #"{"packageManager":"yarn@4.1.0"}"#)
    f.scan()
    #expect(f.row("npm-cache/_cacache")?.state == .ready)
    #expect(f.row(".pub-cache/hosted")?.state == .ready)
    #expect(f.row(".yarn/berry/cache")?.state == .ready)
    #expect(f.row("npm-cache/_logs") == nil)
    #expect(f.rows.filter { $0.item.rule.name == "Cargo" }.count == 3)
    #expect(f.rows.filter { $0.item.rule.name == "Go" }.count == 2)
}

@Test func dockerOnlyTwoKinds() throws {
    let f = try Fixture()
    f.config.inventory?.docker = Data(
        """
        {"Type":"Build Cache","Reclaimable":"2.4GB (50%)"}
        {"Type":"Images","Reclaimable":"1.1GB (18%)"}
        {"Type":"Containers","Reclaimable":"12GB"}
        {"Type":"Local Volumes","Reclaimable":"4GB"}
        """.utf8)
    f.scan()
    #expect(f.rows.count == 2)
    #expect(Summary(f.rows).ready == 2_400_000_000)
    #expect(Summary(f.rows).check == 1_100_000_000)
    f.config.inventory = Inventory(offline: true)
    f.scan()
    #expect(f.issues.contains(.dockerOffline))
    #expect(f.rows.isEmpty)
}
