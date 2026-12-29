import SwiftUI

@main
struct CollectorApp: App {
    @State private var model = Session()

    var body: some Scene {
        Window("Scan Only", id: "review") {
            ReviewWindow(model: model)
                .task { await model.start() }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 720, height: 640)
        .commands {
            CommandGroup(after: .newItem) {
                Button("Look again") { model.refresh() }.keyboardShortcut("r").disabled(model.firstRun || model.scanning)
                Button("Tick everything safe") { model.review.selectReady(model.review.rows()) }.disabled(
                    model.scanning || model.firstRun)
            }
        }
        Settings { Preferences(model: model) }
    }
}

struct ReviewWindow: View {
    @Bindable var model: Session
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State var jump = 0

    var p: Palette { Palette(dark: scheme == .dark, contrast: contrast == .increased) }

    var body: some View {
        let rows = model.firstRun ? [] : model.review.rows()
        let summary = Summary(rows)
        let groups = GroupViewData.make(model, rows)
        let wall = WallData(disk: model.disk, rows: rows)
        GeometryReader { geo in
            VStack(spacing: 0) {
                toolbar
                headline(rows, compact: geo.size.width < 620)
                Daylight(data: wall, highlight: model.hovered, dark: scheme == .dark)
                    .frame(height: min(176, max(100, (geo.size.width * 0.17).rounded())))
                key(rows, unit: wall.unit)
                p.line.frame(height: 1)
                if model.firstRun { picker } else { ReviewList(model: model, groups: groups, palette: p, jump: $jump) }
                p.line.frame(height: 1)
                footer(rows, summary: summary)
            }
            .font(.system(size: 13)).foregroundStyle(p.text)
            .background(p.window)
        }.ignoresSafeArea(.container, edges: .top).frame(minWidth: 560, minHeight: 488)
            .background(WindowMinimumSize())
            .onExitCommand { model.stop() }
    }

    var toolbar: some View {
        HStack {
            Text("Scan Only").fontWeight(.semibold).padding(.leading, 86)
            Spacer()
            if !model.firstRun && !model.scanning {
                Button("Look again", systemImage: "arrow.clockwise") { model.refresh() }
                    .labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(p.muted).help("Look again (⌘R)").frame(
                        width: 28, height: 28)
            }
        }.padding(.trailing, 12).frame(height: 40).background(WindowDragGestureRegion())
    }

