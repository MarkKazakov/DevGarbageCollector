import Darwin
import Foundation
import Security

struct Inventory: Sendable {
    var devices: Data?
    var systems: Data?
    var docker: Data?
    var offline = false
    var simulatorUnavailable = false
    var dockerUnavailable = false
    var installedEditors: Set<String>? = []
    var git: @Sendable (String, String) -> GitStatus = { _, _ in .uncertain }

    enum GitStatus { case ignored, unignored, tracked, uncertain }
}

// The production probes have no shell, PATH lookup, inherited tool options or input.
// Tests inject inventory instead. Never execute scripts from the user's environment.
enum LocalTools {
    static let developer = "/Applications/Xcode.app/Contents/Developer"
    static let git = developer + "/usr/bin/git"
    static let sim = "/Library/Developer/PrivateFrameworks/CoreSimulator.framework/Versions/A/Resources/bin/simctl"
    static let docker = "/Applications/Docker.app/Contents/Resources/bin/docker"

    static func trusted(_ path: String, requirement: String = "anchor apple") -> Bool {
        guard let parent = try? Directory.at(path.parent), parent.file(path.leaf) else { return false }
        var code: SecStaticCode?
        var req: SecRequirement?
        let flags = SecCSFlags(rawValue: 0)
        guard SecStaticCodeCreateWithPath(URL(filePath: path) as CFURL, flags, &code) == errSecSuccess,
            SecRequirementCreateWithString(requirement as CFString, flags, &req) == errSecSuccess,
            let code, let req
        else { return false }
        return SecStaticCodeCheckValidity(code, flags, req) == errSecSuccess
    }

