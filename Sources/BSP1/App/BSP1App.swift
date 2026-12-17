import SwiftUI
import AppKit
import UniformTypeIdentifiers
import BSPCore

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationWillFinishLaunching(_ notification: Notification) {
        // Build-time helper: `BSP1 --export-icon out.png` renders the app icon and exits.
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--export-icon"), i + 1 < args.count {
            if let img = AppIcon.make(size: 1024), let tiff = img.tiffRepresentation,
               let rep = NSBitmapImageRep(data: tiff), let png = rep.representation(using: .png, properties: [:]) {
                try? png.write(to: URL(fileURLWithPath: args[i + 1]))
            }
            exit(0)
        }
        NSApp.setActivationPolicy(.regular)
        NSApp.appearance = NSAppearance(named: .darkAqua)
        UserDefaults.standard.set(false, forKey: "NSFullScreenMenuItemEverywhere")
        // Dictation and Emoji & Symbols don't belong in a map editor's Edit menu.
        UserDefaults.standard.set(true, forKey: "NSDisabledDictationMenuItem")
        UserDefaults.standard.set(true, forKey: "NSDisabledCharacterPaletteMenuItem")
    }
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.activate(ignoringOtherApps: true)
        if let icon = AppIcon.make() { NSApp.applicationIconImage = icon }
        // Allow `BSP1 path/to/file.wad` from the command line.
        let args = CommandLine.arguments.dropFirst().filter { $0.lowercased().hasSuffix(".wad") }
        for a in args where !PendingOpen.shared.urls.contains(URL(fileURLWithPath: a)) { PendingOpen.shared.urls.append(URL(fileURLWithPath: a)) }
        ensureWindow()
        MainActor.assumeIsolated {
            EditMenuCleaner.start()
            DebugSnapshot.runIfRequested()
        }
    }
    func application(_ application: NSApplication, open urls: [URL]) {
        PendingOpen.shared.urls.append(contentsOf: urls)
        ensureWindow()
    }

    /// SwiftUI skips its initial window when launched to open files; make sure one exists.
    func ensureWindow() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            let hasWindow = NSApp.windows.contains { $0.isVisible && $0.frame.height > 200 && $0.canBecomeMain }
            if !hasWindow { MainActor.assumeIsolated { WindowFactory.openWindow() } }
        }
    }
    /// Quitting doesn't ask each window whether it may close, so check for unsaved maps here.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        MainActor.assumeIsolated {
            for w in NSApp.orderedWindows {
                guard let doc = (w.delegate as? CloseGuard)?.workspace?.doc else { continue }
                if !doc.confirmClose(in: w) { return .terminateCancel }
            }
            return .terminateNow
        }
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

/// macOS adds AutoFill, Start Dictation and Emoji & Symbols to every Edit menu, and SwiftUI
/// rebuilds the menu as commands change, so strip them whenever items are added.
@MainActor enum EditMenuCleaner {
    private static var pending = false
    private static let systemActions: Set<String> = ["startDictation:", "orderFrontCharacterPalette:"]

    static func start() {
        clean()
        NotificationCenter.default.addObserver(forName: NSMenu.didAddItemNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { scheduleClean() }
        }
    }

    private static func scheduleClean() {
        guard !pending else { return }
        pending = true
        DispatchQueue.main.async { pending = false; clean() }
    }

    private static func isSystemItem(_ i: NSMenuItem) -> Bool {
        if let a = i.action, systemActions.contains(NSStringFromSelector(a)) { return true }
        // AutoFill: a submenu of "insert from Contacts / Passwords / Credit Cards" commands.
        if let sub = i.submenu, !sub.items.isEmpty,
           sub.items.allSatisfy({ $0.action.map { NSStringFromSelector($0).hasPrefix("_handleInsertFrom") } ?? false }) {
            return true
        }
        return false
    }

    static func clean() {
        guard let edit = NSApp.mainMenu?.items.first(where: { $0.title == "Edit" })?.submenu else { return }
        for i in edit.items.reversed() where isSystemItem(i) { edit.removeItem(i) }
        // Tidy separators left behind: none at the end, none doubled.
        while let last = edit.items.last, last.isSeparatorItem { edit.removeItem(last) }
        var prevSeparator = false
        for i in edit.items {
            if i.isSeparatorItem && prevSeparator { edit.removeItem(i) } else { prevSeparator = i.isSeparatorItem }
        }
    }
}

