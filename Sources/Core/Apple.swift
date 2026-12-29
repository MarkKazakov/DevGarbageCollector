import Foundation

extension Scan {
    func scanXcode() {
        let base = home + "/" + Rule.xcodeRoot
        if let root = path(Rule.derivedRoot, custom: input.customDerived) {
            for dir in children(root, .xcode) {
                let name = dir.path.leaf
                if Rule.modules.contains(name) {
                    offer(.module, dir.path, name: name.replacingOccurrences(of: ".noindex", with: ""))
                    continue
                }
                let info = dir.plist("info.plist")
                let workspace = info?["WorkspacePath"] as? String
                guard name.matches("^.+-[a-z]{28}$"),
                    workspace != nil || dir.file("info.plist")
                        || ["Build", "Index.noindex", "Logs", "SourcePackages"].contains(where: { (try? dir.child($0)) != nil })
                else { continue }
                var date = info?["LastAccessedDate"] as? Date
                if date == nil, let workspace {
                    date = projects[workspace.parent]
                }
                offer(.derived, dir.path, name: "Build data, " + String(name.dropLast(29)), reliable: date)
            }
        }
        for platform in Rule.platforms {
            let folders = children(base + "/" + platform + " DeviceSupport", .xcode)
            let versions = folders.compactMap { dir -> (Directory, String)? in
                let parts = dir.path.leaf.split(separator: " ")
                guard let version = parts.first(where: { String($0).matches("^[0-9]+(\\.[0-9]+){1,3}$") }) else { return nil }
                return (dir, String(version))
            }
            let latest = versions.map(\.1).max { $0.compare($1, options: .numeric) == .orderedAscending }
            for (dir, version) in versions {
                offer(
                    .device, dir.path, name: platform + " device files, " + dir.path.leaf,
                    reason: version == latest || versions.count != folders.count ? "Newest device support" : nil)
            }
        }
        offer(.previews, base + "/UserData/Previews")
        for date in children(base + "/Archives", .xcode) where date.path.leaf.matches("^[0-9]{4}-[0-9]{2}-[0-9]{2}$") {
            for dir in children(date.path, .xcode) where dir.path.hasSuffix(".xcarchive") && dir.file("Info.plist") {
                offer(
                    .archive, dir.path, name: "Archive, " + String(dir.path.leaf.dropLast(10)),
                    reason: "Needed to read crash reports from released versions")
            }
        }
        if !Task.isCancelled { simulators(input.inventory ?? LocalTools.apple(home)) }
    }

    func simulators(_ inventory: Inventory) {
        if inventory.simulatorUnavailable { emit(.issue(.xcode, .unavailable("Simulator sizes aren’t available."))) }
        var installed = Set<String>()
        var ready = Set<String>()
        if let data = inventory.systems, let systems = try? JSONSerialization.jsonObject(with: data) as? [String: [String: Any]] {
            for system in systems.values {
                guard let key = system["runtimeIdentifier"] as? String,
                    let id = system["identifier"] as? String, UUID(uuidString: id) != nil,
                    let state = system["state"] as? String
                else { continue }
                installed.insert(key)
                if state == "Ready" { ready.insert(key) }
                guard system["deletable"] as? Bool == true, let size = system["sizeBytes"] as? Int64, size > 0 else { continue }
                let name = key.components(separatedBy: ".").last?.split(separator: "-").first.map(String.init) ?? "Apple"
                let version = system["version"] as? String ?? ""
                let reason = state == "Ready" ? "A simulator may need this system" : "Its simulator system isn't loaded"
                emit(
                    .found(
                        Item(
                            id: "runtime/" + id, rule: .runtime, name: "\(name) \(version) simulator system",
                            paths: [], bytes: size, use: .unknown, reason: reason, toolManaged: true)))
            }
        }
        guard let data = inventory.devices, let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let devices = object["devices"] as? [String: [[String: Any]]]
        else { return }
        for (key, list) in devices {
            for d in list {
                guard let uuid = d["udid"] as? String, UUID(uuidString: uuid) != nil,
                    let name = d["name"] as? String, let available = d["isAvailable"] as? Bool,
                    let state = d["state"] as? String
                else { continue }
                let dir = home + "/" + Rule.devices + "/" + uuid
                guard d["dataPath"] as? String == dir + "/data", directory(dir, .xcode)?.file("device.plist") == true else {
                    continue
                }
                let unloaded = installed.contains(key) && !ready.contains(key)
                let cannotOpen = !available && !unloaded && inventory.systems != nil
                let why =
                    unloaded
                    ? "Its simulator system isn't loaded"
                    : cannotOpen ? "Your Xcode can’t open these" : "Its apps, test data and saved logins are deleted for good"
                offer(.simulator, dir, name: name, reason: why, device: cannotOpen, busy: state != "Shutdown", managed: true)
            }
        }
    }
}