    private static func run(
        _ path: String, _ arguments: [String], home: String = "/var/empty",
        env: [String: String] = [:]
    ) -> (Int32, Data)? {
        guard !Task.isCancelled else { return nil }
        let task = Process()
        let pipe = Pipe()
        task.executableURL = URL(filePath: path)
        task.arguments = arguments
        task.currentDirectoryURL = URL(filePath: "/")
        task.environment = env.merging(["PATH": "/usr/bin:/bin", "HOME": home, "DEVELOPER_DIR": developer, "LC_ALL": "C"]) {
            a, _ in a
        }
        task.standardInput = FileHandle.nullDevice
        task.standardError = FileHandle.nullDevice
        task.standardOutput = pipe
        do { try task.run() } catch { return nil }
        let fd = pipe.fileHandleForReading.fileDescriptor
        guard fcntl(fd, F_SETFL, O_NONBLOCK) == 0 else { return nil }
        let deadline = ContinuousClock.now + .seconds(5)
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 32768)
        while !Task.isCancelled && ContinuousClock.now < deadline && data.count <= 8_388_608 {
            let count = Darwin.read(fd, &buffer, buffer.count)
            if count > 0 {
                data.append(contentsOf: buffer.prefix(count))
            } else if count == 0 && !task.isRunning {
                return (task.terminationStatus, data)
            } else {
                usleep(3000)
            }
        }
        if task.isRunning { task.terminate() }  // Only this short-lived query process.
        return nil
    }

    static func gitStatus(_ repository: String, _ relative: String) -> Inventory.GitStatus {
        guard !relative.isEmpty, !relative.hasPrefix("/"), !relative.split(separator: "/").contains(".."),
            let repo = try? Directory.at(repository), let meta = try? repo.child(".git"),
            meta.file("HEAD"), meta.file("config"), (try? meta.child("objects")) != nil,
            (try? meta.metadata("commondir")) == nil, trusted(git)
        else { return .uncertain }
        do {
            guard try meta.metadata("index").regular else { return .uncertain }
        } catch Failure.absent {
            // A repository with an unborn branch may not have an index yet.
            guard (try? meta.metadata("packed-refs")) == nil,
                (try? meta.child("refs").child("heads").names().isEmpty) == true
            else { return .uncertain }
        } catch { return .uncertain }
        let common = [
            "-C", repository, "--no-pager", "--literal-pathspecs", "-c", "core.fsmonitor=false",
            "-c", "core.hooksPath=/dev/null", "-c", "core.untrackedCache=false",
            "-c", "core.excludesFile=/dev/null", "-c", "core.ignoreCase=true",
        ]
        let env = [
            "GIT_CONFIG_NOSYSTEM": "1", "GIT_CONFIG_GLOBAL": "/dev/null", "GIT_OPTIONAL_LOCKS": "0",
            "GIT_TERMINAL_PROMPT": "0", "GIT_NO_LAZY_FETCH": "1", "GIT_ALLOW_PROTOCOL": "",
            "GIT_WORK_TREE": repository, "GIT_DIR": repository + "/.git",
        ]
        guard let tracked = run(git, common + ["ls-files", "--cached", "-z", "--", relative], env: env),
            tracked.0 == 0
        else { return .uncertain }
        guard tracked.1.isEmpty else { return .tracked }
        // check-ignore accepts literal file arguments, but rejects --literal-pathspecs.
        guard
            let status = run(
                git, common.filter { $0 != "--literal-pathspecs" } + ["check-ignore", "-q", "--", "./" + relative + "/"], env: env
            )?.0
        else { return .uncertain }
        return status == 0 ? .ignored : status == 1 ? .unignored : .uncertain
    }

    static func apple(_ home: String) -> Inventory {
        var i = Inventory()
        guard
            (try? Directory.at(home + "/" + Rule.devices)) != nil
                || (try? Directory.at("/Library/Developer/CoreSimulator/Images")) != nil
        else { return i }
        guard trusted(sim), (try? Directory.at(developer)) != nil else {
            i.simulatorUnavailable = true
            return i
        }
        if case (0, let data)? = run(sim, ["runtime", "list", "--json"], home: home) { i.systems = data }
        if case (0, let data)? = run(sim, ["list", "devices", "--json"], home: home) { i.devices = data }
        i.simulatorUnavailable = i.systems == nil || i.devices == nil
        return i
    }

    static func engine(_ home: String, environment: [String: String]) -> Inventory {
        var i = Inventory()
        guard (try? Directory.at("/Applications/Docker.app")) != nil else {
            for parent in ["/usr/local/bin", "/opt/homebrew/bin", home + "/.docker/bin"] {
                if let folder = try? Directory.at(parent), (try? folder.metadata("docker")) != nil { i.dockerUnavailable = true }
            }
            return i
        }
        let socket = home + "/.docker/run/docker.sock"
        let host = "unix://" + socket
        // Explicit local socket and disposable config override all inherited settings.
        guard trusted(docker, requirement: "anchor apple generic and certificate leaf[subject.OU] = \"9BNSXJN65R\"") else {
            i.dockerUnavailable = true
            return i
        }
        do {
            let dir = try Directory.at(socket.parent)
            let s = try dir.metadata(socket.leaf)
            guard s.st_mode & S_IFMT == S_IFSOCK, s.st_uid == getuid(), s.st_dev == dir.info.st_dev else {
                i.dockerUnavailable = true
                return i
            }
        } catch Failure.absent {
            i.offline = true
            return i
        } catch {
            i.dockerUnavailable = true
            return i
        }
        guard let temp = dockerConfig, (try? Directory.at(temp).names().isEmpty) == true else {
            i.dockerUnavailable = true
            return i
        }
        if case (0, let data)? = run(
            docker, ["--host", host, "system", "df", "--format", "{{json .}}"],
            home: temp, env: ["DOCKER_CONFIG": temp])
        {
            i.docker = data
        } else {
            i.offline = true
        }
        return i
    }

    private static let dockerConfig: String? = {
        var template = "/private/tmp/devgc-docker.XXXXXX".utf8CString
        return template.withUnsafeMutableBufferPointer { buffer in
            guard let path = mkdtemp(buffer.baseAddress!) else { return nil }
            return String(cString: path)
        }
    }()

    static func editors(_ home: String) -> Set<String>? {
        var installed = Set<String>()
        func inspect(_ dir: Directory, depth: Int) throws {
            guard depth >= 0 else { throw Failure.denied }
            for name in try dir.names() where !name.hasPrefix(".") {
                let ide = name.matches(
                    "(?i)(Studio|JetBrains|IDEA|IntelliJ|Storm|PyCharm|CLion|Rider|GoLand|DataGrip|DataSpell|RubyMine|RustRover|Aqua)"
                )
                if name.hasSuffix(".app") {
                    if name == "JetBrains Toolbox.app" { continue }
                    let data = try? dir.child(name).child("Contents").child("Resources").json("product-info.json")
                    if let id = data?["dataDirectoryName"] as? String {
                        installed.insert(id)
                    } else if ide {
                        throw Failure.denied
                    }
                } else if depth > 0 && (try? dir.metadata(name))?.directory == true {
                    try inspect(dir.child(name), depth: depth - 1)
                }
            }
        }
        for (path, depth) in [
            ("/Applications", 1), (home + "/Applications", 1), (home + "/Library/Application Support/JetBrains/Toolbox/apps", 5),
        ] {
            do { try inspect(Directory.at(path), depth: depth) } catch Failure.absent { continue } catch { return nil }
        }
        return installed
    }
}
