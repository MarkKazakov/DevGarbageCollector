import Foundation

enum Group: String, CaseIterable, Sendable {
    case projects = "Projects"
    case xcode = "Xcode and simulators"
    case android = "Android"
    case packages = "Package downloads"
    case docker = "Docker"

    var line: String {
        switch self {
        case .projects: "Build files and downloaded packages. Your code stays."
        case .xcode: "Build data, device files and virtual devices."
        case .android: "Gradle caches, SDK versions and emulators."
        case .packages: "Copies kept by package managers."
        case .docker: "Build cache and unused images. Containers and volumes stay."
        }
    }
}

enum Tool: String, Sendable, CaseIterable {
    case xcode = "Xcode"
    case simulator = "Simulator"
    case gradle = "Gradle"
    case studio = "Android Studio"
    case emulator = "Android Emulator"
    case editor = "JetBrains IDE"
    case node = "Node.js"
    case cargo = "Cargo"
    case dart = "Dart"
    case go = "Go"
    case pods = "CocoaPods"
    case python = "Python"
    case brew = "Homebrew"
    case maven = "Maven"
    case swift = "Swift"
    case bun = "Bun"
    case java = "Java"
}

// The only catalog. Routes describe future consequences for the review UI.
// There is deliberately no operation associated with a route.
enum Route: Sendable { case rebuild, folderReview, toolReview }
enum Evidence: Sendable {
    case project(String, any: [String], all: [String] = [])
    case derived, device, preview, archive, runtime, deviceSet
    case gradleCache, wrapper, jdks
    case sdk(String)
    case avd, editor
    case download([String])
    case docker(String)
}
enum Policy: Sendable { case output, dependency, shared, dated, check }

struct Rule: Sendable {
    let name: String
    let group: Group
    let evidence: Evidence
    let policy: Policy
    let route: Route
    let tools: Set<Tool>
    let what: String
    let after: String

    init(
        _ name: String, _ group: Group, _ evidence: Evidence, _ policy: Policy,
        _ tools: Set<Tool>, _ what: String, _ after: String, route: Route? = nil
    ) {
        self.name = name
        self.group = group
        self.evidence = evidence
        self.policy = policy
        self.route = route ?? (policy == .check ? .folderReview : .rebuild)
        self.tools = tools
        self.what = what
        self.after = after
    }

    static let nodeLocks = ["package-lock.json", "npm-shrinkwrap.json", "yarn.lock", "pnpm-lock.yaml", "bun.lockb", "bun.lock"]
    static let gradleFiles = ["build.gradle", "build.gradle.kts", "settings.gradle", "settings.gradle.kts"]
    static let platforms = ["iOS", "watchOS", "tvOS", "visionOS"]
    static let modules = [
        "ModuleCache.noindex", "CompilationCache.noindex", "SDKExplicitPrecompiledModules", "SDKStatCaches.noindex",
        "SymbolCache.noindex",
    ]
    static let editorChildren = ["caches", "index"]
    static let derivedRoot = "Library/Developer/Xcode/DerivedData"
    static let devices = "Library/Developer/CoreSimulator/Devices"
    static let xcodeRoot = "Library/Developer/Xcode"
    static let gradleRoot = ".gradle"
    static let sdkRoot = "Library/Android/sdk"

