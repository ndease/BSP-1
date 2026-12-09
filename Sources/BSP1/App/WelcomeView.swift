import SwiftUI
import UniformTypeIdentifiers
import BSPCore

struct WelcomeView: View {
    @ObservedObject var workspace: Workspace
    @State private var recent = Preferences.recentFiles.filter { FileManager.default.fileExists(atPath: $0) }
    @State private var preview: MapData?
    @State private var dropping = false
    @ObservedObject private var setup = SetupModel.shared

    var body: some View {
        ZStack {
            Theme.canvas.ignoresSafeArea()
            if let preview { MapSilhouette(map: preview).opacity(0.5).padding(60) }
            LinearGradient(colors: [Theme.canvas.opacity(0.0), Theme.canvas.opacity(0.95)], startPoint: .top, endPoint: .bottom)
                .allowsHitTesting(false)

            VStack(spacing: 0) {
                Spacer()
                HStack(alignment: .bottom, spacing: 48) {
                    hero
                    Spacer()
                    VStack(alignment: .leading, spacing: 18) {
                        VStack(alignment: .leading, spacing: 0) {
                            SectionHeader(title: "Setup", trailing: setup.iwadPath != nil && setup.portPath != nil ? "Ready" : "Needs attention",
                                          color: Theme.textDim)
                            SetupPanel()
                        }
                        recentList
                    }
                    .frame(width: 440)
                }
                .padding(.horizontal, 56)
                Rectangle().fill(Theme.hairline).frame(height: 0.5).padding(.top, 36)
                footer
            }
            if dropping {
                RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.accent, style: StrokeStyle(lineWidth: 2, dash: [8, 6]))
                    .padding(20)
                    .overlay(MicroLabel("Drop WAD to open", color: Theme.accent, size: 12))
            }
        }
        .onDrop(of: [.fileURL], isTargeted: $dropping) { providers in
            guard let p = providers.first else { return false }
            _ = p.loadObject(ofClass: URL.self) { url, _ in
                if let url { DispatchQueue.main.async { workspace.open(url) } }
            }
            return true
        }
        .task { loadPreview() }
        .onChange(of: setup.iwadPath) { _, _ in loadPreview() }
    }

    private var hero: some View {
        VStack(alignment: .leading, spacing: 22) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text("BSP-1").font(.system(size: 64, weight: .heavy)).tracking(-2).foregroundStyle(Theme.text)
                    Circle().fill(Theme.accent).frame(width: 12, height: 12)
                }
                MicroLabel("Doom level editor  ·  v0.1", color: Theme.textDim, size: 11)
            }
            HStack(spacing: 8) {
                HardwareKey(title: "OPEN", glyph: "⌘O", led: Theme.text, width: 76, height: 44) { workspace.openPanel() }
                HardwareKey(title: "NEW MAP", glyph: "⌘N", led: Theme.accent, width: 96, height: 44) { workspace.newMap() }
                ForEach(setup.detectedIWADs.prefix(4), id: \.self) { u in
                    HardwareKey(title: u.deletingPathExtension().lastPathComponent.uppercased(), glyph: "IWAD", led: Theme.sectorGreen, width: 92, height: 44) {
                        workspace.open(u)
                    }
                }
            }
        }
    }

    private var recentList: some View {
        VStack(alignment: .leading, spacing: 2) {
            SectionHeader(title: "Recent", trailing: "\(recent.count)")
            if recent.isEmpty {
                Text("Nothing yet. Drop a WAD anywhere.").font(Theme.mono(11)).foregroundStyle(Theme.textFaint)
            }
            ForEach(recent.prefix(5), id: \.self) { path in
                RecentRow(path: path) { workspace.open(URL(fileURLWithPath: path)) }
            }
        }
    }

    private var footer: some View {
        HStack(spacing: 20) {
            status("Format", "Doom / Boom", ok: true)
            status("Nodes", "Built on save", ok: true)
            Spacer()
            MicroLabel("⌘,  Settings", color: Theme.textFaint)
        }
        .padding(.horizontal, 56)
        .frame(height: 44)
    }

    private func status(_ k: String, _ v: String, ok: Bool) -> some View {
        HStack(spacing: 6) {
            Circle().fill(ok ? Theme.sectorGreen : Theme.thingAmber).frame(width: 5, height: 5)
            MicroLabel(k, color: Theme.textFaint)
            Text(v).font(Theme.mono(10, .medium)).foregroundStyle(Theme.textDim)
        }
    }

    private func loadPreview() {
        guard let path = setup.iwadPath, let wad = WadCache.load(URL(fileURLWithPath: path)) else { preview = nil; return }
        let entries = DoomMapCodec.maps(in: wad)
        if let e = entries.first(where: { $0.name == "MAP01" || $0.name == "E1M1" }) ?? entries.first {
            preview = try? DoomMapCodec.read(e, from: wad)
        }
    }
}