/// Creates editor windows directly through AppKit (used for New Window and file-open launches).
@MainActor enum WindowFactory {
    private static var windows: [NSWindow] = []

    static func openWindow() {
        let host = NSHostingController(rootView: RootView()
            .frame(minWidth: 1080, minHeight: 680)
            .preferredColorScheme(.dark))
        let w = NSWindow(contentViewController: host)
        w.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        w.setContentSize(NSSize(width: 1440, height: 900))
        w.isReleasedWhenClosed = false
        w.center()
        if let key = NSApp.keyWindow { w.setFrameTopLeftPoint(NSPoint(x: key.frame.minX + 28, y: key.frame.maxY - 28)) }
        w.makeKeyAndOrderFront(nil)
        windows.append(w)
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: w, queue: .main) { n in
            MainActor.assumeIsolated { windows.removeAll { $0 === n.object as? NSWindow } }
        }
    }
}

/// Tracks the workspace of the key window so menu commands work in every window.
@MainActor final class ActiveWorkspace: ObservableObject {
    static let shared = ActiveWorkspace()
    @Published var workspace: Workspace?
}

/// Files the OS asked us to open, consumed by the frontmost window.
@MainActor final class PendingOpen: ObservableObject {
    static let shared = PendingOpen()
    @Published var urls: [URL] = []
}

/// One window = one workspace (welcome screen or an open WAD).
@MainActor final class Workspace: ObservableObject {
    @Published var doc: EditorDocument?
    @Published var error: String?

    func open(_ url: URL) {
        guard confirmReplace() else { return }
        load(url)
    }

    private func load(_ url: URL) {
        do { doc = try EditorDocument(url: url) }
        catch { self.error = "\(url.lastPathComponent): \(error.localizedDescription)" }
    }

    /// Opening or creating a WAD replaces this window's document, so offer to save it first.
    private func confirmReplace() -> Bool { doc?.confirmClose() ?? true }

    func openPanel() {
        guard confirmReplace() else { return }
        let p = NSOpenPanel()
        p.allowedContentTypes = [UTType(filenameExtension: "wad") ?? .data]
        p.allowsOtherFileTypes = true
        p.title = "Open WAD"
        if p.runModal() == .OK, let u = p.url { load(u) }
    }

    func newMap() {
        guard confirmReplace() else { return }
        doc = EditorDocument()
    }
}

@main
struct BSP1App: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate

    var body: some Scene {
        WindowGroup {
            RootView()
                .frame(minWidth: 1080, minHeight: 680)
                .preferredColorScheme(.dark)
        }
        .windowStyle(.hiddenTitleBar)
        .windowToolbarStyle(.unifiedCompact)
        .defaultSize(width: 1440, height: 900)
        .commands { EditorCommands() }

        Settings {
            SettingsView()
                .preferredColorScheme(.dark)
        }
    }
}

struct RootView: View {
    @StateObject private var workspace = Workspace()
    @ObservedObject private var pending = PendingOpen.shared

    var body: some View {
        Group {
            if let doc = workspace.doc {
                EditorView(doc: doc)
            } else {
                WelcomeView(workspace: workspace)
            }
        }
        .ignoresSafeArea()
        .focusedSceneObject(workspace)
        .background(WindowConfigurator(workspace: workspace))
        .onAppear(perform: consumePending)
        .onChange(of: pending.urls) { _, _ in consumePending() }
        .alert("Couldn't open file", isPresented: Binding(get: { workspace.error != nil }, set: { if !$0 { workspace.error = nil } })) {
            Button("OK") { workspace.error = nil }
        } message: { Text(workspace.error ?? "") }
    }

    private func consumePending() {
        guard workspace.doc == nil, let u = pending.urls.first else { return }
        pending.urls.removeFirst()
        workspace.open(u)
    }
}

/// Makes the window feel like a single slab of hardware: transparent titlebar, dark background,
/// and registers the window's workspace as active whenever it becomes key.
struct WindowConfigurator: NSViewRepresentable {
    var workspace: Workspace

