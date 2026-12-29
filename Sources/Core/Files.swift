import Darwin
import Foundation

enum Failure: Error { case absent, protected, denied, changed, cancelled }

extension String {
    var leaf: String { String(split(separator: "/").last ?? "") }
    var parent: String { String(prefix(upTo: lastIndex(of: "/") ?? startIndex)) }
    func inside(_ path: String) -> Bool {
        lowercased().hasPrefix(path.lowercased() + "/")
    }
    func matches(_ pattern: String) -> Bool { range(of: pattern, options: .regularExpression) != nil }
}

extension stat {
    var directory: Bool { st_mode & S_IFMT == S_IFDIR }
    var regular: Bool { st_mode & S_IFMT == S_IFREG }
    var link: Bool { st_mode & S_IFMT == S_IFLNK }
    var modified: Date { Date(timeIntervalSince1970: Double(st_mtimespec.tv_sec) + Double(st_mtimespec.tv_nsec) / 1e9) }
    var allocated: Int64 { st_blocks * 512 }
    var cloud: Bool { st_flags & UInt32(SF_DATALESS) != 0 }
}

// Hold a directory descriptor while enumerating. Every component is checked,
// including the root of a custom location. Never resolve symbolic links.
final class Directory {
    let fd: Int32
    let info: stat
    let path: String
    deinit { close(fd) }

    static func error() -> Failure {
        switch errno {
        case ENOENT, ENOTDIR: .absent
        case ELOOP, EXDEV: .protected
        default: .denied
        }
    }

    private init(fd: Int32, path: String, device: dev_t?) throws {
        guard fd >= 0 else { throw Self.error() }
        var s = stat()
        guard fstat(fd, &s) == 0, s.directory, !s.cloud, device == nil || s.st_dev == device else {
            close(fd)
            throw Failure.protected
        }
        self.fd = fd
        self.path = path
        info = s
    }

    static func at(_ path: String) throws -> Directory {
        guard path.hasPrefix("/"), !path.contains("//"), !path.utf8.contains(0) else { throw Failure.protected }
        var current = try Directory(fd: open("/", O_RDONLY | O_DIRECTORY | O_CLOEXEC), path: "", device: nil)
        for component in path.split(separator: "/") {
            current = try current.child(String(component))
        }
        return current
    }

    func child(_ name: String) throws -> Directory {
        let s = try metadata(name)
        guard s.directory, !s.cloud, s.st_dev == info.st_dev else { throw Failure.protected }
        let result = try Directory(
            fd: openat(fd, name, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW), path: path + "/" + name, device: info.st_dev)
        guard s.st_ino == result.info.st_ino else { throw Failure.changed }
        return result
    }

    func metadata(_ name: String) throws -> stat {
        guard name != ".", name != "..", !name.contains("/"), !name.utf8.contains(0) else { throw Failure.protected }
        var value = stat()
        guard fstatat(fd, name, &value, AT_SYMLINK_NOFOLLOW) == 0 else { throw Self.error() }
        return value
    }

