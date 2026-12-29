import AppKit
import SwiftUI

enum Product {
    static let name =
        Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? ProcessInfo.processInfo.processName
}

@MainActor @Observable
final class Session {
    var review = Review()
    var firstRun = true
    var folders = [String]()
    var selected = Set<String>()
    var disk = Disk(total: 0, free: 0)
    var finished = Set<Group>()
    var issues = [Group: Set<Issue>]()
    var current: Group?
    var stopped = false
    var scanning = false
    var scanStarted = Date()
    @ObservationIgnored private var pending: [Item] = []
    @ObservationIgnored private var flush: Task<Void, Never>?
    @ObservationIgnored private var previousRoots: [String]?
    var expanded = Set<String>()
    var hovered: Group?
    var undo: [String: String] = [:]
    var warning: String?
    @ObservationIgnored var scan: Task<Void, Never>?
    @ObservationIgnored private var generation = UUID()
    @ObservationIgnored private var started = false
    private let settings: UserDefaults?
    let home: String
    private let fixture: Inputs?

    init(settings: UserDefaults? = .standard, fixture: Inputs? = nil) {
        let home = fixture?.home ?? NSHomeDirectory()
        self.fixture = fixture
        self.home = home
        self.settings = settings
        guard let settings else { return }
        firstRun = settings.object(forKey: "roots") == nil
        folders =
            settings.stringArray(forKey: "roots")
            ?? ["Projects", "Developer", "Code"].map { home + "/" + $0 }.filter { (try? Directory.at($0)) != nil }
        selected = Set(folders)
        review.ignored = settings.dictionary(forKey: "ignore") as? [String: String] ?? [:]
        disk = Disk.current(at: home)
    }

    func start() async {
        guard !started, settings != nil else { return }
        started = true
        refresh()
        while !Task.isCancelled {
            let running = await Task.detached(priority: .utility) { Running.tools() }.value
            if running != review.running { review.running = running }
            if !scanning && !stopped && !firstRun && fixture == nil {
                await recheckDevices()
            }
            try? await Task.sleep(for: .seconds(3))
        }
        started = false
    }

    private func recheckDevices() async {
        let id = generation
        let path = home
        if review.items.contains(where: { $0.inUse }) && !review.running.contains(.simulator) {
            let states = await Task.detached(priority: .utility) {
                let inventory = LocalTools.apple(path)
                guard let data = inventory.devices,
                    let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                    let devices = object["devices"] as? [String: [[String: Any]]]
                else { return Set<String>() }
                return Set(
                    devices.values.joined().compactMap { item in
                        item["state"] as? String == "Shutdown" ? item["udid"] as? String : nil
                    })
            }.value
            guard id == generation else { return }
            for index in review.items.indices where review.items[index].inUse && states.contains(review.items[index].id.leaf) {
                review.items[index].inUse = false
            }
        }
        if issues[.docker]?.contains(.dockerOffline) == true {
            let engine = await Task.detached(priority: .utility) { LocalTools.engine(path, environment: [:]) }.value
            guard id == generation, engine.docker != nil else { return }
            issues[.docker] = nil
            var items = [Item]()
            Scan(Inputs(home: path)) { if case .found(let item) = $0 { items.append(item) } }.scanDocker(engine)
            review.items.append(contentsOf: items)
        }
    }

    func refresh() {
        scan?.cancel()
        flush?.cancel()
        pending = []
        scanStarted = Date()
        let id = UUID()
        generation = id
        finished = []
        issues = [:]
        current = nil
        stopped = false
        scanning = true
        warning = nil
        expanded = []
        hovered = nil
        review.items = []
        var input = fixture ?? Inputs.local(roots: [])
        input.roots = firstRun ? [] : folders
        input.ignored = Set(review.ignored.keys)
        let request = input
        disk = Disk.current(at: home)
        let stream = AsyncStream<Event>.makeStream()
        let timing = ScanTiming.mode(previousRoots: previousRoots, roots: request.roots, firstAttempt: scan == nil)
        scan = Task.detached(priority: .utility) {
            Scan(request, timing: timing) { stream.continuation.yield($0) }.run()
            stream.continuation.finish()
        }
        Task {
            var firstInGroup = true
            for await event in stream.stream {
                guard id == generation else { return }
                switch event {
                case .found(let item):
                    if firstInGroup {
                        review.items.append(item)
                        firstInGroup = false
                    } else {
                        enqueue(item, generation: id)
                    }
                case .issue(let group, let issue): issues[group, default: []].insert(issue)
                case .started(let group):
                    firstInGroup = true
                    current = group
                case .finished(let group):
                    publishPending()
                    finished.insert(group)
                }
            }
            guard id == generation else { return }
            previousRoots = request.roots
            scanning = false
            current = nil
            disk = Disk.current(at: home)
            if !firstRun {
                AccessibilityNotification.Announcement("Looking done. " + sizeText(Summary(review.rows()).ready) + " ready.")
                    .post()
            }
        }
    }

