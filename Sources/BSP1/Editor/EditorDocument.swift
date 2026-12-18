import Foundation
import AppKit
import SwiftUI
import BSPCore

enum EditMode: String, CaseIterable, Identifiable {
    case vertices, linedefs, sectors, things
    var id: String { rawValue }

    var short: String {
        switch self { case .vertices: "VERT"; case .linedefs: "LINE"; case .sectors: "SECT"; case .things: "THNG" }
    }
    var title: String {
        switch self { case .vertices: "Vertices"; case .linedefs: "Linedefs"; case .sectors: "Sectors"; case .things: "Things" }
    }
    var key: String {
        switch self { case .vertices: "V"; case .linedefs: "L"; case .sectors: "S"; case .things: "T" }
    }
    var color: Color {
        switch self {
        case .vertices: Theme.vertexBlue
        case .linedefs: Theme.lineWhite
        case .sectors: Theme.sectorGreen
        case .things: Theme.thingAmber
        }
    }
}

/// High-frequency canvas state, kept separate so mouse movement doesn't re-render the whole UI.
@MainActor final class CanvasState: ObservableObject {
    @Published var cursor = Vec2.zero
    @Published var hover: Int?
    @Published var hoverSector: Int?
    @Published var zoom: Double = 1
    @Published var drawLength: Double?
}

struct UndoEntry {
    var label: String
    var map: MapData
    var mode: EditMode
    var selection: Set<Int>
    /// Set by steps that change the WAD's resources (texture imports); undo restores it.
    var wad: WadFile? = nil
}

enum DrawShape: String, CaseIterable, Identifiable {
    case lines = "Lines", rectangle = "Rect", ellipse = "Ellipse", grid = "Grid"
    var id: String { rawValue }
}

/// How Curve Lines bends each selected line.
struct CurveSettings: Equatable {
    var degrees = 90
    var segments = 8
    /// Bulge away from the line's front side (so a room's wall pushes outward).
    var outward = true
    /// Signed angle for `MapData.curve`: positive bulges left of v1→v2, away from the front.
    var signedDegrees: Double { Double(outward ? degrees : -degrees) }
}

/// The 3D camera's place on the map: position and facing (degrees, Doom convention).
struct CameraMark: Equatable {
    var position: Vec2
    var yaw: Double
}

@MainActor final class EditorDocument: ObservableObject, Identifiable {
    let id = UUID()

    // File
    @Published private(set) var url: URL?
    @Published private(set) var wad: WadFile
    @Published private(set) var maps: [MapEntry] = []
    @Published var isDirty = false
    private var modifiedMaps = Set<String>()

    // Editing state
    @Published var map: MapData { didSet { version &+= 1 } }
    @Published var mode: EditMode = .linedefs
    @Published var selection = Set<Int>() { didSet { syncSelectionOrder() } }
    /// The selection in the order it was made (click order; a box adds its items by index).
    /// Join keeps the first sector's settings, and gradients run from first to last.
    private(set) var selectionOrder: [Int] = []

    private func syncSelectionOrder() {
        selectionOrder.removeAll { !selection.contains($0) }
        if selectionOrder.count != selection.count {
            let known = Set(selectionOrder)
            selectionOrder += selection.subtracting(known).sorted()
        }
    }
    @Published var drawTool = false
    @Published var gridSize: Int = Preferences.defaultGrid { didSet { Preferences.defaultGrid = gridSize } }
    @Published var snap = true
    @Published var show3D = false
    @Published var status: String = ""
    @Published var issues: [MapIssue] = []
    @Published var showTextures = true
    @Published private(set) var resources: ResourceManager = .empty

    let canvas = CanvasState()
    let paint = Paint3DState()
    @Published var showDoorSheet = false
    @Published var showFind = false
    /// Settings for Curve Lines, and whether to preview the curve on the map.
    @Published var curve = CurveSettings()
    @Published var curvePreview = false
    /// What the draw tool draws: lines point by point, or a shape dragged corner to corner.
    @Published var drawShape: DrawShape = .lines
    @Published var ellipseSides = 16
    @Published var gridCols = 4
    @Published var gridRows = 4
    /// Geometry picked up for placement (paste or prefab); follows the pointer until clicked down.
    @Published var placement: MapFragment?
    /// Where the 3D view opens, shown as a camera marker on the map. Leaving the 3D view writes
    /// the camera back here, so the marker shows where you were. nil = not placed yet.
    @Published var camera3D: CameraMark?
    /// Set by the open 3D view: reads where its camera is right now.
    var liveCamera3D: (() -> CameraMark?)?
    /// Set to ask the sidebar to switch to the prefab library.
    @Published var showPrefabs = false
    var doorStyle = DoorStyle()
    private(set) var version = 0
    var defaults = EditDefaults()
    /// Bumped to request the canvas to frame the whole map.
    @Published var frameRequest = 0
    @Published var focusRequest: Rect?
    /// Images waiting for the import sheet (from the menu or a drop on the 3D view).
    @Published var importRequest: ImportRequest?
    /// TEXTURE1/TEXTURE2/PNAMES changed by imports, so IWAD edits export them.
    private var importedLists = Set<String>()
    private var hasImports = false

