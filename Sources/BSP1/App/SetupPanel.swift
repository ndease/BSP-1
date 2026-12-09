import SwiftUI
import AppKit
import UniformTypeIdentifiers
import BSPCore

/// Shared IWAD / source-port configuration, observed by the welcome screen and the Settings window.
@MainActor final class SetupModel: ObservableObject {
    static let shared = SetupModel()

    @Published private(set) var iwadPath: String?
    @Published private(set) var portPath: String?
    @Published var portArgs: String { didSet { Preferences.sourcePortArgs = portArgs } }
    @Published var message: (text: String, isError: Bool)?
    @Published private(set) var detectedIWADs: [URL] = []
    @Published private(set) var detectedPorts: [String] = []

    var iwadIsAuto: Bool { Preferences.explicitIWADPath == nil }
    var portIsAuto: Bool { Preferences.explicitSourcePortPath == nil }

    private init() {
        portArgs = Preferences.sourcePortArgs
        refresh()
    }

    func refresh() {
        detectedIWADs = Preferences.detectIWADs()
        detectedPorts = Preferences.portCandidates.filter { FileManager.default.isExecutableFile(atPath: $0) }
        iwadPath = Preferences.iwadPath
        portPath = Preferences.sourcePortPath
    }

    // MARK: IWAD

    func browseIWAD() {
        let p = NSOpenPanel()
        p.title = "Choose an IWAD"
        p.message = "Pick the game data file your maps are built on, such as DOOM2.WAD or DOOM.WAD."
        p.prompt = "Use IWAD"
        p.allowedContentTypes = [UTType(filenameExtension: "wad") ?? .data]
        p.allowsOtherFileTypes = true
        p.canChooseDirectories = false
        p.directoryURL = iwadPath.map { URL(fileURLWithPath: $0).deletingLastPathComponent() }
            ?? URL(fileURLWithPath: ("~/Documents" as NSString).expandingTildeInPath)
        guard p.runModal() == .OK, let url = p.url else { return }
        useIWAD(url)
    }

    func useIWAD(_ url: URL) {
        switch Self.wadKind(at: url) {
        case .iwad?:
            Preferences.iwadPath = url.path
            message = ("IWAD set to \(url.lastPathComponent)", false)
        case .pwad?:
            message = ("\(url.lastPathComponent) is a PWAD (a mod), not an IWAD. Open it with OPEN instead.", true)
            return
        case nil:
            message = ("\(url.lastPathComponent) isn't a readable WAD file.", true)
            return
        }
        refresh()
    }

    func resetIWAD() {
        Preferences.iwadPath = nil
        message = ("IWAD will be detected automatically", false)
        refresh()
    }

