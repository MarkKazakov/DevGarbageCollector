import SwiftUI

struct ReviewList: View {
    @Bindable var model: Session
    let groups: [GroupViewData]
    let palette: Palette
    @Binding var jump: Int
    @State private var selection: String?
    @FocusState private var focused: Bool

    var visible: [GroupViewData] { groups.filter(\.visible) }
    var missing: [String] { groups.filter { !$0.visible }.map(\.id.rawValue) }

    var body: some View {
        ScrollViewReader { proxy in
            List(selection: $selection) {
                if let warning = model.warning {
                    HStack {
                        Text(warning)
                        Spacer()
                        Button("Dismiss") { model.warning = nil }
                    }.note(palette)
                }
                if model.stopped {
                    HStack {
                        Text("Stopped. Not everything was checked.")
                        Spacer()
                        Button("Look again") { model.refresh() }
                    }.note(palette)
                }
                if !model.undo.isEmpty {
                    HStack {
                        Text("Ignored from now on. You can change this in Settings.")
                        Spacer()
                        Button("Undo") { model.restore(Array(model.undo.keys)) }
                    }.note(palette)
                }
                if groups.allSatisfy({ $0.rows.isEmpty && $0.issues.isEmpty && !$0.unfinished }) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Nothing to clean").font(.headline)
                        Text("No eligible files were found in the folders checked.").foregroundStyle(palette.muted)
                        Button("Look again") { model.refresh() }
                    }.padding().quiet()
                }
                ForEach(visible) { group in
                    groupRow(group).tag(group.id.rawValue).quiet()
                    ForEach(group.issues, id: \.self) { issue in
                        issueRow(issue).note(palette)
                    }
                    if model.expanded.contains(group.id.rawValue) {
                        section(group.clusters.filter { !$0.check && $0.rows.contains(where: { $0.state == .ready }) }, nil)
                        section(
                            group.clusters.filter {
                                !$0.check && !$0.rows.contains(where: { $0.state == .ready })
                                    && $0.rows.contains(where: \.enabled)
                            }, "Left out for now")
                        section(group.clusters.filter { !$0.check && !$0.rows.contains(where: \.enabled) }, "Blocked")
                        section(group.clusters.filter(\.check), "Check first")
                    }
                }
                if !missing.isEmpty {
                    Text("Nothing found: " + missing.joined(separator: ", ")).font(.system(size: 12)).foregroundStyle(
                        palette.muted
                    ).padding(.horizontal, 12).padding(.vertical, 7).quiet()
                }
            }
            .listStyle(.plain).scrollContentBackground(.hidden)
            .environment(\.defaultMinListRowHeight, 1).buttonStyle(.borderless)
            .focused($focused)
            .onChange(of: jump) {
                guard let target = visible.flatMap(\.clusters).first(where: \.check) else { return }
                selection = target.id
                focused = true
                proxy.scrollTo(target.id, anchor: .center)
            }
            .onKeyPress(keys: [.rightArrow, .leftArrow, .space]) { key in
                guard let selection else { return .ignored }
                if key.key == .space {
                    if let group = visible.first(where: { $0.id.rawValue == selection }) {
                        model.review.toggleGroup(group.rows)
                    } else if let cluster = visible.flatMap(\.clusters).first(where: { $0.id == selection }) {
                        toggle(cluster)
                    } else {
                        return .ignored
                    }
                } else if key.key == .rightArrow {
                    model.expanded.insert(selection)
                } else {
                    model.expanded.remove(selection)
                }
                return .handled
            }
        }
    }

    func disclose(_ id: String) {
        if !model.expanded.insert(id).inserted { model.expanded.remove(id) }
    }

    func arrow(_ id: String, name: String) -> some View {
        let open = model.expanded.contains(id)
        return Button {
            disclose(id)
        } label: {
            Image(systemName: open ? "chevron.down" : "chevron.right").font(.system(size: 10, weight: .bold))
                .foregroundStyle(palette.muted).frame(width: 24, height: 28).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityLabel((open ? "Collapse " : "Expand ") + name)
    }

    @ViewBuilder func groupRow(_ g: GroupViewData) -> some View {
        let name = g.id.rawValue
        let check = g.rows.filter { $0.item.check && !$0.selected }
        let blocked = g.rows.first(where: { $0.blocker != nil })?.blocker
        let caption =
            g.unfinished
            ? (model.stopped ? "Not finished" : model.current == g.id ? "Looking…" : "Waiting…")
            : g.choose ? "No project folder is chosen." : blocked ?? g.id.line
        let label = "\(name), \(g.rows.filter(\.selected).label) selected, \(check.label) to check first"
        HStack(spacing: 8) {
            if g.rows.isEmpty { Color.clear.frame(width: 24) } else { arrow(name, name: name) }
            Tick(
                label: label, on: g.totals.allReady, mixed: g.totals.mixed,
                enabled: g.rows.contains { $0.state == .ready || $0.selected }
            ) {
                model.review.toggleGroup(g.rows)
            }
            Button {
                if !g.rows.isEmpty { disclose(name) }
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text(name).font(.system(size: 14, weight: .semibold))
                    Text(caption).font(.system(size: 12)).foregroundStyle(palette.muted).fixedSize(
                        horizontal: false, vertical: true)
                }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            }.buttonStyle(.plain)
            if g.choose { Button("Choose a folder") { model.choose() }.buttonStyle(.bordered) }
            if !g.choose || !g.rows.isEmpty {
                VStack(alignment: .trailing, spacing: 2) {
                    Text(g.amount).font(.system(size: 14, weight: .semibold))
                    if g.totals.check > 0 {
                        Text(check.label + " to check").font(.system(size: 12)).foregroundStyle(palette.muted)
                    }
                }.fixedSize()
            }
        }
        .padding(.leading, 4).padding(.trailing, 12).padding(.vertical, 5).frame(minHeight: 51)
        .background(model.hovered == g.id ? palette.hover : .clear, in: RoundedRectangle(cornerRadius: 9))
        .overlay(alignment: .top) { if g.id != visible.first?.id { palette.line.frame(height: 1) } }
        .onHover { inside in
            Task { @MainActor in
                if inside { model.hovered = g.id } else if model.hovered == g.id { model.hovered = nil }
            }
        }
    }

    func issueRow(_ issue: Issue) -> some View {
        HStack {
            Text(issue.text)
            Spacer()
            switch issue {
            case .denied:
                Button("Open System Settings") {
                    if let link = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_FilesAndFolders") {
                        NSWorkspace.shared.open(link)
                    }
                }
            case .dockerOffline: Button("Open Docker") { model.openDocker() }
            case .unsafeRoot, .missing: SettingsLink { Text("Settings…") }
            default: Button("Try again") { model.refresh() }.disabled(model.scanning)
            }
        }.buttonStyle(.bordered)
    }

    @ViewBuilder func section(_ items: [Cluster], _ title: String?) -> some View {
        if !items.isEmpty {
            if let title {
                HStack(spacing: 8) {
                    if title == "Check first" { BrickKey() }
                    Text(title).fontWeight(.semibold)
                    Text(title == "Check first" ? "Never ticked for you." : items.flatMap(\.rows).label)
                        .foregroundStyle(palette.muted)
                }.font(.system(size: 12)).padding(.leading, 58).padding(.vertical, 7).quiet().accessibilityAddTraits(.isHeader)
            }
            ForEach(items) { item in
                itemRow(item).tag(item.id).quiet()
                if model.expanded.contains(item.id) {
                    ForEach(item.rows) { row in
                        details(row, showToggle: item.rows.count > 1).quiet()
                    }
                }
            }
        }
    }

    func toggle(_ cluster: Cluster) {
        let available = cluster.rows.filter(\.enabled)
        if !cluster.check && cluster.rows.count > 1 && available.contains(where: { $0.state == .ready }) {
            model.review.toggleGroup(available)
        } else {
            model.review.set(available, !available.allSatisfy(\.selected))
        }
    }

    func itemRow(_ cluster: Cluster) -> some View {
        let available = cluster.rows.filter(\.enabled)
        let all = !available.isEmpty && cluster.selected.count == available.count
        return HStack(spacing: 8) {
            arrow(cluster.id, name: cluster.name)
            Tick(
                label: [cluster.name, cluster.rows.label, cluster.reason].filter { !$0.isEmpty }.joined(separator: ", "), on: all,
                mixed: !all && !cluster.selected.isEmpty,
                enabled: !available.isEmpty
            ) { toggle(cluster) }
            Button {
                disclose(cluster.id)
            } label: {
                HStack(spacing: 10) {
                    Text(cluster.name).lineLimit(1).truncationMode(.middle).help(cluster.name).layoutPriority(1)
                    Spacer(minLength: 0)
                    Text(cluster.reason).font(.system(size: 12)).foregroundStyle(palette.muted).lineLimit(2).help(cluster.reason)
                    Text(cluster.rows.label).fontWeight(.medium).frame(minWidth: 74, alignment: .trailing).fixedSize()
                }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            }.buttonStyle(.plain)
        }.padding(.leading, 30).padding(.trailing, 12).frame(minHeight: 34)
    }

    func details(_ row: Row, showToggle: Bool) -> some View {
        let item = row.item
        return VStack(alignment: .leading, spacing: 7) {
            if showToggle {
                HStack {
                    Toggle(item.name, isOn: Binding(get: { row.selected }, set: { model.review.set([row], $0) })).disabled(
                        !row.enabled)
                    Spacer()
                    Text([row].label)
                }
            }
            Grid(alignment: .topLeading, horizontalSpacing: 12, verticalSpacing: 5) {
                field("What it is", item.rule.what)
                if let reason = item.reason { field("Check first", reason) }
                if let block = row.blocker { field("Unavailable", block) }
                if item.use != .shared { field("Last use", item.use.label) }
                field("Afterwards", item.rule.after + (item.note.map { " " + $0 } ?? ""))
                if item.rule.group == .projects && item.check {
                    field("Your code", "Only the build or dependency folder is listed. Your code stays.")
                }
                if let path = item.paths.first {
                    GridRow {
                        Text("Folder").foregroundStyle(palette.muted)
                        Text(displayPath(path, home: model.home)).font(.system(size: 12, design: .monospaced)).textSelection(
                            .enabled
                        ).fixedSize(horizontal: false, vertical: true)
                    }
                }
                if item.approximate { field("Size", "About " + sizeText(row.bytes) + ". Copies may share storage.") }
            }
            HStack {
                if !item.paths.isEmpty { Button("Show in Finder") { model.reveal(item) } }
                Button("Always ignore") { model.ignore([row]) }
            }.buttonStyle(.bordered).padding(.top, 3)
        }.padding(12).frame(maxWidth: .infinity, alignment: .leading)
            .background(palette.card, in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(palette.line))
            .padding(.leading, 62).padding(.trailing, 12).padding(.bottom, 9)
    }

    func field(_ key: String, _ value: String) -> some View {
        GridRow {
            Text(key).foregroundStyle(palette.muted).frame(minWidth: 90, alignment: .leading)
            Text(value).fixedSize(horizontal: false, vertical: true)
        }
    }
}

extension View {
    fileprivate func quiet() -> some View {
        listRowInsets(EdgeInsets(top: 0, leading: 12, bottom: 0, trailing: 12)).listRowSeparator(.hidden).listRowBackground(
            Color.clear)
    }
    fileprivate func note(_ palette: Palette) -> some View {
        padding(9).background(palette.note, in: RoundedRectangle(cornerRadius: 9)).padding(.vertical, 4).quiet()
    }
}
