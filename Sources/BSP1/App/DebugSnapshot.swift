import AppKit
import BSPCore

/// Developer aid: `BSP1 file.wad --snapshot out.png [--mode sectors] [--select 3] [--3d] [--floor3d 0] [--quit]`
/// renders the main window to a PNG after launch (no screen-recording permission required).
@MainActor enum DebugSnapshot {
    static func runIfRequested() {
        let args = CommandLine.arguments
        if let j = args.firstIndex(of: "--bench3d"), j + 1 < args.count {
            bench3D(map: args[j + 1]); exit(0)
        }
        if let j = args.firstIndex(of: "--hover3d"), j + 2 < args.count {
            hover3D(map: args[j + 1], to: args[j + 2]); exit(0)
        }
        if let j = args.firstIndex(of: "--door-demo"), j + 1 < args.count {
            doorDemo(to: args[j + 1]); NSApp.terminate(nil); return
        }
        if args.contains("--check-camera-start") { checkCameraStart(); return }
        if args.contains("--print-edit-menu") { printEditMenu(); return }
        if args.contains("--check-new-map") { checkNewMap(); return }
        if args.contains("--check-rename") { checkRename(); return }
        guard let i = args.firstIndex(of: "--snapshot"), i + 1 < args.count else { return }
        let out = URL(fileURLWithPath: args[i + 1])
        func value(_ flag: String) -> String? {
            guard let j = args.firstIndex(of: flag), j + 1 < args.count else { return nil }
            return args[j + 1]
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
            if let ws = ActiveWorkspace.shared.workspace, let doc = ws.doc {
                if let m = value("--mode"), let mode = EditMode(rawValue: m) { doc.setMode(mode) }
                if let s = value("--select").flatMap(Int.init) { doc.selection = [s] }
                if args.contains("--3d") { doc.show3D = true }
                if args.contains("--draw") { doc.drawTool = true }
                if args.contains("--door-remote") { doc.doorStyle.remote = true; doc.doorStyle.key = .blue }
                if args.contains("--door") {
                    doc.setMode(.linedefs)
                    doc.selection = Set(doc.map.linedefs.indices.filter { doc.map.linedefs[$0].back != nil }.prefix(1))
                    doc.requestDoor()
                }
                // --door-switch: build a remote blue door on the first doorway, then sit waiting
                // for its switch with the pointer on a nearby wall.
                if args.contains("--door-switch") {
                    let d = doc.defaults
                    doc.edit("Rooms") { m in
                        m = MapData(name: m.name)
                        m.draw(path: [Vec2(0, 0), Vec2(0, 256), Vec2(640, 256), Vec2(640, 0)], closed: true, defaults: d)
                        m.draw(path: [Vec2(320, 0), Vec2(320, 256)], closed: false, defaults: d)
                        m.things.append(Thing(x: 96, y: 128, angle: 0, type: 1))
                    }
                    doc.setMode(.linedefs)
                    doc.selection = Set(doc.map.linedefs.indices.filter { doc.map.linedefs[$0].back != nil })
                    var style = DoorStyle()
                    style.key = .blue; style.track = "DOORBLU"; style.remote = true
                    doc.buildDoors(style: style)
                    doc.focusRequest = Rect(minX: -64, minY: -192, maxX: 704, maxY: 448)
                    doc.canvas.cursor = Vec2(160, 256)
                    // --door-linked lines|sectors: link the left room's top wall as the switch, then
                    // select it (lines) or the door (sectors) to show the tag highlight.
                    if let how = value("--door-linked"), let wall = doc.map.nearestLinedef(to: Vec2(160, 256), within: 2) {
                        doc.linkDoorSwitch(wall)
                        if how == "sectors", let door = doc.map.sector(at: Vec2(320, 128)) {
                            doc.setMode(.sectors); doc.selection = [door]
                        }
                    }
                    if let p = doc.pendingDoorSwitch { print("door-switch: tag \(p.tag), switch special #\(p.special), doors \(p.doors)") }
                }
                if args.contains("--offset") { doc.paint.tool = .offset }
                if let n = value("--floor3d").flatMap(Int.init) { doc.paint.selection = [.floor(sector: n)] }
                if args.contains("--prefabs") { doc.showPrefabs = true }
                if args.contains("--find") { doc.showFind = true }
                if let list = value("--select-many") {
                    for i in list.split(separator: ",").compactMap({ Int($0) }) { doc.selection.insert(i) }
                    doc.focusOnSelection()
                }
                if args.contains("--curve-preview") { doc.curvePreview = true }
                if let shape = value("--shape").flatMap({ name in DrawShape.allCases.first { $0.rawValue.lowercased() == name } }) {
                    doc.drawTool = true
                    doc.drawShape = shape
                    if let canvas = findCanvas(), let p1 = doc.map.things.first(where: { $0.type == 1 }) {
                        canvas.shapeStart = p1.point + Vec2(-192, 64)
                        doc.canvas.cursor = p1.point + Vec2(192, 320)
                    }
                    // Is the canvas still what a click in the middle of the map hits (once the
                    // draw overlay is showing)?
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                    if let w = NSApp.keyWindow ?? NSApp.windows.first(where: { $0.isVisible }), let c = findCanvas() {
                        let mid = c.convert(NSPoint(x: c.bounds.midX, y: c.bounds.midY), to: nil)
                        let hit = w.contentView?.superview?.hitTest(mid) ?? w.contentView?.hitTest(mid)
                        print("hit-test: canvas centre → \(hit.map { String(describing: type(of: $0)) } ?? "nothing")")
                    }
                    }
                }
                // --line-snap: draw tool with one point down, pointer just inside the player's room's
                // nearest wall, to show the snap preview.
                if args.contains("--line-snap"), let canvas = findCanvas(), let p1 = doc.map.things.first(where: { $0.type == 1 }),
                   let l = doc.map.nearestLinedef(to: p1.point, within: 4096) {
                    doc.drawTool = true
                    doc.drawShape = .lines
                    let a = doc.map.start(of: l), b = doc.map.end(of: l)
                    let mid = a + (b - a) * 0.37
                    let n = (p1.point - mid).length > 0 ? (p1.point - mid) * (1 / (p1.point - mid).length) : Vec2(0, 1)
                    let far = Vec2(-n.y, n.x) * 40 + n * 160
                    canvas.drawPoints = [doc.snapped(mid + far)]
                    doc.focusRequest = Rect(minX: mid.x - 200, minY: mid.y - 200, maxX: mid.x + 200, maxY: mid.y + 200)
                    doc.canvas.cursor = mid + n * 3
                    let snap = canvas.drawSnap(doc)
                    print("line-snap: wall \(l) \(a)→\(b), pointer \(doc.canvas.cursor) → \(snap.point) on line \(snap.linedef.map(String.init) ?? "none")")
                }
                if let n = value("--place").flatMap(Int.init), n < Prefabs.builtIn.count,
                   let p1 = doc.map.things.first(where: { $0.type == 1 }), let sec = doc.map.sector(at: p1.point) {
                    doc.setMode(.sectors)
                    doc.selection = [sec]
                    doc.focusOnSelection()
                    doc.selection = []
                    doc.canvas.cursor = p1.point + Vec2(0, 128)
                    doc.beginPlacement(Prefabs.builtIn[n])
                }
                if let r = value("--recent") { for t in r.split(separator: ",").compactMap({ Int($0) }).reversed() { doc.noteThingType(t) } }
                if let t = value("--pickup").flatMap(Int.init), let p1 = doc.map.things.first(where: { $0.type == 1 }) {
                    doc.setMode(.things)
                    doc.selection = []
                    doc.focusRequest = Rect(minX: p1.x - 256, minY: p1.y - 256, maxX: p1.x + 256, maxY: p1.y + 256)
                    doc.canvas.cursor = p1.point + Vec2(64, 64)
                    doc.pickUpThing(t)
                }
                if args.contains("--paint") {
                    doc.paint.recentWalls = ["STARTAN3", "BIGDOOR2", "COMPBLUE", "SUPPORT3"]
                    doc.paint.recentFlats = ["FLOOR4_8", "NUKAGE1"]
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                capture(to: out)
                if args.contains("--quit") { exit(0) }
            }
        }
    }

