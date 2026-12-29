import Foundation

extension Scan {
    func scanAndroid() {
        if let base = path(Rule.gradleRoot, custom: input.environment["GRADLE_USER_HOME"]) {
            for dir in children(base + "/caches", .android) {
                let key = dir.path.leaf
                if key.matches("^modules-[0-9]+$") {
                    offer(
                        .libraries, dir.path, name: "Gradle libraries, " + key,
                        reason: "Some old libraries may no longer be online")
                } else if key.matches(
                    "^(?:[0-9]+(?:\\.[0-9]+)+(?:-rc-[0-9]+)?|build-cache-[0-9]+|jars-[0-9]+|transforms(?:-[0-9]+)?)$")
                {
                    cacheDates[key] = offer(.gradle, dir.path, name: "Gradle cache, " + key, newestInside: true)
                }
            }
            for dir in children(base + "/wrapper/dists", .android) {
                let name = dir.path.leaf
                let refs = references[name] ?? []
                let standard = name.matches("^gradle-[0-9]+(?:\\.[0-9]+){0,2}-(?:bin|all)$")
                let version = name.split(separator: "-").dropFirst().first.map(String.init) ?? ""
                let known = (refs.compactMap(\.date) + [cacheDates[version]].compactMap { $0 }).max()
                let cacheMissing = (try? Directory.at(base + "/caches/" + version)) == nil
                let incomplete = (!cacheMissing && cacheDates[version] == nil) || refs.contains { $0.date == nil }
                let use = incomplete && known.map({ input.now.timeIntervalSince($0) >= 14 * 86400 }) != false ? nil : known
                let custom = !standard || refs.contains(where: \.custom)
                let note = refs.first.map { "Used by \($0.name). Gradle downloads it again." }
                offer(
                    .wrapper, dir.path, name: name, reliable: use, reason: custom ? "Custom Gradle distribution" : nil,
                    note: custom ? nil : note, newestInside: refs.isEmpty && cacheMissing)
            }
            offer(.jdk, base + "/jdks", reason: "A project may require a specific Java version")
        }
        if let base = path(Rule.sdkRoot, custom: input.environment["ANDROID_HOME"] ?? input.environment["ANDROID_SDK_ROOT"]) {
            for rule in Rule.sdk {
                guard case .sdk(let kind) = rule.evidence else { continue }
                let folder = base + "/" + kind
                var versions = kind == "ndk-bundle" ? [directory(folder, .android)].compactMap { $0 } : children(folder, .android)
                if kind == "system-images" {
                    for _ in 0..<2 { versions = versions.flatMap { children($0.path, .android) } }
                }
                for dir in versions where dir.file("source.properties") || dir.file("package.xml") {
                    let version = dir.path.dropFirst(folder.count).split(separator: "/").joined(separator: " · ")
                    offer(
                        rule, dir.path, name: rule.name + " " + version, reason: "A project or emulator may need it",
                        managed: true)
                }
            }
        }
        for avd in children(home + "/.android/avd", .android) where avd.path.hasSuffix(".avd") && avd.file("config.ini") {
            offer(
                .avd, avd.path, name: "Emulator, " + String(avd.path.leaf.dropLast(4)), reason: "Contains apps and test data",
                managed: true)
        }
        let editors: Set<String>?
        if let inventory = input.inventory { editors = inventory.installedEditors } else { editors = LocalTools.editors(home) }
        guard let editors else { return }
        for vendor in ["Google", "JetBrains"] {
            let base = home + "/Library/Caches/" + vendor
            guard let dir = directory(base, .android), let names = try? dir.names() else { continue }
            for name in names
            where name.matches(
                "^(AndroidStudio(?:Preview)?|IntelliJIdea|IdeaIC|WebStorm|PhpStorm|RubyMine|GoLand|CLion|PyCharm(?:CE)?|Rider|DataGrip|DataSpell|RustRover)20[0-9]{2}(\\.[0-9]+)+$"
            ) && !editors.contains(name) {
                for child in Rule.editorChildren {
                    offer(
                        .editor, base + "/" + name + "/" + child, name: name + " " + child, reason: "From an older editor version"
                    )
                }
            }
        }
    }
}