    // Never wait for the next filesystem result to flush a completed batch.
    private func enqueue(_ item: Item, generation id: UUID) {
        pending.append(item)
        guard pending.count == 1 else { return }
        flush = Task {
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled, id == generation else { return }
            publishPending()
        }
    }

    private func publishPending() {
        flush?.cancel()
        guard !pending.isEmpty else { return }
        review.items.append(contentsOf: pending)
        pending = []
    }

    func stop() {
        guard scanning else { return }
        scan?.cancel()
        publishPending()
        generation = UUID()
        scanning = false
        stopped = true
        current = nil
        AccessibilityNotification.Announcement("Stopped. Not everything was checked.").post()
    }

    func begin() {
        firstRun = false
        folders = folders.filter(selected.contains)
        saveRoots()
        if !folders.isEmpty || stopped { refresh() }
    }

    func saveRoots() { settings?.set(folders, forKey: "roots") }

    func choose() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = false
        panel.allowsMultipleSelection = true
        panel.resolvesAliases = false
        panel.prompt = "Add folder"
        guard panel.runModal() == .OK else { return }
        addFolders(panel.urls)
    }

    func addFolders(_ urls: [URL]) {
        warning = nil
        for url in urls {
            let path = url.path(percentEncoded: false)
            guard Guardrail.permits(path, home: home, project: true) else {
                warning = Issue.unsafeRoot.text
                continue
            }
            if !folders.contains(path) { folders.append(path) }
            selected.insert(path)
        }
        if !firstRun {
            let error = warning
            saveRoots()
            refresh()
            warning = error
        }
    }

    func forget(_ path: String) {
        folders.removeAll { $0 == path }
        selected.remove(path)
        if !firstRun {
            saveRoots()
            refresh()
        }
    }

    func ignore(_ rows: [Row]) {
        undo = Dictionary(uniqueKeysWithValues: rows.map { ($0.id, $0.item.project.map { $0.leaf } ?? $0.item.name) })
        review.ignored.merge(undo) { _, new in new }
        settings?.set(review.ignored, forKey: "ignore")
    }

    func restore(_ keys: [String]) {
        for id in keys {
            review.ignored[id] = nil
            undo[id] = nil
        }
        settings?.set(review.ignored, forKey: "ignore")
        if keys.contains(where: { key in !review.items.contains(where: { $0.id == key }) }) { refresh() }
    }

    func reveal(_ item: Item) {
        guard let path = item.paths.first, path == item.id, Guardrail.permits(path, home: home),
            (try? Directory.at(path)) != nil
        else {
            warning = "This folder is no longer available."
            return
        }
        NSWorkspace.shared.activateFileViewerSelecting([URL(filePath: path)])
    }

    func openDocker() {
        guard
            LocalTools.trusted(
                LocalTools.docker, requirement: "anchor apple generic and certificate leaf[subject.OU] = \"9BNSXJN65R\"")
        else { return }
        NSWorkspace.shared.open(URL(filePath: "/Applications/Docker.app"))
    }
}

struct Preferences: View {
    @Bindable var model: Session
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Project folders").font(.headline)
            List(model.folders, id: \.self) { path in
                HStack {
                    Text(displayPath(path, home: model.home)).lineLimit(1).truncationMode(.middle).help(path)
                    Spacer()
                    Button("Remove") { model.forget(path) }.accessibilityLabel("Remove " + path)
                }
            }.overlay { if model.folders.isEmpty { Text("No folders. Projects are not checked.").foregroundStyle(.secondary) } }
            Button("Add folder…") { model.choose() }
            Text("Always ignored").font(.headline).padding(.top, 6)
            List(model.review.ignored.keys.sorted(), id: \.self) { key in
                HStack {
                    Text(model.review.ignored[key] ?? "").help(displayPath(key, home: model.home))
                    Spacer()
                    Button("Stop ignoring") { model.restore([key]) }
                }
            }.overlay {
                if model.review.ignored.isEmpty { Text("Nothing yet. Open an item to ignore it.").foregroundStyle(.secondary) }
            }
            Text("This version only looks. It can’t delete anything. Nothing leaves this Mac.").foregroundStyle(.secondary)
        }.padding(20).frame(width: 440, height: 426).navigationTitle(Product.name + " Settings")
    }
}