    /// `BSP1 DOOM2.WAD --hover3d MAP01 out.png`: renders the player-start view with the surface
    /// straight ahead hovered (`--no-hover` for none, `--select` to also select a fan of surfaces),
    /// to check the highlights without a mouse.
    static func hover3D(map name: String, to out: String) {
        guard let path = CommandLine.arguments.dropFirst().first(where: { $0.lowercased().hasSuffix(".wad") }),
              let wad = WadCache.load(URL(fileURLWithPath: path)),
              let entry = DoomMapCodec.maps(in: wad).first(where: { $0.name == name.uppercased() }),
              let map = try? DoomMapCodec.read(entry, from: wad),
              let r = Renderer3D(map: map, resources: ResourceManager(wads: [wad])) else { print("hover3d: can't load \(name)"); return }
        let p1 = map.things.first { $0.type == 1 }
        let start = p1?.point ?? map.bounds.center
        let floor = map.sector(at: start).map { Double(map.sectors[$0].floorHeight) } ?? 0
        r.camera.position = SIMD3(start.x, start.y, floor + Camera3D.eyeHeight)
        r.camera.yaw = Double(p1?.angle ?? 90)
        r.camera.pitch = -12
        let o = r.camera.position, d = r.camera.forward
        r.hoverSurface = map.pickSurface(origin: (o.x, o.y, o.z), direction: (d.x, d.y, d.z))?.surface
        if CommandLine.arguments.contains("--no-hover") { r.hoverSurface = nil }
        if CommandLine.arguments.contains("--select") {
            // Select what lies along a fan of rays across the view (walls and flats).
            var sel = Set<SurfaceRef>()
            for dy in stride(from: -40.0, through: 40.0, by: 8) {
                for dp in [-25.0, 5.0] {
                    var c = r.camera; c.yaw += dy; c.pitch += dp
                    let f = c.forward
                    if let s = map.pickSurface(origin: (o.x, o.y, o.z), direction: (f.x, f.y, f.z))?.surface { sel.insert(s) }
                }
            }
            r.selection = sel
            r.pixelScale = 2
            print("hover3d: selected \(sel.count)")
        }
        print("hover3d: hovering \(r.hoverSurface.map { "\($0)" } ?? "nothing")")
        guard let img = r.renderImage(size: CGSize(width: 1280, height: 720)),
              let dest = CGImageDestinationCreateWithURL(URL(fileURLWithPath: out) as CFURL, "public.png" as CFString, 1, nil) else { return }
        CGImageDestinationAddImage(dest, img, nil)
        CGImageDestinationFinalize(dest)
    }