    static func wadKind(at url: URL) -> WadKind? {
        guard let h = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? h.close() }
        guard let d = try? h.read(upToCount: 4), d.count == 4 else { return nil }
        return WadKind(rawValue: String(decoding: d, as: UTF8.self).uppercased())
    }

    // MARK: Source port

    func browsePort() {
        let p = NSOpenPanel()
        p.title = "Choose a source port"
        p.message = "Pick the Doom engine used by PLAY, such as an app like GZDoom.app or a binary like crispy-doom."
        p.prompt = "Use Port"
        p.canChooseDirectories = false
        p.treatsFilePackagesAsDirectories = false
        p.allowedContentTypes = [.application, .unixExecutable, .executable]
        p.allowsOtherFileTypes = true
        p.directoryURL = URL(fileURLWithPath: "/Applications")
        guard p.runModal() == .OK, let url = p.url else { return }
        usePort(url)
    }

    func usePort(_ url: URL) {
        var exe = url
        if url.pathExtension.lowercased() == "app" {
            guard let e = Bundle(url: url)?.executableURL else {
                message = ("Couldn't find the program inside \(url.lastPathComponent).", true)
                return
            }
            exe = e
        }
        guard FileManager.default.isExecutableFile(atPath: exe.path) else {
            message = ("\(exe.lastPathComponent) isn't an executable program.", true)
            return
        }
        Preferences.sourcePortPath = exe.path
        message = ("Source port set to \(Self.portName(exe.path))", false)
        refresh()
    }

    func resetPort() {
        Preferences.sourcePortPath = nil
        message = ("Source port will be detected automatically", false)
        refresh()
    }

    /// Friendly name: "GZDoom" for an app bundle binary, otherwise the binary name.
    static func portName(_ path: String) -> String {
        let comps = URL(fileURLWithPath: path).pathComponents
        if let app = comps.first(where: { $0.hasSuffix(".app") }) { return String(app.dropLast(4)) }
        return URL(fileURLWithPath: path).lastPathComponent
    }

    static func gameName(_ url: URL) -> String {
        switch url.lastPathComponent.lowercased() {
        case "doom2.wad": return "Doom II"
        case "doom.wad": return "The Ultimate Doom"
        case "doom1.wad": return "Doom Shareware"
        case "plutonia.wad": return "The Plutonia Experiment"
        case "tnt.wad": return "TNT: Evilution"
        case "freedoom1.wad": return "Freedoom: Phase 1"
        case "freedoom2.wad": return "Freedoom: Phase 2"
        case "doom2bfg.wad": return "Doom II (BFG)"
        default: return "IWAD"
        }
    }
}

/// A configuration "cartridge slot": status LED, current file, detected options, and Browse.
struct SetupSlot<Detected: Hashable>: View {
    var title: String
    var value: String?
    var detail: String?
    var isAuto: Bool
    var icon: String
    var detected: [Detected]
    var detectedLabel: (Detected) -> String
    var onPickDetected: (Detected) -> Void
    var onBrowse: () -> Void
    var onReset: () -> Void

    @State private var hovering = false

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 5).fill(Theme.key)
                Image(systemName: icon).font(.system(size: 14, weight: .medium)).foregroundStyle(value == nil ? Theme.textFaint : Theme.text)
            }
            .frame(width: 40, height: 40)
            .overlay(alignment: .topLeading) {
                Circle().fill(value == nil ? Theme.thingAmber : Theme.sectorGreen)
                    .frame(width: 5, height: 5)
                    .shadow(color: (value == nil ? Theme.thingAmber : Theme.sectorGreen).opacity(0.8), radius: 3)
                    .padding(5)
            }

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    MicroLabel(title, color: Theme.textFaint, size: 8)
                    if value != nil {
                        Text(isAuto ? "AUTO" : "CHOSEN")
                            .font(Theme.mono(7.5, .bold))
                            .foregroundStyle(isAuto ? Theme.textDim : Theme.base)
                            .padding(.horizontal, 4).frame(height: 12)
                            .background(RoundedRectangle(cornerRadius: 2).fill(isAuto ? Theme.key : Theme.text))
                    }
                }
                Text(value.map { URL(fileURLWithPath: $0).lastPathComponent } ?? "Not set")
                    .font(Theme.mono(12, .semibold))
                    .foregroundStyle(value == nil ? Theme.thingAmber : Theme.text)
                    .lineLimit(1)
                Text(detail ?? value.map { ($0 as NSString).deletingLastPathComponent.replacingOccurrences(of: NSHomeDirectory(), with: "~") } ?? "Browse to choose one")
                    .font(Theme.mono(9)).foregroundStyle(Theme.textFaint)
                    .lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: 8)

            Menu {
                if detected.isEmpty {
                    Text("Nothing detected")
                } else {
                    Section("Detected") {
                        ForEach(detected, id: \.self) { d in Button(detectedLabel(d)) { onPickDetected(d) } }
                    }
                }
                Divider()
                Button("Browse…", action: onBrowse)
                if !isAuto { Button("Reset to Auto-detect", action: onReset) }
            } label: {
                Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold))
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .focusable(false)
            .frame(width: 28, height: 28)
            .background(RoundedRectangle(cornerRadius: 5).fill(Theme.key))
            .help("Detected \(title.lowercased())s")

            HardwareKey(title: "BROWSE", glyph: "…", led: Theme.accent, width: 70, height: 34, action: onBrowse)
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 7).fill(hovering ? Theme.raised : Theme.panel.opacity(0.9)))
        .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Theme.hairline, lineWidth: 0.5))
        .onHover { hovering = $0 }
    }
}