    static let projects: [Rule] = {
        let rebuild = "Your code stays. The next build takes longer."
        return [
            Rule(
                "Node packages", .projects, .project("node_modules", any: ["package.json"]), .dependency, [.node, .bun],
                "Dependencies installed for this project.", "Your code stays. Install the packages again before working."),
            Rule(
                "Gradle build", .projects, .project("build", any: gradleFiles), .output, [.studio, .gradle],
                "Files Gradle produced for this project.", rebuild),
            Rule(
                "Gradle workspace", .projects, .project(".gradle", any: gradleFiles), .output, [.studio, .gradle],
                "Local Gradle build state.", rebuild),
            Rule(
                "Flutter build", .projects, .project("build", any: ["pubspec.yaml"]), .output, [.dart, .studio, .gradle],
                "Files Flutter produced for this project.", rebuild),
            Rule(
                "Dart tools", .projects, .project(".dart_tool", any: ["pubspec.yaml"]), .output, [.dart, .studio],
                "Local Dart package and build state.", rebuild),
            Rule(
                "Pods", .projects, .project("Pods", any: ["Podfile"], all: ["Podfile.lock"]), .dependency, [.xcode, .pods],
                "Dependencies installed by CocoaPods.", "Your code stays. Run pod install again."),
            Rule(
                "Swift build", .projects, .project(".build", any: ["Package.swift"]), .dependency, [.xcode, .swift],
                "Swift package checkouts and build files.", rebuild),
            Rule(
                "Compiled packages", .projects, .project("target", any: ["Cargo.toml", "pom.xml"]), .output, [.cargo, .maven],
                "Build output from Cargo or Maven.", rebuild),
            Rule(
                "Python environment", .projects, .project(".venv", any: ["pyproject.toml", "requirements.txt"]), .check,
                [.python], "A local Python environment.", "Recreate it and install dependencies. Local changes may be lost."),
        ]
            + [".next", ".nuxt", ".turbo"].map {
                Rule(
                    $0, .projects, .project($0, any: ["package.json"]), .output, [.node, .bun], "Generated web build files.",
                    rebuild)
            }
    }()