    private var undoStack: [UndoEntry] = []
    private var redoStack: [UndoEntry] = []
    private var liveSnapshot: MapData?
    private var checkTask: Task<Void, Never>?

    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }
    var undoLabel: String? { undoStack.last?.label }
    var redoLabel: String? { redoStack.last?.label }

    var displayName: String { url?.lastPathComponent ?? "Untitled.wad" }

    // MARK: - Init

    init(url: URL) throws {
        let wad = try WadFile(contentsOf: url)
        self.wad = wad
        self.url = url
        self.map = MapData(name: "MAP01")
        reloadResources()
        maps = DoomMapCodec.maps(in: wad)
        if let first = maps.first(where: { $0.format == .doom }) {
            try openMap(first.name)
        } else {
            map = Self.starterMap(named: nextMapName())
            modifiedMaps.insert(map.name)
            isDirty = true
        }
        Preferences.noteRecent(url)
        scheduleCheck()
    }

    /// A new untitled PWAD with a starter room.
    init(newMapNamed name: String? = nil) {
        self.wad = WadFile(kind: .pwad)
        self.url = nil
        self.map = MapData(name: "MAP01")
        reloadResources()
        let n = name ?? nextMapName()
        map = Self.starterMap(named: n)
        modifiedMaps.insert(n)
        isDirty = true
        scheduleCheck()
    }

    static func starterMap(named name: String) -> MapData {
        var m = MapData(name: name)
        let d = EditDefaults()
        m.draw(path: [Vec2(-256, -256), Vec2(-256, 256), Vec2(256, 256), Vec2(256, -256)], closed: true, defaults: d)
        m.things.append(Thing(x: 0, y: -128, angle: 90, type: 1, flags: [.easy, .medium, .hard]))
        return m
    }

    // MARK: - Resources

    var iwadURL: URL? {
        if wad.kind == .iwad, let url { return url }
        return Preferences.iwadPath.map { URL(fileURLWithPath: $0) }
    }

    /// How the game names maps, read from the IWAD's own maps (so freedoom1.wad counts as
    /// Doom 1). Set by `reloadResources`.
    private(set) var gameNaming: MapNaming?
    /// A Doom 1-style game: maps are E1M1–E4M9 and Doom 2-only things don't exist.
    var isDoom1: Bool { gameNaming == .episodes }

    func reloadResources() {
        var stack: [WadFile] = []
        if wad.kind == .iwad {
            stack = [wad]
        } else {
            if let iw = iwadURL, let w = WadCache.load(iw) { stack.append(w) }
            stack.append(wad)
        }
        resources = ResourceManager(wads: stack)
        // The first WAD in the stack is the IWAD (or the document itself when it is one).
        let iwad = (wad.kind == .iwad || stack.count > 1) ? stack.first : nil
        gameNaming = iwad?.mapNaming ?? {
            let name = iwadURL?.lastPathComponent.lowercased() ?? ""
            return name.isEmpty ? nil : (name.hasPrefix("doom.wad") || name == "doom1.wad" || name.hasPrefix("freedoom1") ? .episodes : .maps)
        }()
        // Pick sensible defaults present in this resource set.
        if resources.hasTexture("STARTAN3") == false, let first = resources.textureNames.first(where: { !$0.hasPrefix("AA") }) {
            defaults.wall = first; defaults.upper = first; defaults.lower = first
        }
        if resources.hasFlat("FLOOR4_8") == false, let f = resources.flatNames.first { defaults.floor = f; defaults.ceiling = f }
        ImageCache.shared.reset()
        paint.wallBrush = defaults.wall
        paint.flatBrush = defaults.floor
    }

    func nextMapName() -> String {
        // During init `map` is an empty MAP01 placeholder; it isn't a real map, so don't count it.
        let placeholder = map.isEmpty && !modifiedMaps.contains(map.name)
        let existing = Set(maps.map(\.name) + (placeholder ? [] : [map.name]))
        return MapNaming.firstFree(game: gameNaming ?? .maps, used: existing) ?? (gameNaming ?? .maps).example
    }

    /// Names the game can play that no map in this WAD uses yet, in order.
    var freeMapNames: [String] {
        let used = Set(maps.map(\.name) + [map.name])
        return MapNaming.allowedNames(game: gameNaming).filter { !used.contains($0) }
    }

    // MARK: - Maps

    func openMap(_ name: String) throws {
        pendingDoorSwitch = nil
        if !map.isEmpty || modifiedMaps.contains(map.name) { stashCurrentMap() }
        camera3D = nil
        guard let entry = maps.first(where: { $0.name == name }) else { throw WadError.mapNotFound(name) }
        map = try DoomMapCodec.read(entry, from: wad)
        selection = []
        undoStack = []; redoStack = []
        drawTool = false
        frameRequest &+= 1
        scheduleCheck()
    }

    func switchToMap(_ name: String) {
        guard name != map.name else { return }
        do { try openMap(name) } catch { flash("Can't open \(name): \(error.localizedDescription)") }
    }

    /// Writes the current map back into the in-memory WAD (without touching disk).
    func stashCurrentMap() {
        guard modifiedMaps.contains(map.name) else { return }
        DoomMapCodec.store(map, in: &wad)
        maps = DoomMapCodec.maps(in: wad)
    }

    /// Renames a map (the open one or another in the WAD). Returns an error message, or nil
    /// when it worked. Undo history keeps working because its copies are renamed too.
    @discardableResult
    func renameMap(_ old: String, to raw: String) -> String? {
        let new = raw.trimmingCharacters(in: .whitespaces).uppercased()
        guard new != old else { return nil }
        guard MapNaming.isPlayable(new, game: gameNaming) else {
            return "\(new) isn't a map name the game can play. Use \(gameNaming?.range ?? "E1M1–E4M9 or MAP01–MAP32")."
        }
        guard !maps.contains(where: { $0.name == new }) && map.name != new else {
            return "There's already a map named \(new)."
        }
        DoomMapCodec.rename(mapNamed: old, to: new, in: &wad)
        func fix(_ e: inout UndoEntry) {
            if e.map.name == old { e.map.name = new }
            if var w = e.wad { DoomMapCodec.rename(mapNamed: old, to: new, in: &w); e.wad = w }
        }
        for i in undoStack.indices { fix(&undoStack[i]) }
        for i in redoStack.indices { fix(&redoStack[i]) }
        if map.name == old { map.name = new }
        // The renamed map is new to whatever gets written (an IWAD's maps export only when changed).
        modifiedMaps.remove(old)
        modifiedMaps.insert(new)
        maps = DoomMapCodec.maps(in: wad)
        isDirty = true
        scheduleCheck()
        flash("Renamed \(old) to \(new)")
        return nil
    }

    /// Asks for a new name for a map from the names the game can play that are still free.
    /// Returns true if the map was renamed.
    @discardableResult
    func promptRenameMap(_ old: String) -> Bool {
        let choices = freeMapNames
        let alert = NSAlert()
        alert.messageText = "Rename \(old)"
        guard !choices.isEmpty else {
            alert.informativeText = "Every map name this game plays (\(gameNaming?.range ?? "E1M1–E4M9, MAP01–MAP32")) is already used in this WAD."
            alert.runModal()
            return false
        }
        var info = gameNaming.map { "\(iwadURL?.lastPathComponent ?? "This game") is a \($0.gameName) game, so maps are named \($0.range)." }
            ?? "Doom 1 games play E1M1–E4M9; Doom 2 games play MAP01–MAP32."
        if !MapNaming.isPlayable(old, game: gameNaming) {
            info += " \(old) can't be reached in the game until it's renamed."
        }
        alert.informativeText = info
        let popup = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 160, height: 26), pullsDown: false)
        popup.addItems(withTitles: choices)
        popup.font = .monospacedSystemFont(ofSize: 13, weight: .medium)
        alert.accessoryView = popup
        alert.addButton(withTitle: "Rename")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn, let pick = popup.titleOfSelectedItem else { return false }
        return renameMap(old, to: pick) == nil
    }

    /// The first free name the game can play, for renaming a map it can't.
    var suggestedMapName: String? { freeMapNames.first }

    func addMap(named name: String) {
        stashCurrentMap()
        let m = Self.starterMap(named: name)
        DoomMapCodec.store(m, in: &wad)
        maps = DoomMapCodec.maps(in: wad)
        map = m
        modifiedMaps.insert(name)
        selection = []; undoStack = []; redoStack = []
        isDirty = true
        frameRequest &+= 1
        scheduleCheck()
    }

    // MARK: - Editing

    func edit(_ label: String, _ body: (inout MapData) -> Void) {
        let before = map
        var m = map
        body(&m)
        guard m != before else { return }
        undoStack.append(UndoEntry(label: label, map: before, mode: mode, selection: selection))
        if undoStack.count > 300 { undoStack.removeFirst() }
        redoStack.removeAll()
        map = m
        markModified()
        sanitizeSelection()
        status = label
    }

    func beginLive() { liveSnapshot = map }

    func updateLive(_ body: (inout MapData) -> Void) {
        guard let snap = liveSnapshot else { return }
        var m = snap
        body(&m)
        map = m
    }

    func commitLive(_ label: String, finalize: ((inout MapData) -> Void)? = nil) {
        guard let snap = liveSnapshot else { return }
        liveSnapshot = nil
        if let finalize { var m = map; finalize(&m); map = m }
        guard map != snap else { return }
        undoStack.append(UndoEntry(label: label, map: snap, mode: mode, selection: selection))
        redoStack.removeAll()
        markModified()
        sanitizeSelection()
        status = label
    }

    func cancelLive() {
        if let s = liveSnapshot { map = s }
        liveSnapshot = nil
    }

    var isLive: Bool { liveSnapshot != nil }

    func undo() {
        guard let e = undoStack.popLast() else { return }
        redoStack.append(UndoEntry(label: e.label, map: map, mode: mode, selection: selection, wad: e.wad == nil ? nil : wad))
        if let w = e.wad { wad = w; reloadResources() }
        map = e.map; mode = e.mode; selection = e.selection
        markModified(); sanitizeSelection()
        flash("Undo \(e.label)")
    }

    func redo() {
        guard let e = redoStack.popLast() else { return }
        undoStack.append(UndoEntry(label: e.label, map: map, mode: mode, selection: selection, wad: e.wad == nil ? nil : wad))
        if let w = e.wad { wad = w; reloadResources() }
        map = e.map; mode = e.mode; selection = e.selection
        markModified(); sanitizeSelection()
        flash("Redo \(e.label)")
    }

    private func markModified() {
        isDirty = true
        modifiedMaps.insert(map.name)
        scheduleCheck()
    }

    func flash(_ s: String) { status = s }

    // MARK: - Selection

    var selectionCount: Int { selection.count }

    func count(for mode: EditMode) -> Int {
        switch mode {
        case .vertices: map.vertices.count
        case .linedefs: map.linedefs.count
        case .sectors: map.sectors.count
        case .things: map.things.count
        }
    }

    func sanitizeSelection() {
        let n = count(for: mode)
        selection = selection.filter { $0 < n }
    }

    func setMode(_ newMode: EditMode) {
        guard newMode != mode else { return }
        var converted = Set<Int>()
        switch (mode, newMode) {
        case (.sectors, .linedefs):
            converted = Set(map.linedefs.indices.filter { l in
                map.frontSector(of: l).map(selection.contains) == true || map.backSector(of: l).map(selection.contains) == true })
        case (.sectors, .vertices):
            converted = map.vertices(ofSectors: selection)
        case (.linedefs, .vertices):
            converted = map.vertices(ofLinedefs: selection)
        case (.vertices, .linedefs):
            converted = Set(map.linedefs.indices.filter { selection.contains(map.linedefs[$0].v1) && selection.contains(map.linedefs[$0].v2) })
        case (.linedefs, .sectors):
            var touched = Set<Int>()
            for l in selection where l < map.linedefs.count {
                if let s = map.frontSector(of: l) { touched.insert(s) }
                if let s = map.backSector(of: l) { touched.insert(s) }
            }
            converted = touched.filter { s in map.linedefs(ofSector: s).allSatisfy(selection.contains) }
        default: break
        }
        mode = newMode
        selection = converted
        canvas.hover = nil
        drawTool = false
    }

    func selectAll() { selection = Set(0..<count(for: mode)) }
    func selectNone() { selection = [] }
    func invertSelection() { selection = Set(0..<count(for: mode)).subtracting(selection) }

    func select(issue: MapIssue) {
        var newMode: EditMode?
        var sel = Set<Int>()
        for t in issue.targets {
            switch t {
            case .vertex(let i): newMode = .vertices; sel.insert(i)
            case .linedef(let i): newMode = .linedefs; sel.insert(i)
            case .sector(let i): newMode = .sectors; sel.insert(i)
            case .thing(let i): newMode = .things; sel.insert(i)
            case .map: break
            }
        }
        if let newMode { mode = newMode; selection = sel; focusOnSelection() }
    }

    func selectionBounds() -> Rect? {
        var r = Rect.empty
        switch mode {
        case .vertices: for v in selection where v < map.vertices.count { r.include(map.vertices[v].point) }
        case .linedefs: for v in map.vertices(ofLinedefs: selection) { r.include(map.vertices[v].point) }
        case .sectors: for v in map.vertices(ofSectors: selection) { r.include(map.vertices[v].point) }
        case .things: for t in selection where t < map.things.count { r.include(map.things[t].point) }
        }
        return r.isEmpty ? nil : r
    }

    func focusOnSelection() {
        if let r = selectionBounds() { focusRequest = r }
    }

    // MARK: - Commands

    func deleteSelection() {
        guard !selection.isEmpty else { return }
        let sel = selection
        let n = sel.count
        switch mode {
        case .vertices: edit("Delete \(n) Vertices") { $0.delete(vertices: sel) }
        case .linedefs: edit("Delete \(n) Linedefs") { $0.delete(linedefs: sel) }
        case .sectors: edit("Delete \(n) Sectors") { $0.delete(sectors: sel) }
        case .things: edit("Delete \(n) Things") { $0.delete(things: sel) }
        }
        selection = []
    }

    func flipLinedefs() {
        guard mode == .linedefs, !selection.isEmpty else { return }
        let sel = selection
        edit("Flip Linedefs") { $0.flip(linedefs: sel) }
    }

    func splitSelectedLinedefs() {
        guard mode == .linedefs, !selection.isEmpty else { return }
        let sel = selection.sorted(by: >)
        edit("Split Linedefs") { m in
            for l in sel {
                let mid = (m.start(of: l) + m.end(of: l)) / 2
                m.splitLinedef(l, at: Vec2(mid.x.rounded(), mid.y.rounded()))
            }
        }
    }

    // MARK: - Curves

    /// Bends every selected linedef into an arc using `curve`, then selects the pieces.
    func curveSelectedLines() {
        guard mode == .linedefs, !selection.isEmpty else { flash("Select lines to curve"); return }
        let lines = selection.filter { $0 < map.linedefs.count }.sorted()
        let c = curve
        var pieces: [Int] = []
        edit("Curve Lines") { m in for l in lines { pieces += m.curve(linedef: l, degrees: c.signedDegrees, segments: c.segments) } }
        curvePreview = false
        selection = Set(pieces)
        flash("Curved \(lines.count) line\(lines.count == 1 ? "" : "s") · \(c.degrees)° in \(c.segments) pieces")
    }

    // MARK: - Sector tools

    /// Selected sectors in the order they were picked.
    var orderedSectorSelection: [Int] {
        mode == .sectors ? selectionOrder.filter { $0 < map.sectors.count } : []
    }

    /// Joins (or merges, removing the lines between) the selected sectors into the first one picked.
    func joinSelectedSectors(merge: Bool) {
        let order = orderedSectorSelection
        guard order.count >= 2, let first = order.first else {
            flash("Select two or more sectors to \(merge ? "merge" : "join")")
            return
        }
        var keeper: Int?
        let before = map.linedefs.count
        edit(merge ? "Merge Sectors" : "Join Sectors") { keeper = $0.joinSectors(order, merge: merge) }
        guard let keeper else { return }
        selection = [keeper]
        let removed = before - map.linedefs.count
        flash("\(merge ? "Merged" : "Joined") \(order.count) sectors using #\(first)'s settings"
              + (merge ? " · removed \(removed) line\(removed == 1 ? "" : "s") between them" : ""))
    }

    /// Spreads floor, ceiling or light evenly from the first selected sector to the last.
    func sectorGradient(_ p: SectorProperty) {
        let order = orderedSectorSelection
        guard order.count >= 3 else { flash("Select three or more sectors for a gradient"); return }
        edit("\(p.rawValue) Gradient") { $0.gradient(order, p) }
    }

    /// Steps floor, ceiling or light by a fixed amount per sector, in selection order.
    func sectorStep(_ p: SectorProperty, by step: Int) {
        let order = orderedSectorSelection
        guard order.count >= 2 else { flash("Select two or more sectors to step"); return }
        edit("\(p.rawValue) Steps") { $0.step(order, p, by: step) }
    }

    func insertThing(at p: Vec2, type: Int? = nil) {
        let t = type ?? lastThingType
        let pt = snapped(p)
        noteThingType(t)
        edit("Insert \(GameConfig.thing(t).name)") { $0.things.append(Thing(x: pt.x, y: pt.y, angle: 90, type: t)) }
        if mode != .things { mode = .things }
        selection = [map.things.count - 1]
    }

    /// The 3D camera marker, defaulting to player 1's start (or the middle of the map).
    var cameraMark: CameraMark {
        if let camera3D { return camera3D }
        if let p1 = map.things.first(where: { $0.type == 1 }) { return CameraMark(position: p1.point, yaw: Double(p1.angle)) }
        return CameraMark(position: map.isEmpty ? .init(0, 0) : map.bounds.center, yaw: 90)
    }

    /// Opens the 3D view at a point, keeping the camera's facing unless one is given.
    func open3D(at p: Vec2? = nil, yaw: Double? = nil) {
        var c = cameraMark
        if let p { c.position = p }
        if let yaw { c.yaw = yaw }
        camera3D = c
        placement = nil
        drawTool = false
        show3D = true
    }

    /// The type double-click inserts, and the one the thing palette highlights.
    @Published var lastThingType: Int = 3001
    /// Most recently used thing types, newest first.
    @Published private(set) var recentThingTypes: [Int] = []

    func noteThingType(_ t: Int) {
        lastThingType = t
        recentThingTypes.removeAll { $0 == t }
        recentThingTypes.insert(t, at: 0)
        if recentThingTypes.count > 8 { recentThingTypes.removeLast(recentThingTypes.count - 8) }
    }

    /// Picks a thing up so it follows the pointer until clicked down (⌥-click places several).
    func pickUpThing(_ t: Int) {
        noteThingType(t)
        show3D = false
        drawTool = false
        var f = MapFragment(name: GameConfig.thing(t).name)
        f.things = [Thing(x: 0, y: 0, angle: 90, type: t)]
        beginPlacement(f)
        flash("Click to place \(f.name) · ⌥-click to place several · R rotate · Esc cancel")
    }

    func duplicateSelection() {
        guard mode == .things, !selection.isEmpty else { return }
        let sel = selection.sorted()
        let offset = Double(gridSize)
        let start = map.things.count
        edit("Duplicate Things") { m in
            for i in sel { var t = m.things[i]; t.x += offset; t.y -= offset; m.things.append(t) }
        }
        selection = Set(start..<map.things.count)
    }

    func nudge(_ d: Vec2) {
        guard !selection.isEmpty else { return }
        let delta = d * Double(gridSize)
        let sel = selection
        let m = mode
        edit("Nudge") { map in
            switch m {
            case .things: map.move(things: sel, by: delta)
            case .vertices: map.move(vertices: sel, by: delta)
            case .linedefs: map.move(vertices: map.vertices(ofLinedefs: sel), by: delta)
            case .sectors: map.move(vertices: map.vertices(ofSectors: sel), by: delta)
            }
        }
    }

    func adjustSectorHeights(floor: Int, ceiling: Int) {
        guard mode == .sectors, !selection.isEmpty else { return }
        let sel = selection
        edit(floor != 0 ? "Floor \(floor > 0 ? "+" : "")\(floor)" : "Ceiling \(ceiling > 0 ? "+" : "")\(ceiling)") { m in
            for s in sel { m.sectors[s].floorHeight += floor; m.sectors[s].ceilingHeight += ceiling }
        }
    }

    func adjustLight(_ d: Int) {
        guard mode == .sectors, !selection.isEmpty else { return }
        let sel = selection
        edit("Light \(d > 0 ? "+" : "")\(d)") { m in
            for s in sel { m.sectors[s].light = max(0, min(255, m.sectors[s].light + d)) }
        }
    }

    func rotateThings(_ d: Int) {
        guard mode == .things, !selection.isEmpty else { return }
        let sel = selection
        edit("Rotate Things") { m in
            for t in sel { m.things[t].angle = ((m.things[t].angle + d) % 360 + 360) % 360 }
        }
    }

    func snapped(_ p: Vec2) -> Vec2 {
        guard snap else { return Vec2(p.x.rounded(), p.y.rounded()) }
        let g = Double(gridSize)
        return Vec2((p.x / g).rounded() * g, (p.y / g).rounded() * g)
    }

    func cycleGrid(_ dir: Int) {
        let sizes = [1, 2, 4, 8, 16, 32, 64, 128, 256, 512, 1024]
        let i = sizes.firstIndex(of: gridSize) ?? 5
        gridSize = sizes[max(0, min(sizes.count - 1, i + dir))]
        flash("Grid \(gridSize)")
    }

    // MARK: - Doors

    func textureWidth(_ name: String) -> Int? { resources.textureDefs[name.uppercased()]?.width }

    /// Door candidates in the current selection, used to enable UI.
    var canBuildDoor: Bool {
        switch mode {
        case .sectors: return !selection.isEmpty
        case .linedefs: return selection.contains { $0 < map.linedefs.count && map.linedefs[$0].back != nil }
        default: return false
        }
    }

    func requestDoor() {
        guard canBuildDoor else {
            flash(mode == .linedefs ? "Select a two-sided line across a doorway" : "Select a line (Insert Door) or a sector (Make Door)")
            return
        }
        showDoorSheet = true
    }

    /// A remote door waiting for its switch: the next line clicked on the map gets this special
    /// and tag. Esc skips it.
    @Published var pendingDoorSwitch: (tag: Int, special: Int, doors: Int)? = nil

    /// The lowest tag no line or sector uses.
    func nextFreeTag() -> Int {
        let used = Set(map.linedefs.map(\.tag) + map.sectors.map(\.tag))
        var t = 1
        while used.contains(t) { t += 1 }
        return t
    }

    /// Makes line `l` the switch for the remote door(s) just built.
    func linkDoorSwitch(_ l: Int) {
        guard let p = pendingDoorSwitch, l < map.linedefs.count else { return }
        pendingDoorSwitch = nil
        edit("Link Door Switch") { $0.makeDoorSwitch(l, special: p.special, tag: p.tag) }
        selection = [l]
        let def = GameConfig.lineSpecial(p.special)
        flash("Line \(l) opens tag \(p.tag): \(def.trigger) \(def.name)")
    }

    func cancelDoorSwitch() {
        guard let p = pendingDoorSwitch else { return }
        pendingDoorSwitch = nil
        flash("No switch yet: give a line special #\(p.special) and tag \(p.tag) to open \(p.doors == 1 ? "the door" : "the doors")")
    }

    func buildDoors(style requested: DoorStyle) {
        var style = requested
        if style.remote { style.tag = nextFreeTag() }
        doorStyle = style
        let widths: (String) -> Int? = { [resources] in resources.textureDefs[$0.uppercased()]?.width }
        var failures: [String] = []
        var made = 0
        if mode == .sectors {
            let sel = selection
            edit("Make Door") { m in
                for s in sel.sorted() {
                    do { try m.makeDoor(sector: s, style: style, textureWidth: widths); made += 1 }
                    catch { failures.append(error.localizedDescription) }
                }
            }
        } else if mode == .linedefs {
            // Remember lines by midpoint: indices shift as each door is carved.
            let mids = selection.filter { $0 < map.linedefs.count && map.linedefs[$0].back != nil }
                .map { (map.start(of: $0) + map.end(of: $0)) / 2 }
            let d = defaults
            var doors: [Vec2] = []
            edit(mids.count == 1 ? "Insert Door" : "Insert \(mids.count) Doors") { m in
                for mid in mids {
                    guard let l = m.nearestLinedef(to: mid, within: 1), m.linedefs[l].back != nil else { continue }
                    do { try m.insertDoor(at: l, style: style, defaults: d, textureWidth: widths); made += 1; doors.append(mid) }
                    catch { failures.append(error.localizedDescription) }
                }
            }
            if !doors.isEmpty {
                mode = .sectors
                selection = Set(doors.compactMap { map.sector(at: $0) })
            }
        }
        if style.remote && made > 0 {
            // Next: pick the switch. Lines mode, so the line under the pointer lights up.
            mode = .linedefs
            selection = []
            pendingDoorSwitch = (style.tag, style.switchSpecial, made)
            let what = made == 1 ? "Door built" : "\(made) doors built"
            flash("\(what) with tag \(style.tag) · Click the line that opens \(made == 1 ? "it" : "them") (a switch or walk-over line) · Esc to skip")
            return
        }
        if let f = failures.first { flash(made > 0 ? "\(made) door(s) built · \(failures.count) failed: \(f)" : f) }
        else { flash(made == 1 ? "Door built" : "\(made) doors built") }
    }

    // MARK: - Texture import

    /// Writes an imported graphic into the WAD and reloads resources so it shows at once.
    /// With `target`, also puts it on that surface. One undo step covers both.
    /// Returns an error message instead when it can't be imported.
    @discardableResult
    func importGraphic(_ g: PreparedImport, applyTo target: SurfaceRef? = nil) -> String? {
        let base: [WadFile] = wad.kind == .iwad ? [] : (iwadURL.flatMap { WadCache.load($0) }.map { [$0] } ?? [])
        if g.usage == .wall, wad.kind == .pwad, base.isEmpty, wad.lump(named: "TEXTURE1") == nil {
            return "Set an IWAD first: a PWAD's texture list replaces the IWAD's, so it has to start from a copy of it"
        }
        let beforeWad = wad, beforeMap = map
        switch g.usage {
        case .wall:
            importedLists.formUnion(wad.importWallTexture(name: g.name, patch: g.data, width: g.width, height: g.height, base: base))
        case .flat:
            wad.importFlat(name: g.name, data: g.data)
        case .sprite:
            wad.importSprite(name: g.name, patch: g.data)
        }
        hasImports = true
        if let target {
            var m = map
            m.setTexture(g.name, on: target)
            map = m
        }
        undoStack.append(UndoEntry(label: "Import \(g.name)", map: beforeMap, mode: mode, selection: selection, wad: beforeWad))
        if undoStack.count > 300 { undoStack.removeFirst() }
        redoStack.removeAll()
        reloadResources()
        if g.usage != .sprite { paint.remember(g.name, flat: g.usage == .flat) }
        if target != nil { markModified() } else { isDirty = true }
        flash(target == nil ? "Imported \(g.name) as a \(g.usage.title.lowercased())" : "Imported and applied \(g.name)")
        return nil
    }

    /// Asks for image files, then opens the import sheet.
    func openImportPanel(usage: ResourceImport.Usage? = nil) {
        guard let urls = ImageLoader.chooseImages() else { return }
        importRequest = ImportRequest(urls: urls, usage: usage)
    }

    // MARK: - Checks

    func scheduleCheck() {
        checkTask?.cancel()
        let m = map
        let res = resources
        checkTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 350_000_000)
            if Task.isCancelled { return }
            let checked = await Task.detached(priority: .utility) { MapChecker.check(m, resources: res) }.value
            if Task.isCancelled { return }
            let naming = MapChecker.namingIssue(mapName: m.name, game: self?.gameNaming)
            let result = (naming.map { [$0] } ?? []) + checked
            self?.issues = result
            // Visplane / drawseg / opening estimate: replays vanilla's renderer from sampled views.
            let limits = await Task.detached(priority: .utility) {
                MapChecker.renderLimitIssues(RenderLimits.estimate(m))
            }.value
            if Task.isCancelled || limits.isEmpty { return }
            self?.issues = (result + limits).sorted { $0.severity > $1.severity }
        }
    }

    // MARK: - Saving

    /// Builds nodes if needed and returns the WAD to write.
    /// `playerStart` moves player 1's start in the written copy only (for test runs).
    func preparedWad(playerStart: CameraMark? = nil) -> WadFile {
        var out = wad
        if map.compiled == nil {
            map.compiled = NodeBuilder.build(map)
        }
        var current = map
        if let s = playerStart { current.movePlayerStart(to: s.position, angle: s.yaw) }
        DoomMapCodec.store(current, in: &out)
        // Rebuild any other modified maps that were stashed without nodes.
        for entry in DoomMapCodec.maps(in: out) where modifiedMaps.contains(entry.name) && entry.name != map.name {
            if var m = try? DoomMapCodec.read(entry, from: out), m.compiled == nil {
                m.compiled = NodeBuilder.build(m)
                DoomMapCodec.store(m, in: &out)
            }
        }
        if out.kind == .iwad {
            // Never write an IWAD: export just the modified maps as a PWAD. A test run from the
            // camera also needs the current map, edited or not, to carry the moved start.
            var p = WadFile(kind: .pwad)
            for entry in DoomMapCodec.maps(in: out)
            where modifiedMaps.contains(entry.name) || (playerStart != nil && entry.name == map.name) {
                p.lumps.append(contentsOf: out.lumps[DoomMapCodec.lumpRange(of: entry, in: out)])
            }
            // Imported textures, flats and sprites travel with the exported maps.
            if hasImports { p.lumps.append(contentsOf: out.importedResourceLumps(lists: importedLists)) }
            return p
        }
        return out
    }

    /// If there are unsaved changes, asks whether to save them before the document goes away.
    /// Returns true when it is safe to close (saved, or the user chose Don't Save).
    func confirmClose(in window: NSWindow? = nil) -> Bool {
        guard isDirty else { return true }
        window?.makeKeyAndOrderFront(nil)
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Do you want to save the changes to \(displayName)?"
        let names = modifiedMaps.sorted()
        let mapsLine = names.isEmpty ? "" : (names.count == 1 ? "Unsaved map: " : "Unsaved maps: ") + names.joined(separator: ", ") + "\n\n"
        alert.informativeText = mapsLine + "Your changes will be lost if you don't save them."
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        let dontSave = alert.addButton(withTitle: "Don't Save")
        dontSave.keyEquivalent = "d"
        dontSave.keyEquivalentModifierMask = .command
        switch alert.runModal() {
        case .alertFirstButtonReturn: return save()
        case .alertThirdButtonReturn: return true
        default: return false
        }
    }

    @discardableResult
    func save() -> Bool {
        guard let url, wad.kind == .pwad else { return saveAs() }
        return write(to: url)
    }

    @discardableResult
    func saveAs() -> Bool {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.init(filenameExtension: "wad") ?? .data]
        panel.nameFieldStringValue = wad.kind == .iwad ? "\(map.name.lowercased()).wad" : displayName
        panel.title = "Save WAD"
        guard panel.runModal() == .OK, let dest = panel.url else { return false }
        return write(to: dest)
    }

    private func write(to dest: URL) -> Bool {
        let started = Date()
        let out = preparedWad()
        do {
            try out.write(to: dest)
            let wasIWAD = wad.kind == .iwad
            if !wasIWAD { wad = out } else { wad = out; reloadResources() }
            url = dest
            maps = DoomMapCodec.maps(in: wad)
            modifiedMaps.removeAll()
            isDirty = false
            Preferences.noteRecent(dest)
            flash(String(format: "Saved %@ · nodes built in %.2fs", dest.lastPathComponent, Date().timeIntervalSince(started)))
            return true
        } catch {
            NSAlert(error: error).runModal()
            return false
        }
    }

    // MARK: - Test play

    /// Arguments that start the port on `map`. ZDoom-family ports take any lump name with
    /// `+map`; others only understand `-warp` for MAPxx / ExMy names (nil when that's impossible).
    nonisolated static func isZDoomFamily(_ port: String) -> Bool {
        let exe = URL(fileURLWithPath: port).lastPathComponent.lowercased()
        return exe.contains("zdoom") || exe.contains("zandronum")
    }

    nonisolated static func warpArguments(map n: String, port: String) -> [String]? {
        if isZDoomFamily(port) { return ["+map", n] }
        if n.hasPrefix("MAP"), let num = Int(n.dropFirst(3)) { return ["-warp", "\(num)"] }
        let c = Array(n)
        if c.count == 4, c[0] == "E", c[2] == "M", let e = Int(String(c[1])), let m = Int(String(c[3])) {
            return ["-warp", "\(e)", "\(m)"]
        }
        return nil
    }

    /// Plays the map. With `fromCamera`, the player starts at the 3D camera marker instead of
    /// player 1's start; the map itself is left alone.
    /// Play can't start this map's name: explain, and offer to rename it to a free name the
    /// game can play, then play.
    private func offerRenameBeforePlay(iwad: URL, port: String, fromCamera: Bool) {
        let n = map.name
        let game = gameNaming
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "\(URL(fileURLWithPath: port).lastPathComponent) can't start \(n)"
        let rule = game.map { "\(iwad.lastPathComponent) is a \($0.gameName) game, which only plays maps named \($0.range)." }
            ?? "Games only play maps named E1M1–E4M9 (Doom 1) or MAP01–MAP32 (Doom 2)."
        var info = rule + " A map named \(n) would never be reached, here or when people play your WAD."
        if let style = MapNaming(mapName: n), let game, style != game {
            info += "\n\nTo keep \(n), choose a \(style.gameName) IWAD in the top bar instead"
                + (style == .maps ? " (for example freedoom2.wad or DOOM2.WAD)." : " (for example freedoom1.wad or DOOM.WAD).")
        }
        alert.informativeText = info
        if let suggestion = suggestedMapName {
            alert.addButton(withTitle: "Rename to \(suggestion) and Play")
            alert.addButton(withTitle: "Cancel")
            if alert.runModal() == .alertFirstButtonReturn, renameMap(n, to: suggestion) == nil {
                testPlay(fromCamera: fromCamera)
            }
        } else {
            alert.informativeText += "\n\nEvery map name this game plays is already used in this WAD."
            alert.addButton(withTitle: "OK")
            alert.runModal()
        }
    }

    func testPlay(fromCamera: Bool = false) {
        guard let port = Preferences.sourcePortPath else {
            flash("No source port found — set one in Settings")
            return
        }
        guard let iwad = iwadURL else { flash("No IWAD configured — set one in Settings"); return }
        let start: CameraMark? = fromCamera ? (liveCamera3D?() ?? cameraMark) : nil
        if let start, map.sector(at: start.position) == nil {
            flash("The 3D camera is outside the map — move it into a room first")
            return
        }
        // Vanilla-style ports only reach maps named the game's way; -warp would quietly start
        // the IWAD's own first map instead. GZDoom-family ports start any name with +map.
        let n = map.name
        if !Self.isZDoomFamily(port), !MapNaming.isPlayable(n, game: gameNaming) {
            offerRenameBeforePlay(iwad: iwad, port: port, fromCamera: fromCamera)
            return
        }
        var out = preparedWad(playerStart: start)
        if out.kind == .iwad { out.kind = .pwad }
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("bsp1-test-\(n).wad")
        do { try out.write(to: tmp) } catch { flash("Couldn't write test WAD"); return }
        var args = ["-iwad", iwad.path, "-file", tmp.path, "-skill", "4"]
        args += Preferences.sourcePortArgs.split(separator: " ").map(String.init).filter { !$0.isEmpty }
        args += Self.warpArguments(map: n, port: port) ?? []
        let p = Process()
        p.executableURL = URL(fileURLWithPath: port)
        p.arguments = args
        do {
            try p.run()
            let portName = URL(fileURLWithPath: port).lastPathComponent
            flash("Launched \(portName) → \(n)\(start == nil ? "" : " from the 3D camera")")
        } catch {
            flash("Failed to launch \(port)")
        }
    }
}

/// Caches big IWADs between documents.
enum WadCache {
    @MainActor static var store: [String: WadFile] = [:]
    @MainActor static func load(_ url: URL) -> WadFile? {
        if let w = store[url.path] { return w }
        guard let w = try? WadFile(contentsOf: url) else { return nil }
        store[url.path] = w
        return w
    }
}