private struct RecentRow: View {
    var path: String
    var action: () -> Void
    @State private var hovering = false
    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                RoundedRectangle(cornerRadius: 1).fill(hovering ? Theme.accent : Theme.hairlineStrong).frame(width: 3, height: 14)
                VStack(alignment: .leading, spacing: 1) {
                    Text(URL(fileURLWithPath: path).lastPathComponent).font(Theme.mono(11, .semibold)).foregroundStyle(Theme.text)
                    Text((path as NSString).deletingLastPathComponent.replacingOccurrences(of: NSHomeDirectory(), with: "~"))
                        .font(Theme.mono(9)).foregroundStyle(Theme.textFaint).lineLimit(1).truncationMode(.middle)
                }
                Spacer()
                Image(systemName: "arrow.right").font(.system(size: 9, weight: .bold)).foregroundStyle(hovering ? Theme.accent : .clear)
            }
            .padding(.vertical, 6).padding(.horizontal, 6)
            .background(RoundedRectangle(cornerRadius: 4).fill(hovering ? Theme.panel : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

/// A line drawing of a map, used as the welcome-screen backdrop.
struct MapSilhouette: View {
    var map: MapData
    var body: some View {
        Canvas { ctx, size in
            let b = map.bounds
            let s = min(size.width / b.width, size.height / b.height)
            let ox = (size.width - b.width * s) / 2, oy = (size.height - b.height * s) / 2
            func pt(_ v: Vec2) -> CGPoint { CGPoint(x: ox + (v.x - b.minX) * s, y: size.height - (oy + (v.y - b.minY) * s)) }
            var one = Path(), two = Path()
            for i in map.linedefs.indices {
                if map.linedefs[i].back == nil {
                    one.move(to: pt(map.start(of: i))); one.addLine(to: pt(map.end(of: i)))
                } else {
                    two.move(to: pt(map.start(of: i))); two.addLine(to: pt(map.end(of: i)))
                }
            }
            ctx.stroke(two, with: .color(Theme.hairlineStrong), lineWidth: 0.75)
            ctx.stroke(one, with: .color(Theme.textFaint), lineWidth: 1)
            if let p1 = map.things.first(where: { $0.type == 1 }) {
                let p = pt(p1.point)
                ctx.fill(Path(ellipseIn: CGRect(x: p.x - 4, y: p.y - 4, width: 8, height: 8)), with: .color(Theme.accent))
            }
        }
    }
}

enum AppIcon {
    /// Draws the app icon: an off-white device slab with a black "screen" and an orange signal dot.
    static func make(size: CGFloat = 512) -> NSImage? {
        let img = NSImage(size: NSSize(width: size, height: size))
        img.lockFocus()
        defer { img.unlockFocus() }
        guard let ctx = NSGraphicsContext.current?.cgContext else { return nil }
        let inset = size * 0.1
        let body = CGRect(x: inset, y: inset, width: size - inset * 2, height: size - inset * 2)
        let bodyPath = CGPath(roundedRect: body, cornerWidth: size * 0.18, cornerHeight: size * 0.18, transform: nil)
        ctx.setShadow(offset: CGSize(width: 0, height: -size * 0.015), blur: size * 0.04, color: NSColor.black.withAlphaComponent(0.4).cgColor)
        ctx.addPath(bodyPath); ctx.setFillColor(NSColor(hex: 0xE9E6DF).cgColor); ctx.fillPath()
        ctx.setShadow(offset: .zero, blur: 0)
        // Screen
        let screen = body.insetBy(dx: size * 0.09, dy: size * 0.09).offsetBy(dx: 0, dy: size * 0.04)
        let scr = CGRect(x: screen.minX, y: screen.minY + screen.height * 0.22, width: screen.width, height: screen.height * 0.78)
        ctx.addPath(CGPath(roundedRect: scr, cornerWidth: size * 0.05, cornerHeight: size * 0.05, transform: nil))
        ctx.setFillColor(NSColor(hex: 0x0C0C0D).cgColor); ctx.fillPath()
        // Map glyph
        ctx.setStrokeColor(NSColor(hex: 0xECE9E2).cgColor); ctx.setLineWidth(size * 0.014); ctx.setLineJoin(.miter)
        let g = scr.insetBy(dx: scr.width * 0.18, dy: scr.height * 0.2)
        let pts: [CGPoint] = [
            CGPoint(x: g.minX, y: g.minY), CGPoint(x: g.minX, y: g.maxY), CGPoint(x: g.midX, y: g.maxY),
            CGPoint(x: g.midX, y: g.midY + g.height * 0.1), CGPoint(x: g.maxX, y: g.midY + g.height * 0.1),
            CGPoint(x: g.maxX, y: g.minY),
        ]
        ctx.addLines(between: pts); ctx.closePath(); ctx.strokePath()
        ctx.setFillColor(NSColor(hex: 0xFF5A1F).cgColor)
        let d = size * 0.06
        ctx.fillEllipse(in: CGRect(x: g.minX + g.width * 0.25 - d / 2, y: g.minY + g.height * 0.35 - d / 2, width: d, height: d))
        // Hardware keys
        let ky = body.minY + size * 0.075
        for i in 0..<4 {
            let kw = size * 0.11
            let kx = body.minX + size * 0.1 + CGFloat(i) * (kw + size * 0.035)
            ctx.addPath(CGPath(roundedRect: CGRect(x: kx, y: ky, width: kw, height: size * 0.07), cornerWidth: size * 0.015, cornerHeight: size * 0.015, transform: nil))
            ctx.setFillColor(i == 3 ? NSColor(hex: 0xFF5A1F).cgColor : NSColor(hex: 0x2A2A2D).cgColor)
            ctx.fillPath()
        }
        return img
    }
}