    static let derived = Rule(
        "Build data", .xcode, .derived, .dependency, [.xcode, .swift], "Build products and indexes Xcode keeps in DerivedData.",
        "Xcode rebuilds them. The next build takes longer.")
    static let module = Rule(
        "Shared Xcode cache", .xcode, .derived, .shared, [.xcode, .swift], "Compiled modules and indexes shared by projects.",
        "The next build takes longer.")
    static let device = Rule(
        "Device support", .xcode, .device, .shared, [.xcode], "Files Xcode copies from a connected device.",
        "Xcode copies them again when you reconnect the device.")
    static let previews = Rule(
        "SwiftUI previews", .xcode, .preview, .shared, [.xcode], "Files behind live previews.",
        "Xcode regenerates previews when next opened.")
    static let archive = Rule(
        "App archive", .xcode, .archive, .check, [.xcode], "A released build and its debugging symbols.",
        "Needed to read crash reports from released versions. The exact build cannot be recreated.")
    static let simulator = Rule(
        "Simulator", .xcode, .deviceSet, .check, [.xcode, .simulator], "A virtual Apple device.",
        "Its apps, test data and saved logins are deleted for good.", route: .toolReview)
    static let runtime = Rule(
        "Simulator system", .xcode, .runtime, .check, [.xcode, .simulator], "A system image Xcode uses for simulators.",
        "You may need to download the system again. A duplicate may affect the working copy.", route: .toolReview)
    static let gradle = Rule(
        "Gradle cache", .android, .gradleCache, .dated, [.gradle, .studio], "Cached Gradle build results.",
        "The next Gradle build takes longer.")
    static let libraries = Rule(
        "Gradle libraries", .android, .gradleCache, .check, [.gradle, .studio], "Local copies of downloaded libraries.",
        "Some older libraries may no longer be online.")
    static let wrapper = Rule(
        "Gradle distribution", .android, .wrapper, .dated, [.gradle, .studio], "A downloaded copy of Gradle.",
        "A project that needs it downloads it again.")
    static let jdk = Rule(
        "Gradle JDKs", .android, .jdks, .check, [.gradle, .studio], "Java kits Gradle downloaded.",
        "Some projects require a specific kit.")
    static let sdk: [Rule] = ["ndk", "ndk-bundle", "platforms", "build-tools", "system-images"].map {
        Rule(
            $0 == "ndk" ? "NDK" : $0, .android, .sdk($0), .check, [.gradle, .studio, .emulator],
            "A component of the Android SDK.", "A project or emulator may require this version. Reinstall it with SDK Manager.",
            route: .toolReview)
    }
    static let avd = Rule(
        "Android emulator", .android, .avd, .check, [.studio, .emulator], "A virtual Android device.",
        "Its apps and data would be permanently lost.", route: .toolReview)
    static let editor = Rule(
        "Old editor cache", .android, .editor, .check, [.editor, .studio], "Indexes from an older editor. Local History stays.",
        "That version would need to build its indexes again.")
    static func cache(_ name: String, _ paths: [String], _ tools: Set<Tool>) -> Rule {
        Rule(
            name, .packages, .download(paths), .shared, tools, "Cached copies kept by \(name).",
            "\(name) fetches or builds them again when needed.")
    }
    static let downloads = [
        cache("npm", [".npm/_cacache"], [.node]),
        cache("Yarn", ["Library/Caches/Yarn", ".yarn/berry/cache"], [.node]),
        cache("pnpm", ["Library/pnpm/store"], [.node]),
        cache("Bun", [".bun/install/cache"], [.bun]),
        cache("CocoaPods", ["Library/Caches/CocoaPods"], [.pods, .xcode]),
        cache("Swift packages", ["Library/Caches/org.swift.swiftpm"], [.swift, .xcode]),
        cache("Homebrew", ["Library/Caches/Homebrew"], [.brew]),
        cache("pip", ["Library/Caches/pip"], [.python]),
        cache("uv", [".cache/uv", "Library/Caches/uv"], [.python]),
        cache("Cargo", [".cargo/registry/cache", ".cargo/registry/src", ".cargo/git/checkouts"], [.cargo]),
        cache("Go", ["Library/Caches/go-build", "go/pkg/mod"], [.go]),
        cache("Flutter and Dart", [".pub-cache/hosted"], [.dart]),
        Rule(
            "Maven", .packages, .download([".m2/repository"]), .check, [.maven, .gradle], "Local Maven repository.",
            "Packages built only on this Mac may not be available elsewhere."),
    ]
    // The file is tool metadata, never project code. Both fields must agree
    // with the exact version being measured before accepting pip's certificate.
    func matchesNDK(_ dir: Directory) -> Bool {
        guard case .sdk("ndk") = evidence, dir.path.parent.leaf == "ndk",
            dir.path.leaf.matches("^[0-9]+(\\.[0-9]+)+$"),
            let data = dir.read("source.properties"), let text = String(data: data, encoding: .utf8)
        else { return false }
        var fields = [String: String]()
        for line in text.split(whereSeparator: \.isNewline) {
            let pair = line.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            if pair.count == 2 { fields[pair[0]] = pair[1] }
        }
        return fields["Pkg.Desc"] == "Android NDK" && fields["Pkg.Revision"] == dir.path.leaf
    }

    func acceptsPrivateName(root: String, parent: String, name: String, regular: Bool, ndkMatches: Bool) -> Bool {
        if policy == .dependency || group == .packages && policy == .shared { return true }
        if case .gradleCache = evidence, root.parent.leaf == "caches", root.leaf.matches("^[0-9]+(\\.[0-9]+)+$") {
            if regular && parent == "cc-keystore" && name == "gradle.keystore" { return true }
            return parent.matches("^transforms/[0-9a-f]{32}/transformed(/.*)?$")
        }
        return regular && ndkMatches && name == "cacert.pem"
            && parent.matches("^toolchains/llvm/prebuilt/[^/]+/python3/lib/python3\\.[0-9]+/site-packages/pip/_vendor/certifi$")
    }

    static let docker = [
        Rule(
            "Build cache", .docker, .docker("Build Cache"), .shared, [], "Intermediate steps Docker can reuse.",
            "The next Docker build takes longer."),
        Rule(
            "Unused images", .docker, .docker("Images"), .check, [], "Space Docker reports reclaimable from unused images.",
            "Local images must be built again. Public images can be downloaded.", route: .toolReview),
    ]
}