    func makeNSView(context: Context) -> ConfiguratorView {
        let v = ConfiguratorView()
        v.workspace = workspace
        return v
    }
    func updateNSView(_ nsView: ConfiguratorView, context: Context) { nsView.workspace = workspace }

    final class ConfiguratorView: NSView {
        weak var workspace: Workspace? { didSet { closeGuard.workspace = workspace } }
        private var observer: NSObjectProtocol?
        private let closeGuard = CloseGuard()

        /// SwiftUI owns the window's delegate; put the close guard in front of it (again, if
        /// SwiftUI has since replaced it).
        private func installCloseGuard(on w: NSWindow) {
            guard w.delegate !== closeGuard else { return }
            closeGuard.original = w.delegate
            w.delegate = closeGuard
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let w = window else { return }
            w.styleMask.insert(.fullSizeContentView)
            w.titlebarAppearsTransparent = true
            w.titleVisibility = .hidden
            w.backgroundColor = NSColor(hex: 0x121213)
            w.isMovableByWindowBackground = false
            w.tabbingMode = .preferred
            installCloseGuard(on: w)
            if let observer { NotificationCenter.default.removeObserver(observer) }
            observer = NotificationCenter.default.addObserver(forName: NSWindow.didBecomeKeyNotification, object: w, queue: .main) { [weak self, weak w] _ in
                MainActor.assumeIsolated {
                    ActiveWorkspace.shared.workspace = self?.workspace
                    if let self, let w { self.installCloseGuard(on: w) }
                }
            }
            if w.isKeyWindow || ActiveWorkspace.shared.workspace == nil { ActiveWorkspace.shared.workspace = workspace }
        }
    }
}

/// Stands in front of the window's own delegate so closing a window with unsaved maps asks first.
/// Every other delegate message is forwarded to the original delegate untouched.
final class CloseGuard: NSObject, NSWindowDelegate {
    weak var workspace: Workspace?
    weak var original: NSWindowDelegate?

    override func responds(to aSelector: Selector!) -> Bool {
        super.responds(to: aSelector) || (original?.responds(to: aSelector) ?? false)
    }
    override func forwardingTarget(for aSelector: Selector!) -> Any? {
        original?.responds(to: aSelector) == true ? original : super.forwardingTarget(for: aSelector)
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        let ok = MainActor.assumeIsolated { workspace?.doc?.confirmClose(in: sender) ?? true }
        guard ok else { return false }
        return original?.windowShouldClose?(sender) ?? true
    }
}

// MARK: - Menus

/// Lets standard Edit commands reach a focused text field instead of the map.
@MainActor enum TextEditing {
    static func forward(_ action: Selector) -> Bool {
        guard let r = NSApp.keyWindow?.firstResponder, r is NSText else { return false }
        return NSApp.sendAction(action, to: r, from: nil)
    }
}

