import Foundation

extension Scan {
    func scanDownloads() {
        for rule in Rule.downloads {
            guard case .download(let paths) = rule.evidence else { continue }
            for relative in paths {
                var target = home + "/" + relative
                if rule.name == "npm" {
                    let custom = input.environment["npm_config_cache"] ?? input.environment["NPM_CONFIG_CACHE"]
                    guard let base = path(".npm", custom: custom), let cache = directory(base + "/_cacache", .packages),
                        (try? cache.child("content-v2")) != nil, (try? cache.child("index-v5")) != nil
                    else { continue }
                    target = cache.path
                }
                if rule.name == "pnpm" {
                    if allowed(target), directory(target, .packages) != nil {
                        emit(
                            .found(
                                Item(
                                    id: target, rule: rule, name: "pnpm store", paths: [target], bytes: nil, use: .unknown,
                                    unmeasured: "pnpm can’t predict how much space would be released.")))
                    }
                    continue
                }
                let berry = relative == ".yarn/berry/cache"
                let dart = relative == ".pub-cache/hosted"
                let refs = references[berry ? "Berry" : "Dart"] ?? []
                let note =
                    berry
                    ? "Run yarn install to restore the cache."
                    : dart ? "Run dart pub get or flutter pub get to restore packages." : nil
                let label =
                    berry
                    ? "Yarn Berry"
                    : rule.name == "Cargo" ? "Cargo, " + target.leaf : rule.name == "Go" ? "Go, " + target.leaf : rule.name
                offer(rule, target, name: label, reliable: refs.compactMap(\.date).max(), note: note, dated: berry || dart)
            }
        }
    }

    func scanDocker(_ i: Inventory) {
        if i.offline { emit(.issue(.docker, .dockerOffline)) }
        if i.dockerUnavailable { emit(.issue(.docker, .unavailable("Can't confirm that Docker runs on this Mac"))) }
        guard let data = i.docker, let string = String(data: data, encoding: .utf8) else { return }
        var seen = Set<String>()
        for line in string.split(whereSeparator: \.isNewline) {
            guard let entry = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                let type = entry["Type"] as? String,
                let rule = Rule.docker.first(where: {
                    if case .docker(type) = $0.evidence { return true }
                    return false
                }),
                let raw = (entry["Reclaimable"] as? String)?.split(separator: " ").first,
                let number = Double(raw.prefix { $0.isNumber || $0 == "." }),
                let factor = ["B": 1.0, "kB": 1e3, "KB": 1e3, "MB": 1e6, "GB": 1e9, "TB": 1e12][
                    String(raw.drop { $0.isNumber || $0 == "." })],
                number > 0, number * factor < 1e17, seen.insert(type).inserted
            else { continue }
            emit(
                .found(
                    Item(
                        id: "docker/" + type, rule: rule, name: rule.name, paths: [], bytes: Int64(number * factor),
                        use: .shared, toolManaged: rule.policy == .check, note: "Estimated by the local Docker engine.")))
        }
    }
}
