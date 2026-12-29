import Foundation

extension Scan {
    func scanProjects() {
        var visited = Set<ino_t>()
        for root in input.roots.sorted(by: { $0.count < $1.count }) {
            guard !Task.isCancelled else { return }
            guard Guardrail.permits(root, home: home, project: true) else {
                emit(.issue(.projects, .unsafeRoot))
                continue
            }
            do {
                let folder = try Directory.at(root)
                var parent = root.parent
                var repos = [String]()
                while parent == home || parent.inside(home) {
                    let dir = try Directory.at(parent)
                    do {
                        _ = try dir.metadata(".git")
                        repos.append(parent)
                    } catch Failure.absent {}
                    parent = parent.parent
                }
                _ = try visit(folder, repos: repos, activity: nil, workspace: nil, visited: &visited)
            } catch Failure.absent { emit(.issue(.projects, .missing)) } catch Failure.protected {
                emit(.issue(.projects, .unsafeRoot))
            } catch Failure.cancelled { return } catch { emit(.issue(.projects, .denied)) }
        }
    }

    struct Workspace {
        let path: String
        let patterns: [String]
        func includes(_ project: String) -> Bool {
            let parts = project.dropFirst(path.count + 1).split(separator: "/")
            guard !patterns.contains(where: { $0.hasPrefix("!") }) else { return false }
            return patterns.contains { pattern in
                let wanted = pattern.split(separator: "/")
                return wanted.count == parts.count && zip(wanted, parts).allSatisfy { $0 == "*" || $0 == $1 }
            }
        }
    }

    private func visit(
        _ dir: Directory, repos: [String], activity: Date?, workspace: Workspace?,
        visited: inout Set<ino_t>
    ) throws -> Date? {
        if Task.isCancelled { throw Failure.cancelled }
        guard visited.insert(dir.info.st_ino).inserted, dir.path.utf8.count < 3072 else { return nil }
        let names = Set(try dir.names())
        if names.isSuperset(of: ["HEAD", "objects", "refs"]) { return nil }
        let repo = names.contains(".git")
        let repositories = repo ? repos + [dir.path] : repos
        var gitUse = activity
        if repo {
            guard let git = try? dir.child(".git") else { return nil }
            gitUse = [(try? git.metadata("index")), (try? git.metadata("HEAD")), (try? git.child("logs").metadata("HEAD"))]
                .compactMap { $0 }.filter(\.regular).map(\.modified).max()
        }
        let hasLock = Rule.nodeLocks.contains { names.contains($0) && dir.file($0) }
        var childWorkspace = workspace
        if hasLock, let value = dir.json("package.json")?["workspaces"],
            let patterns = (value as? [String]) ?? ((value as? [String: Any])?["packages"] as? [String])
        {
            childWorkspace = Workspace(path: dir.path, patterns: patterns)
        }
        var last = gitUse
        var targets = [String: Rule]()
        var excluded = Set(["dist", "DerivedData", ".idea", ".vscode", ".expo", ".cxx", ".kotlin", "vendor"])
        for rule in Rule.projects {
            guard case .project(let target, let any, let all) = rule.evidence else { continue }
            excluded.insert(target)
            if names.contains(target), targets[target] == nil,
                any.contains(where: { names.contains($0) && dir.file($0) }),
                all.allSatisfy({ names.contains($0) && dir.file($0) })
            {
                targets[target] = rule
            }
        }
        var complete = true
        for name in names {
            guard !excluded.contains(name), !Guardrail.forbidden(name.lowercased()),
                !Guardrail.privateName(name.lowercased())
            else { continue }
            do {
                let file = try dir.metadata(name)
                guard !file.cloud, !file.link, file.st_dev == dir.info.st_dev else { continue }
                if file.regular {
                    last = max(last ?? .distantPast, file.modified)
                } else if file.directory && !name.hasPrefix(".") {
                    let child = try dir.child(name)
                    if let date = try visit(
                        child, repos: repositories, activity: gitUse, workspace: childWorkspace, visited: &visited)
                    {
                        last = max(last ?? .distantPast, date)
                    }
                }
            } catch Failure.cancelled { throw Failure.cancelled } catch {
                complete = false
                emit(.issue(.projects, .denied))
            }
        }
        if Task.isCancelled { throw Failure.cancelled }
        if !complete { last = nil }
        let project = dir.path
        if let last { projects[project] = last }
        collectReferences(dir, names: names, last: last)
        for target in targets.keys.sorted() {
            guard let rule = targets[target], (try? dir.child(target)) != nil else { continue }
            let path = project + "/" + target
            var reason: String?
            if target == "node_modules" && !hasLock && workspace?.includes(project) != true {
                reason = "No lock file"
            }
            var skip = false
            for repo in repositories {
                let relative = String(path.dropFirst(repo.count + 1))
                let status = timed(.checks) {
                    input.inventory.map { $0.git(repo, relative) } ?? LocalTools.gitStatus(repo, relative)
                }
                switch status {
                case .ignored: break
                case .unignored: reason = "Git doesn't ignore this folder, so it may hold your own files"
                case .uncertain, .tracked: skip = true
                }
            }
            if !skip {
                offer(
                    rule, path, name: target, reliable: last, reason: reason, project: project,
                    note: ["node_modules", "Pods"].contains(target) ? "Changes you made by hand inside it are lost." : nil)
            }
        }
        return last
    }

    private func collectReferences(_ dir: Directory, names: Set<String>, last: Date?) {
        let ref = Reference(name: dir.path.leaf, date: last)
        if names.contains("pubspec.yaml"), dir.file("pubspec.yaml") { references["Dart", default: []].append(ref) }
        if names.contains("package.json"), dir.file("package.json"),
            dir.file(".yarnrc.yml") || (dir.json("package.json")?["packageManager"] as? String)?.matches("^yarn@[2-9]") == true
        {
            references["Berry", default: []].append(ref)
        }
        guard names.contains("gradle"),
            let data = try? dir.child("gradle").child("wrapper").read("gradle-wrapper.properties"),
            let text = String(data: data, encoding: .utf8)
        else { return }
        for line in text.split(whereSeparator: \.isNewline) {
            let fields = line.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            guard fields.count == 2, fields[0] == "distributionUrl",
                let url = URL(string: fields[1].replacingOccurrences(of: "\\:", with: ":")),
                url.pathExtension == "zip"
            else { continue }
            let key = url.deletingPathExtension().lastPathComponent
            let custom = url.scheme != "https" || !["services.gradle.org", "downloads.gradle.org"].contains(url.host ?? "")
            references[key, default: []].append(Reference(name: dir.path.leaf, date: last, custom: custom))
        }
    }
}