    func names() throws -> [String] {
        let copy = openat(fd, ".", O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard copy >= 0 else { throw Failure.denied }
        guard let stream = fdopendir(copy) else {
            close(copy)
            throw Failure.denied
        }
        defer { closedir(stream) }
        var result = [String]()
        while true {
            if Task.isCancelled { throw Failure.cancelled }
            errno = 0
            guard let entry = readdir(stream) else {
                guard errno == 0 else { throw Failure.denied }
                break
            }
            let length = Int(entry.pointee.d_namlen)
            let name = withUnsafeBytes(of: &entry.pointee.d_name) { String(bytes: $0.prefix(length), encoding: .utf8) }
            guard let name else { throw Failure.protected }
            if name != ".", name != ".." { result.append(name) }
        }
        return result
    }

    func file(_ name: String) -> Bool {
        guard let s = try? metadata(name) else { return false }
        return s.regular && !s.cloud && s.st_dev == info.st_dev
    }

    // Called only for allow-listed tool metadata, never for discovered content.
    func read(_ name: String) -> Data? {
        guard file(name) else { return nil }
        let file = openat(fd, name, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        guard file >= 0 else { return nil }
        let handle = FileHandle(fileDescriptor: file, closeOnDealloc: true)
        defer { try? handle.close() }
        var s = stat()
        guard fstat(file, &s) == 0, s.regular, !s.cloud, s.st_nlink == 1, s.st_dev == info.st_dev, s.st_size <= 1_048_576 else {
            return nil
        }
        return try? handle.read(upToCount: Int(s.st_size))
    }

    func json(_ name: String) -> [String: Any]? {
        guard let data = read(name) else { return nil }
        return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }

    func plist(_ name: String) -> [String: Any]? {
        guard let data = read(name) else { return nil }
        return try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
    }

    func privateBytes(_ name: String) -> Int64? {
        var attributes = attrlist()
        attributes.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
        attributes.forkattr = UInt32(ATTR_CMNEXT_PRIVATESIZE)
        var buffer = (UInt32(0), UInt32(0), UInt32(0))
        let status = getattrlistat(fd, name, &attributes, &buffer, 12, UInt(FSOPT_ATTR_CMN_EXTENDED | FSOPT_NOFOLLOW))
        guard status == 0, buffer.0 == 12 else { return nil }
        return withUnsafeBytes(of: buffer) { $0.loadUnaligned(fromByteOffset: 4, as: Int64.self) }
    }
}

enum Guardrail {
    static let excluded: Set<String> = [
        ".git", ".hg", ".svn", ".ssh", ".gnupg", ".claude", ".codex", ".cursor", ".cursor-server", ".copilot",
        ".gem", ".docker", ".colima", ".lima", ".orbstack", ".minikube", ".ollama", ".lmstudio", ".trash",
        "localhistory", "cloudstorage", "mobile documents", "icloud drive", "claude", "cursor",
        "cursor-agent", "github-copilot", "codeium", ".windsurf", ".aws", ".kube",
    ]

    static func forbidden(_ n: String) -> Bool {
        excluded.contains(n) || n.hasPrefix("dropbox") || n.hasSuffix(".icloud")
            || n.hasSuffix(".pvm") || n.hasSuffix(".utm") || n.hasSuffix(".vmwarevm")
    }

    static func privateName(_ n: String) -> Bool {
        n.hasPrefix(".env") || n.contains(".tfstate")
            || [".jks", ".keystore", ".p12", ".pfx", ".pem", ".key"].contains(where: n.hasSuffix)
    }

    static func permits(_ path: String, home: String, project: Bool = false) -> Bool {
        guard path.inside(home), !path.contains("//"), !path.utf8.contains(0) else { return false }
        let parts = path.dropFirst(home.count + 1).lowercased().split(separator: "/").map(String.init)
        guard !parts.isEmpty, !parts.contains(where: { $0 == "." || $0 == ".." || forbidden($0) || privateName($0) }) else {
            return false
        }
        let relative = parts.joined(separator: "/")
        let protected = [
            "library/keychains", ".cargo/bin", ".gradle/gradle.properties", ".gradle/init.d",
            ".android/debug.keystore", ".npmrc", ".m2/settings.xml", ".pub-cache/credentials.json",
            "library/application support/dart/pub-credentials.json", ".config/dart/pub-credentials.json",
            ".netrc", "library/developer/xcode/userdata/keybindings",
        ]
        if protected.contains(where: { relative == $0 || relative.hasPrefix($0 + "/") })
            || relative.hasPrefix(".cargo/credentials") || relative.hasPrefix(".android/adbkey")
            || (relative.hasPrefix("library/developer/xcode/userdata/") && parts.dropFirst(4).first != "previews")
        {
            return false
        }
        if parts.count == 1 && ["library", "documents", "desktop", "downloads", "applications"].contains(parts[0]) {
            return false
        }
        if project
            && (parts[0] == "library" || [".cargo", ".gradle", ".npm", ".android", ".m2", ".pub-cache"].contains(parts[0])
                || parts.contains("node_modules"))
        {
            return false
        }
        return true
    }

    static func release(_ name: String, inRelease: Bool) -> Bool {
        name == "mapping.txt" || [".aab", ".ipa", ".xcarchive", ".symbols"].contains(where: name.hasSuffix)
            || (name.hasSuffix(".apk") && (name.contains("release") || inRelease))
    }
}

struct Measure {
    var bytes: Int64 = 0
    var unique: Int64? = 0
    var links = Set<ino_t>()
    var newest = Date.distantPast
    var release = false
    var sensitive: String?
    var signature = 0
    var omission: String?
    private var root = ""
    private var uvTag = false
    private var ndkMatches = false

    private mutating func reject(_ reason: String, _ relative: String, _ s: stat) throws -> Never {
        let type = s.directory ? "directory" : s.link ? "link" : s.regular ? "file" : "special"
        omission = "\(reason) · \(relative) · \(type) · \(s.st_size) bytes"
        throw Failure.protected
    }

    mutating func add(_ s: stat, name: String) {
        newest = max(newest, s.modified)
        var hash = Hasher()
        hash.combine(name)
        hash.combine(s.st_ino)
        hash.combine(s.st_ctimespec.tv_sec)
        hash.combine(s.st_ctimespec.tv_nsec)
        hash.combine(s.st_size)
        signature ^= hash.finalize()
    }

    mutating func walk(_ dir: Directory, rule: Rule, counted: Set<ino_t>, relative: String = "", releasePath: Bool = false) throws
    {
        if Task.isCancelled { throw Failure.cancelled }
        guard relative.utf8.count < 3072, relative.lazy.filter({ $0 == "/" }).prefix(128).count < 128 else {
            throw Failure.protected
        }
        if relative.isEmpty {
            root = dir.path
            uvTag = rule.name == "uv" && dir.file("CACHEDIR.TAG")
            ndkMatches = rule.matchesNDK(dir)
        }
        add(dir.info, name: dir.path.leaf)
        bytes += dir.info.allocated
        let entries = try dir.entries()
        let names = entries.map(\.name)
        let copies =
            rule.name == "Swift build"
            ? ["checkouts", "repositories"]
            : rule.name == Rule.derived.name
                ? ["SourcePackages/checkouts", "SourcePackages/repositories"]
                : rule.name == "Cargo" && dir.path.contains("/.cargo/git/checkouts/") ? [""] : []
        let repositoryCopy = copies.contains { $0.isEmpty || relative.hasPrefix($0 + "/") }
        if names.contains("HEAD") && names.contains("objects") && names.contains("refs") && !repositoryCopy {
            throw Failure.protected
        }
        for entry in entries {
            if Task.isCancelled { throw Failure.cancelled }
            let name = entry.name
            let n = name.lowercased()
            let s = entry.info
            guard s.st_dev == dir.info.st_dev, !s.cloud else { throw Failure.protected }
            if n == ".git" {
                let marker = uvTag && name == ".git" && s.regular && s.st_size == 0 && relative.matches("^sdists-v[0-9]+$")
                if !repositoryCopy && !marker { try reject("Nested Git repository", relative + "/.git", s) }
            } else if Guardrail.forbidden(n) {
                try reject("Protected name", relative + "/" + name, s)
            }
            if n == "keychains", case .deviceSet = rule.evidence,
                !(relative == "data/Library" && name == "Keychains" && s.directory && UUID(uuidString: root.leaf) != nil)
            {
                try reject("Unexpected Keychains location", relative + "/" + name, s)
            }
            if Guardrail.privateName(n) {
                if rule.policy == .output {
                    if ![".env.example", ".env.sample", ".env.template"].contains(n) { sensitive = name }
                } else if !rule.acceptsPrivateName(
                    root: root, parent: relative, name: name, regular: s.regular, ndkMatches: ndkMatches)
                {
                    try reject("Private name", relative + "/" + name, s)
                }
            }
            if rule.policy == .output && Guardrail.release(n, inRelease: releasePath) { release = true }
            if s.directory {
                let next = relative.isEmpty ? name : relative + "/" + name
                try walk(
                    dir.child(name), rule: rule, counted: counted, relative: next,
                    releasePath: releasePath || n.contains("release"))
            } else {
                add(s, name: name)
                if s.link { continue }
                guard s.regular else { throw Failure.protected }
                if s.st_nlink > 1 && (counted.contains(s.st_ino) || !links.insert(s.st_ino).inserted) { continue }
                bytes += s.allocated
                if s.allocated > 0, unique != nil {
                    if let size = entry.unique ?? dir.privateBytes(name) { unique? += size } else { unique = nil }
                }
            }
        }
        var final = stat()
        guard fstat(dir.fd, &final) == 0, final.st_mtimespec.tv_sec == dir.info.st_mtimespec.tv_sec,
            final.st_mtimespec.tv_nsec == dir.info.st_mtimespec.tv_nsec
        else { throw Failure.changed }
    }
}