/// IWAD + source port slots, plus extra launch arguments.
struct SetupPanel: View {
    @ObservedObject var model = SetupModel.shared
    var showArgs = true

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            SetupSlot(
                title: "IWAD · game data", value: model.iwadPath,
                detail: model.iwadPath.map { SetupModel.gameName(URL(fileURLWithPath: $0)) + " · " + ($0 as NSString).deletingLastPathComponent.replacingOccurrences(of: NSHomeDirectory(), with: "~") },
                isAuto: model.iwadIsAuto, icon: "opticaldisc",
                detected: model.detectedIWADs,
                detectedLabel: { "\(SetupModel.gameName($0)) — \($0.lastPathComponent)" },
                onPickDetected: { model.useIWAD($0) },
                onBrowse: { model.browseIWAD() },
                onReset: { model.resetIWAD() })
            SetupSlot(
                title: "Source port · play", value: model.portPath,
                detail: model.portPath.map { SetupModel.portName($0) + " · " + ($0 as NSString).deletingLastPathComponent.replacingOccurrences(of: NSHomeDirectory(), with: "~") },
                isAuto: model.portIsAuto, icon: "play.rectangle",
                detected: model.detectedPorts,
                detectedLabel: { SetupModel.portName($0) + " — " + $0 },
                onPickDetected: { model.usePort(URL(fileURLWithPath: $0)) },
                onBrowse: { model.browsePort() },
                onReset: { model.resetPort() })
            if showArgs {
                HStack(spacing: 8) {
                    MicroLabel("Args", color: Theme.textFaint, size: 8).frame(width: 40, alignment: .leading).padding(.leading, 10)
                    TextField("e.g. -complevel 9 -fast", text: $model.portArgs)
                        .textFieldStyle(.plain).font(Theme.mono(10.5))
                        .padding(.horizontal, 8).frame(height: 26)
                        .background(RoundedRectangle(cornerRadius: 4).fill(Theme.raised))
                }
            }
            if let m = model.message {
                HStack(spacing: 6) {
                    Circle().fill(m.isError ? Theme.danger : Theme.sectorGreen).frame(width: 5, height: 5)
                    Text(m.text).font(Theme.mono(9.5)).foregroundStyle(m.isError ? Theme.danger : Theme.textDim)
                        .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                }
                .padding(.leading, 4)
                .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.15), value: model.message?.text)
        .onAppear { model.refresh() }
    }
}

/// Compact top-bar controls: an IWAD chip and a source-port chip, each popping a menu of
/// detected options, Browse… and Reset, plus a key that opens the full setup panel.
struct SetupChips: View {
    @ObservedObject var model = SetupModel.shared
    @State private var showPanel = false

    var body: some View {
        HStack(spacing: 4) {
            chip(label: "IWAD", value: model.iwadPath.map { URL(fileURLWithPath: $0).deletingPathExtension().lastPathComponent.uppercased() },
                 isAuto: model.iwadIsAuto, help: "Game data used for textures, things and Play") { iwadMenu() }
            chip(label: "PORT", value: model.portPath.map(SetupModel.portName),
                 isAuto: model.portIsAuto, help: "Source port launched by Play (⌘R)") { portMenu() }
            IconKey(systemName: "slider.horizontal.3", active: showPanel, help: "Game & play setup") { showPanel.toggle() }
                .popover(isPresented: $showPanel, arrowEdge: .bottom) {
                    VStack(alignment: .leading, spacing: 10) {
                        SectionHeader(title: "Game & Play", trailing: model.iwadPath != nil && model.portPath != nil ? "Ready" : "Needs attention")
                        SetupPanel()
                    }
                    .padding(16).frame(width: 460).background(Theme.panel)
                }
        }
        .onAppear { model.refresh() }
    }