struct EditorCommands: Commands {
    @ObservedObject private var active = ActiveWorkspace.shared
    @AppStorage(Preferences.collisions3DKey) private var collisions3D = false
    private var workspace: Workspace? { active.workspace }
    private var doc: EditorDocument? { active.workspace?.doc }

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New Window") { WindowFactory.openWindow() }
                .keyboardShortcut("n", modifiers: [.command, .shift])
            Button("New Map in Untitled WAD") { workspace?.newMap() }
                .keyboardShortcut("n")
            Button("Open…") { workspace?.openPanel() }
                .keyboardShortcut("o")
        }
        CommandGroup(replacing: .saveItem) {
            Button("Save") { doc?.save() }.keyboardShortcut("s")
            Button("Save As…") { doc?.saveAs() }.keyboardShortcut("s", modifiers: [.command, .shift])
        }
        CommandGroup(replacing: .undoRedo) {
            Button("Undo") { doc?.undo() }.keyboardShortcut("z")
            Button("Redo") { doc?.redo() }.keyboardShortcut("z", modifiers: [.command, .shift])
        }
        CommandGroup(replacing: .pasteboard) {
            Button("Cut") { if !TextEditing.forward(#selector(NSText.cut(_:))) { doc?.cutSelection() } }.keyboardShortcut("x")
            Button("Copy") { if !TextEditing.forward(#selector(NSText.copy(_:))) { doc?.copySelection() } }.keyboardShortcut("c")
            Button("Paste") { if !TextEditing.forward(#selector(NSText.paste(_:))) { doc?.pasteFromClipboard() } }.keyboardShortcut("v")
            Button("Paste in Place") { doc?.pasteInPlace() }.keyboardShortcut("v", modifiers: [.command, .shift])
            Divider()
            Button("Select All") { if !TextEditing.forward(#selector(NSText.selectAll(_:))) { doc?.selectAll() } }.keyboardShortcut("a")
            Button("Select None") { doc?.selectNone() }.keyboardShortcut("a", modifiers: [.command, .shift])
            Button("Invert Selection") { doc?.invertSelection() }.keyboardShortcut("i", modifiers: [.command, .shift])
            Divider()
            Button("Duplicate") { doc?.duplicateSelection() }.keyboardShortcut("d")
            Button("Delete") { doc?.deleteSelection() }
        }
        CommandGroup(replacing: .textEditing) {
            Button("Find & Replace…") { doc?.show3D = false; doc?.showFind = true }
                .keyboardShortcut("f")
        }
        CommandMenu("Map") {
            ForEach(EditMode.allCases) { m in
                Button(m.title) { doc?.setMode(m) }
            }
            Divider()
            Button("Draw Tool") { doc?.drawTool.toggle() }
            Button("3D View  (`)") { doc?.show3D.toggle() }
            Toggle("3D Collisions", isOn: $collisions3D)
            Divider()
            Button("Insert / Make Door…") { doc?.requestDoor() }.keyboardShortcut("d", modifiers: [.command, .option])
            Button("Prefab Library") { doc?.showPrefabs = true }
            Button("Import Textures…") { doc?.openImportPanel() }
                .keyboardShortcut("i", modifiers: [.command, .option])
            Button("Save Selection as Prefab…") { doc?.saveSelectionAsPrefab() }
                .keyboardShortcut("p", modifiers: [.command, .shift])
            Divider()
            Button("Rename Map…") { if let doc { doc.promptRenameMap(doc.map.name) } }
            Divider()
            Button("Join Sectors") { doc?.joinSelectedSectors(merge: false) }
                .keyboardShortcut("j")
            Button("Merge Sectors") { doc?.joinSelectedSectors(merge: true) }
                .keyboardShortcut("j", modifiers: [.command, .shift])
            Menu("Sector Gradient") {
                ForEach(SectorProperty.allCases, id: \.self) { p in
                    Button(p.rawValue) { doc?.sectorGradient(p) }
                }
            }
            Divider()
            Button("Flip Linedefs") { doc?.flipLinedefs() }
            Button("Curve Lines") { doc?.curveSelectedLines() }
            Button("Split Linedefs") { doc?.splitSelectedLinedefs() }
            Button("Zoom to Selection") { doc?.focusOnSelection() }
            Button("Frame Map") { doc?.frameRequest &+= 1 }.keyboardShortcut("0")
            Divider()
            Button("Build Nodes Now") {
                guard let doc else { return }
                let t = Date()
                doc.map.compiled = NodeBuilder.build(doc.map)
                doc.flash(String(format: "Nodes built in %.0f ms", Date().timeIntervalSince(t) * 1000))
            }
            .keyboardShortcut("b")
            Button("Test in Source Port") { doc?.testPlay() }
                .keyboardShortcut("r")
            Button("Test from 3D Camera") { doc?.testPlay(fromCamera: true) }
                .keyboardShortcut("r", modifiers: [.command, .option])
            Divider()
            Button("Choose IWAD…") { SetupModel.shared.browseIWAD() }
            Button("Choose Source Port…") { SetupModel.shared.browsePort() }
        }
    }
}

// MARK: - Settings

struct SettingsView: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack { Wordmark(); Spacer(); MicroLabel("Settings", color: Theme.textDim) }
            SectionHeader(title: "Game & Play")
            SetupPanel()
            Text("BSP-1 builds vanilla-compatible nodes on save, so any port works for testing. Changes apply to newly opened WADs.")
                .font(Theme.mono(10)).foregroundStyle(Theme.textFaint).fixedSize(horizontal: false, vertical: true)
        }
        .padding(24)
        .frame(width: 560)
        .background(Theme.panel)
    }
}