    /// `BSP1 DOOM2.WAD --bench3d MAP29`: times the 3D renderer offscreen from the player start
    /// (and the map's busiest spot by sprite count), at 2560×1440, and prints the averages.
    static func bench3D(map name: String) {
        guard let path = CommandLine.arguments.dropFirst().first(where: { $0.lowercased().hasSuffix(".wad") }),
              let wad = WadCache.load(URL(fileURLWithPath: path)),
              let entry = DoomMapCodec.maps(in: wad).first(where: { $0.name == name.uppercased() }),
              let map = try? DoomMapCodec.read(entry, from: wad) else { print("bench3d: can't load \(name)"); return }
        var stack = [wad]
        if wad.kind == .pwad, let iw = Preferences.iwadPath, let i = WadCache.load(URL(fileURLWithPath: iw)) { stack.insert(i, at: 0) }
        let res = ResourceManager(wads: stack)
        guard let r = Renderer3D(map: map, resources: res) else { print("bench3d: no Metal"); return }
        let start = map.things.first { $0.type == 1 }?.point ?? map.bounds.center
        let floor = map.sector(at: start).map { Double(map.sectors[$0].floorHeight) } ?? 0
        r.camera.position = SIMD3(start.x, start.y, floor + Camera3D.eyeHeight)
        _ = r.benchmark(frames: 20, size: CGSize(width: 2560, height: 1440))   // warm texture uploads
        let a = r.benchmark(frames: 240, size: CGSize(width: 2560, height: 1440))
        // Flying high over the middle of the map sees most of it at once: the worst case.
        let c = map.bounds.center
        r.camera.position = SIMD3(c.x, c.y, 1200); r.camera.pitch = -35
        let b = r.benchmark(frames: 240, size: CGSize(width: 2560, height: 1440))
        // An edit (one texture change) rebuilds the scene: time that too.
        var edited = map
        var rebuild = 0.0
        for i in 0..<10 {
            if let sd = edited.linedefs[i].front { edited.sidedefs[sd].middle = i % 2 == 0 ? "STARTAN3" : "STARG3" }
            let t = CACurrentMediaTime()
            r.update(map: edited, resources: res)
            rebuild += CACurrentMediaTime() - t
        }
        print(String(format: "bench3d %@ (%d lines, %d things) 2560x1440 — start: cpu %.3f ms gpu %.3f ms · overview: cpu %.3f ms gpu %.3f ms · edit rebuild %.2f ms",
                     name, map.linedefs.count, map.things.count, a.cpu, a.gpu, b.cpu, b.gpu, rebuild / 10 * 1000))
    }