    private func iwadMenu() -> NSMenu {
        let m = NSMenu()
        header(m, model.detectedIWADs.isEmpty ? "No IWADs detected" : "Detected")
        for u in model.detectedIWADs {
            let i = ClosureMenuItem(title: "\(SetupModel.gameName(u)) — \(u.lastPathComponent)", keyEquivalent: "") { model.useIWAD(u) }
            i.state = model.iwadPath == u.path ? .on : .off
            i.toolTip = u.path
            m.addItem(i)
        }
        m.addItem(.separator())
        m.addItem(ClosureMenuItem(title: "Browse for IWAD…", keyEquivalent: "") { model.browseIWAD() })
        if !model.iwadIsAuto { m.addItem(ClosureMenuItem(title: "Reset to Auto-detect", keyEquivalent: "") { model.resetIWAD() }) }
        return m
    }

    private func portMenu() -> NSMenu {
        let m = NSMenu()
        header(m, model.detectedPorts.isEmpty ? "No source ports detected" : "Detected")
        for p in model.detectedPorts {
            let i = ClosureMenuItem(title: SetupModel.portName(p), keyEquivalent: "") { model.usePort(URL(fileURLWithPath: p)) }
            i.state = model.portPath == p ? .on : .off
            i.toolTip = p
            m.addItem(i)
        }
        m.addItem(.separator())
        m.addItem(ClosureMenuItem(title: "Browse for Source Port…", keyEquivalent: "") { model.browsePort() })
        if !model.portIsAuto { m.addItem(ClosureMenuItem(title: "Reset to Auto-detect", keyEquivalent: "") { model.resetPort() }) }
        m.addItem(.separator())
        m.addItem(ClosureMenuItem(title: "Launch Arguments…", keyEquivalent: "") { showPanel = true })
        return m
    }

    private func header(_ m: NSMenu, _ title: String) {
        let h = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        h.isEnabled = false
        m.addItem(h)
    }

    private func chip(label: String, value: String?, isAuto: Bool, help: String, menu: @escaping () -> NSMenu) -> some View {
        SetupChip(label: label, value: value, chosen: value != nil && !isAuto, help: help, menu: menu)
    }
}

private struct SetupChip: View {
    var label: String
    var value: String?
    var chosen: Bool
    var help: String
    var menu: () -> NSMenu
    @State private var hovering = false

    var body: some View {
        Button {
            menu().popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
        } label: {
            HStack(spacing: 6) {
                Circle().fill(value == nil ? Theme.thingAmber : Theme.sectorGreen).frame(width: 5, height: 5)
                    .shadow(color: (value == nil ? Theme.thingAmber : Theme.sectorGreen).opacity(0.7), radius: 2)
                VStack(alignment: .leading, spacing: 0) {
                    Text(label + (chosen ? " · SET" : "")).font(Theme.mono(7, .semibold)).tracking(0.8).foregroundStyle(Theme.textFaint)
                    Text(value ?? "NOT SET").font(Theme.mono(10, .bold)).foregroundStyle(value == nil ? Theme.thingAmber : Theme.text)
                        .lineLimit(1).truncationMode(.tail)
                }
                .frame(maxWidth: 92, alignment: .leading)
                Image(systemName: "chevron.down").font(.system(size: 7, weight: .bold)).foregroundStyle(Theme.textFaint)
            }
            .padding(.horizontal, 8).frame(height: 30)
            .background(RoundedRectangle(cornerRadius: 5).fill(hovering ? Theme.raised : Theme.key))
            .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Theme.hairline, lineWidth: 0.5))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .onHover { hovering = $0 }
        .help(help)
    }
}