    func headline(_ rows: [Row], compact: Bool) -> some View {
        let ready = rows.filter { $0.state == .ready }
        let empty = rows.isEmpty && !model.scanning && !model.stopped && model.issues.isEmpty
        return HStack(alignment: .bottom, spacing: 14) {
            if model.firstRun {
                VStack(alignment: .leading, spacing: 5) {
                    Text("Where do you keep your projects?").font(.system(size: compact ? 21 : 26, weight: .bold)).tracking(-0.4)
                        .lineLimit(1).minimumScaleFactor(0.8)
                    Text("This app looks there for build files and downloaded packages. It never touches your code.")
                        .foregroundStyle(p.muted).fixedSize(horizontal: false, vertical: true).frame(
                            maxWidth: 440, alignment: .leading)
                }
            } else if empty {
                Text("Nothing to clean").font(.system(size: compact ? 32 : 40, weight: .bold))
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 7) {
                        BrickKey(loose: true)
                        Text(model.scanning || model.stopped ? "Safe to clean so far" : "Safe to clean").fontWeight(.medium)
                        if ready.estimated { Text("· about") }
                    }.foregroundStyle(p.muted)
                    Text(sizeText(ready.size)).font(.system(size: compact ? 46 : 58, weight: .bold)).tracking(-1.3)
                        .contentTransition(.numericText()).animation(
                            reduceMotion ? nil : .easeOut(duration: 0.18), value: ready.size
                        )
                        .lineLimit(1).minimumScaleFactor(0.6)
                }
            }
            Spacer(minLength: 0)
            VStack(alignment: .trailing, spacing: 1) {
                Text("Free").foregroundStyle(p.muted).fontWeight(.medium)
                Text(model.disk.total > 0 ? sizeText(model.disk.free) : "Not known").font(
                    .system(size: compact ? 22 : 26, weight: .bold))
            }.fixedSize()
        }.padding(.horizontal, 24).padding(.bottom, 12).frame(height: 94, alignment: .bottom)
    }

    func key(_ rows: [Row], unit: Int64) -> some View {
        let check = rows.filter { $0.state == .check && !$0.selected }
        return HStack {
            if model.firstRun {
                Text("Your disk today")
            } else if model.scanning {
                Text("Bricks come loose as space is found")
            } else if check.size > 0 {
                Button {
                    for row in check { model.expanded.insert(row.item.group.rawValue) }
                    jump += 1
                } label: {
                    HStack {
                        BrickKey()
                        Text("Another " + check.label + " to check yourself").fontWeight(.medium)
                        Image(systemName: "chevron.right").font(.caption2)
                    }.foregroundStyle(p.text)
                }.buttonStyle(.plain)
            } else {
                Text("Nothing to check yourself")
            }
            Spacer()
            if model.disk.total > 0 { Text("1 brick = " + sizeText(unit)) }
        }.padding(.horizontal, 24).frame(height: 36).foregroundStyle(p.muted)
    }

    var picker: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(model.folders, id: \.self) { path in
                    Toggle(
                        displayPath(path, home: model.home),
                        isOn: Binding(
                            get: { model.selected.contains(path) },
                            set: { on in
                                if on { model.selected.insert(path) } else { model.selected.remove(path) }
                            })
                    ).font(.system(size: 13, design: .monospaced)).lineLimit(1).truncationMode(.middle).help(path).frame(
                        height: 38)
                }
                VStack(alignment: .leading, spacing: 16) {
                    Button("Add folder…") { model.choose() }
                    Text(
                        "Xcode, Android, npm, CocoaPods, Homebrew and Docker are found on their own. This preview can't delete anything, and nothing leaves this Mac."
                    ).foregroundStyle(p.muted).fixedSize(horizontal: false, vertical: true)
                    if let warning = model.warning { Text(warning) }
                }.padding(.leading, 28).padding(.top, 8)
            }.padding(.horizontal, 24).padding(.top, 10).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    func footer(_ rows: [Row], summary: Summary) -> some View {
        HStack(spacing: 12) {
            if model.firstRun {
                Text(
                    model.selected.isEmpty
                        ? "Without a folder, everything except your projects is checked."
                        : "You can change the folders later in Settings."
                ).foregroundStyle(p.muted)
                Spacer()
                if model.scanning { Button("Stop") { model.stop() } }
                Button("Look for space") { model.begin() }.buttonStyle(.borderedProminent).controlSize(.large)
            } else {
                VStack(alignment: .leading, spacing: 3) {
                    if model.scanning {
                        ProgressView(value: Double(model.finished.count), total: 5).accessibilityLabel("Looking for space")
                    }
                    HStack(spacing: 8) {
                        Text("Selected: " + rows.filter(\.selected).label).fontWeight(.medium)
                        if model.scanning, let active = model.current {
                            Text("Looking at " + active.rawValue).foregroundStyle(p.muted).lineLimit(1)
                            Text(model.scanStarted, style: .timer)
                                .monospacedDigit().foregroundStyle(p.muted).fixedSize()
                                .accessibilityLabel("Elapsed scan time")
                        } else if !model.scanning && summary.selected == 0 && summary.ready > 0 {
                            Button("Tick everything safe") { model.review.selectReady(rows) }.buttonStyle(.link)
                        }
                    }
                    Text("This version only looks. It can't delete anything.").foregroundStyle(p.muted)
                }.fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                if model.scanning { Button("Stop") { model.stop() } }
                Button("Clean") {}.buttonStyle(DisabledClean(p: p)).disabled(true)
            }
        }.padding(.leading, 24).padding(.trailing, 20).padding(.vertical, 10).frame(minHeight: 62).background(p.bar)
    }
}

struct DisabledClean: ButtonStyle {
    let p: Palette
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 15, weight: .semibold)).foregroundStyle(p.muted)
            .frame(width: 148, height: 38).background(p.disabled, in: Capsule())
    }
}

struct WindowMinimumSize: NSViewRepresentable {
    final class View: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            window?.minSize = NSSize(width: 560, height: 520)
        }
    }
    func makeNSView(context: Context) -> View { View() }
    func updateNSView(_ view: View, context: Context) {}
}

struct WindowDragGestureRegion: View {
    var body: some View { Color.clear.contentShape(Rectangle()).gesture(WindowDragGesture()) }
}