    /// Builds two rooms joined by an inserted keyed door and renders them in 3D.
    static func doorDemo(to path: String) {
        guard let iwad = Preferences.iwadPath, let wad = WadCache.load(URL(fileURLWithPath: iwad)) else { return }
        let res = ResourceManager(wads: [wad])
        var m = MapData(name: "MAP01")
        var d = EditDefaults()
        d.wall = "STARTAN3"; d.ceilingHeight = 160
        m.draw(path: [Vec2(0, 0), Vec2(0, 256), Vec2(256, 256), Vec2(256, 0)], closed: true, defaults: d)
        m.draw(path: [Vec2(448, 0), Vec2(448, 256), Vec2(704, 256), Vec2(704, 0)], closed: true, defaults: d)
        d.ceilingHeight = 128
        m.draw(path: [Vec2(256, 64), Vec2(256, 192), Vec2(448, 192), Vec2(448, 64)], closed: true, defaults: d)
        m.draw(path: [Vec2(352, 64), Vec2(352, 192)], closed: false, defaults: d)
        guard let line = m.nearestLinedef(to: Vec2(352, 128), within: 2) else { print("no doorway line"); return }
        var style = DoorStyle()
        style.face = "BIGDOOR2"; style.key = .red; style.track = "DOORRED"
        do {
            try m.insertDoor(at: line, style: style, defaults: d) { res.textureDefs[$0]?.width }
        } catch { print("door failed: \(error.localizedDescription)"); return }
        m.things.append(Thing(x: 120, y: 128, angle: 0, type: 1))
        print("sectors \(m.sectors.count) lines \(m.linedefs.count) issues: \(MapChecker.check(m, resources: res).map(\.message))")
        guard let img = Renderer3D.snapshot(map: m, resources: res, position: Vec2(200, 118), angle: 6, size: CGSize(width: 960, height: 600)) else { return }
        let rep = NSBitmapImageRep(cgImage: img)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }

    /// `BSP1 file.wad --check-camera-start`: prints player 1's start in the test WAD that
    /// Play from 3D Camera would write, with the camera 64 units off the real start.
    static func checkCameraStart() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
            guard let doc = ActiveWorkspace.shared.workspace?.doc,
                  let p1 = doc.map.things.first(where: { $0.type == 1 }) else { print("check: no doc"); exit(1) }
            doc.camera3D = CameraMark(position: p1.point + Vec2(64, 0), yaw: 180)
            let out = doc.preparedWad(playerStart: doc.cameraMark)
            let entry = DoomMapCodec.maps(in: out).first { $0.name == doc.map.name }
            let start = entry.flatMap { try? DoomMapCodec.read($0, from: out) }?.things.first { $0.type == 1 }
            print("check: map \(doc.map.name) real start \(Int(p1.x)),\(Int(p1.y)) \(p1.angle)° → test WAD start",
                  start.map { "\(Int($0.x)),\(Int($0.y)) \($0.angle)°" } ?? "MISSING")
            exit(start == nil ? 1 : 0)
        }
    }

    /// `BSP1 --check-new-map`: makes a new untitled map with the configured IWAD and prints its
    /// name, the game style and the naming warning a MAP01 would get.
    static func checkNewMap() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
            guard let ws = ActiveWorkspace.shared.workspace else { print("check: no window"); exit(1) }
            ws.newMap()
            guard let doc = ws.doc else { exit(1) }
            print("check: IWAD \(doc.iwadURL?.lastPathComponent ?? "none") · style \(doc.gameNaming.map { "\($0)" } ?? "unknown") · new map \(doc.map.name)")
            print("check: MAP01 here →", MapChecker.namingIssue(mapName: "MAP01", game: doc.gameNaming)?.message ?? "no warning")
            exit(0)
        }
    }

    /// `BSP1 --check-rename`: a MAP01 made under the configured IWAD, edited, renamed to the
    /// game's style, then undone; prints what the WAD and editor hold at each step.
    static func checkRename() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
            guard let ws = ActiveWorkspace.shared.workspace else { print("check: no window"); exit(1) }
            let doc = EditorDocument(newMapNamed: "MAP01")
            ws.doc = doc
            doc.edit("Light Level") { $0.sectors[0].light = 200 }
            print("check: before · map \(doc.map.name) · style \(doc.gameNaming.map { "\($0)" } ?? "?") · suggestion \(doc.suggestedMapName ?? "none")")
            print("check: rename to POOP →", doc.renameMap("MAP01", to: "POOP") ?? "ok")
            print("check: free names \(doc.freeMapNames.prefix(3).joined(separator: ", "))… (\(doc.freeMapNames.count))")
            print("check: rename →", doc.renameMap("MAP01", to: doc.suggestedMapName ?? "") ?? "ok", "· map \(doc.map.name)")
            doc.undo()
            print("check: after undo · map \(doc.map.name) · light \(doc.map.sectors[0].light)")
            let out = doc.preparedWad()
            print("check: saved maps \(DoomMapCodec.maps(in: out).map(\.name))")
            let issues = MapChecker.namingIssue(mapName: doc.map.name, game: doc.gameNaming)
            print("check: naming warning →", issues?.message ?? "none")
            exit(0)
        }
    }

    static func findCanvas() -> MapCanvasView? {
        func search(_ v: NSView) -> MapCanvasView? {
            if let c = v as? MapCanvasView { return c }
            for s in v.subviews { if let c = search(s) { return c } }
            return nil
        }
        for w in NSApp.windows { if let v = w.contentView, let c = search(v) { return c } }
        return nil
    }

    /// `BSP1 --print-edit-menu`: lists the Edit menu's items and actions, then quits.
    static func printEditMenu() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
            let edit = NSApp.mainMenu?.items.first { $0.title == "Edit" }?.submenu
            func dump(_ m: NSMenu?, _ indent: String) {
                for i in m?.items ?? [] {
                    print("menu:", indent + (i.isSeparatorItem ? "———" : i.title), i.action.map { NSStringFromSelector($0) } ?? "")
                    if let sub = i.submenu { dump(sub, indent + "  ") }
                }
            }
            dump(edit, "")
            exit(0)
        }
    }

    static func capture(to url: URL) {
        let main = NSApp.windows.first(where: { $0.isVisible && $0.frame.height > 200 && $0.sheetParent == nil })
        guard let w = main?.attachedSheet ?? main,
              let view = w.contentView?.superview ?? w.contentView else { return }
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        // Metal layers don't participate in cacheDisplay; composite them via CALayer rendering.
        if let png = rep.representation(using: .png, properties: [:]) { try? png.write(to: url) }
    }
}
