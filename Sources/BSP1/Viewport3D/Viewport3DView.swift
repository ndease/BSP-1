import SwiftUI
import AppKit
import MetalKit
import simd
import BSPCore

/// Real-time 3D preview of the current map.
///
/// Controls: WASD / arrows move · drag or two-finger scroll to look · Space/E up, C/Q down (fly)
/// G toggle walk/fly · N toggle collisions · L toggle fullbright · R return to start · Shift faster · ` / Esc exit.
struct Viewport3DView: NSViewRepresentable {
    var map: MapData
    var resources: ResourceManager
    var startPosition: Vec2      // world x,y
    var startAngle: Double       // degrees, Doom convention (0 = east, CCW)
    var onExit: () -> Void       // called when user presses ` or Esc
    var doc: EditorDocument?     // enables picking & texture painting

    func makeNSView(context: Context) -> Viewport3DContainer {
        let v = Viewport3DContainer(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        v.configure(map: map, resources: resources, start: startPosition, angle: startAngle)
        v.metalView.onExit = onExit
        v.metalView.doc = doc
        doc?.liveCamera3D = { [weak v] in v?.cameraMark }
        return v
    }

    func updateNSView(_ v: Viewport3DContainer, context: Context) {
        v.metalView.onExit = onExit
        v.metalView.doc = doc
        let geometryChanged = v.metalView.renderer.map { $0.map.linedefs.count != map.linedefs.count || $0.map.sectors.count != map.sectors.count } ?? false
        v.update(map: map, resources: resources)
        if geometryChanged { doc?.paint.selection = []; doc?.paint.hover = nil }
        v.refreshHighlights()
        if doc?.show3D != false, doc?.paint.pickerRequest == nil, v.window?.attachedSheet == nil,
           !(v.window?.firstResponder is NSTextView) {
            v.window?.makeFirstResponder(v.metalView)
        }
    }

    static func dismantleNSView(_ v: Viewport3DContainer, coordinator: ()) {
        v.metalView.isPaused = true
        // Leave the camera marker on the 2D map where the 3D camera ended up.
        if let doc = v.metalView.doc {
            MainActor.assumeIsolated {
                if let m = v.cameraMark { doc.camera3D = m }
                doc.liveCamera3D = nil
            }
        }
    }
}

// MARK: - Container (Metal view + HUD)

final class Viewport3DContainer: NSView {
    let metalView = Viewport3DMTKView(frame: .zero, device: MTLCreateSystemDefaultDevice())
    private let hudTopLeft = Viewport3DHUDLabel()
    private let hudBottomLeft = Viewport3DHUDLabel()
    private let hudBottomRight = Viewport3DHUDLabel()
    private let dot = NSView()
    private var hudTimer: Timer?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor(red: 14 / 255, green: 14 / 255, blue: 15 / 255, alpha: 1).cgColor

        metalView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(metalView)
        for l in [hudTopLeft, hudBottomLeft, hudBottomRight] {
            l.translatesAutoresizingMaskIntoConstraints = false
            addSubview(l)
        }
        dot.wantsLayer = true
        dot.layer?.backgroundColor = Viewport3DHUDLabel.accent.cgColor
        dot.layer?.cornerRadius = 3
        dot.translatesAutoresizingMaskIntoConstraints = false
        addSubview(dot)

        NSLayoutConstraint.activate([
            metalView.leadingAnchor.constraint(equalTo: leadingAnchor),
            metalView.trailingAnchor.constraint(equalTo: trailingAnchor),
            metalView.topAnchor.constraint(equalTo: topAnchor),
            metalView.bottomAnchor.constraint(equalTo: bottomAnchor),

            dot.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            dot.centerYAnchor.constraint(equalTo: hudTopLeft.centerYAnchor),
            dot.widthAnchor.constraint(equalToConstant: 6),
            dot.heightAnchor.constraint(equalToConstant: 6),
            hudTopLeft.leadingAnchor.constraint(equalTo: dot.trailingAnchor, constant: 6),
            hudTopLeft.topAnchor.constraint(equalTo: topAnchor, constant: 14),

            hudBottomLeft.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            hudBottomLeft.topAnchor.constraint(equalTo: topAnchor, constant: 14),
            hudBottomRight.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            hudBottomRight.topAnchor.constraint(equalTo: hudTopLeft.bottomAnchor, constant: 6),
        ])
        hudTopLeft.text = "3D VIEW"
        hudBottomRight.text = "WASD MOVE · DRAG LOOK · G WALK/FLY · N COLLISIONS · DROP IMAGE TO IMPORT · CLICK SELECT · ⌥CLICK SAMPLE · B PAINT · O OFFSET (⌘DRAG) · X ALIGN · T TEXTURE · ` OR ESC EXIT"
        hudBottomRight.dim = true

        metalView.onAfterStep = { [weak self] in self?.refreshHighlights() }
    }

    override func layout() {
        super.layout()
        // Keep HUD labels above the Metal layer.
        for v in [hudTopLeft, hudBottomLeft, hudBottomRight, dot] { v.layer?.zPosition = 10 }
    }

    private static func rgb(_ c: NSColor) -> SIMD3<Float> {
        let c = c.usingColorSpace(.sRGB) ?? .white
        return SIMD3(Float(c.redComponent), Float(c.greenComponent), Float(c.blueComponent))
    }
    private static let accentRGB = rgb(Viewport3DHUDLabel.accent)

    /// Passes the selection and hover to the renderer, which tints and outlines them in the
    /// scene itself (depth-correct: walls in front hide them). Runs every frame; cheap when
    /// nothing changed.
    func refreshHighlights() {
        guard let doc = metalView.doc, let r = metalView.renderer else { return }
        let sel = doc.paint.selection
        if r.selection != sel { r.selection = sel }
        let hv = doc.paint.hover.flatMap { sel.contains($0) ? nil : $0 }
        if r.hoverSurface != hv { r.hoverSurface = hv }
        r.hoverTint = metalView.isPaintTool ? Self.accentRGB : SIMD3(1, 1, 1)
        r.selectionTint = Self.accentRGB
        r.pixelScale = Float(window?.backingScaleFactor ?? 2)
    }

    required init?(coder: NSCoder) { fatalError() }

    /// Where the camera is now, as a mark on the 2D map.
    var cameraMark: CameraMark? {
        guard let r = metalView.renderer else { return nil }
        let p = r.camera.position
        let yaw = (r.camera.yaw.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360)
        return CameraMark(position: Vec2(p.x, p.y), yaw: yaw)
    }

    func configure(map: MapData, resources: ResourceManager, start: Vec2, angle: Double) {
        metalView.setup(map: map, resources: resources, start: start, angle: angle)
    }

    func update(map: MapData, resources: ResourceManager) {
        metalView.renderer?.update(map: map, resources: resources)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        hudTimer?.invalidate()
        guard window != nil else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.window?.makeFirstResponder(self.metalView)
        }
        hudTimer = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] _ in self?.refreshHUD() }
    }

    override func removeFromSuperview() {
        hudTimer?.invalidate()
        super.removeFromSuperview()
    }

    private func refreshHUD() {
        guard let r = metalView.renderer else { return }
        let p = r.camera.position
        let sector = r.map.sector(at: Vec2(p.x, p.y)).map(String.init) ?? "—"
        let mode = r.camera.walkMode ? (Preferences.collisions3D ? "WALK · CLIP" : "WALK · NOCLIP") : "FLY"
        let light = r.fullbright ? " · FULLBRIGHT" : ""
        hudBottomLeft.text = String(format: "X %5d  Y %5d  Z %4d  ∠ %3d°  ·  SEC %@  ·  %@%@  ·  %3.0f FPS",
                                    Int(p.x.rounded()), Int(p.y.rounded()), Int(p.z.rounded()),
                                    Int(((r.camera.yaw.truncatingRemainder(dividingBy: 360)) + 360).truncatingRemainder(dividingBy: 360)),
                                    sector, mode, light, r.fps)
        hudTopLeft.text = "3D VIEW  ·  \(r.map.name)"
    }
}

/// Small uppercase monospaced label on a translucent pill.
final class Viewport3DHUDLabel: NSView {
    static let accent = NSColor(red: 1, green: 90 / 255, blue: 31 / 255, alpha: 1)
    private let field = NSTextField(labelWithString: "")
    var text: String = "" { didSet { field.stringValue = text.uppercased() } }
    var dim = false { didSet { field.textColor = NSColor(white: 0.93, alpha: dim ? 0.45 : 0.92) } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor(red: 14 / 255, green: 14 / 255, blue: 15 / 255, alpha: 0.72).cgColor
        layer?.cornerRadius = 4
        field.font = .monospacedSystemFont(ofSize: 10, weight: .medium)
        field.textColor = NSColor(white: 0.93, alpha: 0.92)
        field.translatesAutoresizingMaskIntoConstraints = false
        addSubview(field)
        NSLayoutConstraint.activate([
            field.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 7),
            field.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -7),
            field.topAnchor.constraint(equalTo: topAnchor, constant: 4),
            field.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -4),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

// MARK: - Metal view with input

final class Viewport3DMTKView: MTKView {
    var renderer: Renderer3D?
    var onExit: (() -> Void)?
    var onAfterStep: (() -> Void)?
    weak var doc: EditorDocument?
    private var keys = Set<UInt16>()
    private var mouseLocation: NSPoint?
    private var downPoint: NSPoint?
    private var dragged = false
    private var stroke: Set<SurfaceRef>?
    /// Active texture-offset / height drag.
    private struct OffsetDrag {
        var grabbed: SurfaceRef
        var a: SIMD2<Double>, dir: SIMD2<Double>, normal: SIMD2<Double>
        var s0: Double, z0: Double
        var walls: [Int: (x: Int, y: Int)]          // sidedef → starting offsets
        var flats: [SurfaceRef: Int]                // floor/ceiling → starting height
        var startY: CGFloat
    }
    private var offsetDrag: OffsetDrag?
    private var collider: (gen: Int, c: WalkCollider)?

    private func walkCollider(_ r: Renderer3D) -> WalkCollider {
        if let c = collider, c.gen == r.mapGeneration { return c.c }
        let c = WalkCollider(map: r.map)
        collider = (r.mapGeneration, c)
        return c
    }
    private var lastHoverCamera = SIMD3<Double>(repeating: .nan)
    private var frameLink: CADisplayLink?

    /// Drives drawing from the screen's own refresh (ProMotion-aware, follows the window between
    /// displays). MTKView's built-in timer isn't vsync-aligned, so at 120 fps it kept blocking the
    /// main thread in nextDrawable, which delayed input and showed up as stutter.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        frameLink?.invalidate()
        frameLink = nil
        guard window != nil else { return }
        let link = displayLink(target: self, selector: #selector(displayTick(_:)))
        link.add(to: .main, forMode: .common)
        frameLink = link
    }

    @objc private func displayTick(_ link: CADisplayLink) {
        guard let renderer else { return }
        renderer.frameTimestamp = link.targetTimestamp
        draw()
    }
    private var lastHoverYawPitch = (Double.nan, Double.nan)

    var isPaintTool: Bool { MainActor.assumeIsolated { doc?.paint.tool == .paint } }
    private var start = Vec2(0, 0)
    private var startAngle = 90.0

    private enum Key {
        static let a: UInt16 = 0, s: UInt16 = 1, d: UInt16 = 2, w: UInt16 = 13
        static let q: UInt16 = 12, e: UInt16 = 14, c: UInt16 = 8, g: UInt16 = 5, r: UInt16 = 15, l: UInt16 = 37, n: UInt16 = 45
        static let space: UInt16 = 49, tab: UInt16 = 48, esc: UInt16 = 53
        static let b: UInt16 = 11, t: UInt16 = 17, x: UInt16 = 7, delete: UInt16 = 51, o: UInt16 = 31, zero: UInt16 = 29
        static let left: UInt16 = 123, right: UInt16 = 124, down: UInt16 = 125, up: UInt16 = 126
    }

    func setup(map: MapData, resources: ResourceManager, start: Vec2, angle: Double) {
        colorPixelFormat = Renderer3D.colorFormat
        depthStencilPixelFormat = Renderer3D.depthFormat
        clearColor = Renderer3D.clearColor
        // Frames come from a vsync display link (see viewDidMoveToWindow), not MTKView's own timer.
        isPaused = true
        enableSetNeedsDisplay = false
        guard let r = Renderer3D(device: device, map: map, resources: resources) else { return }
        renderer = r
        delegate = r
        self.start = start
        self.startAngle = angle
        resetCamera()
        r.onFrame = { [weak self] dt in self?.step(dt) }
        registerForDraggedTypes([.fileURL])
    }

    // MARK: Image drops

    private func droppedImages(_ info: NSDraggingInfo) -> [URL] {
        let urls = info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        return urls.filter(ImageLoader.isImage)
    }

    /// Highlights the surface under the pointer while image files are dragged over the view.
    private func dragUpdate(_ info: NSDraggingInfo) -> NSDragOperation {
        guard doc != nil, !droppedImages(info).isEmpty else { return [] }
        mouseLocation = convert(info.draggingLocation, from: nil)
        updateHover()
        return .copy
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { dragUpdate(sender) }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { dragUpdate(sender) }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        mouseLocation = nil
        if let doc { MainActor.assumeIsolated { doc.paint.hover = nil } }
    }

    /// Dropping images on a wall, floor or ceiling imports them and applies the first one there.
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let urls = droppedImages(sender)
        guard let doc, !urls.isEmpty else { return false }
        let target = pick(at: convert(sender.draggingLocation, from: nil))
        keys.removeAll()
        MainActor.assumeIsolated {
            doc.importRequest = ImportRequest(urls: urls, usage: target.map { $0.isFlat ? .flat : .wall }, target: target)
        }
        return true
    }

    private func resetCamera() {
        guard let r = renderer else { return }
        let floor = floorHeight(at: start)
        r.camera.position = SIMD3(start.x, start.y, floor + Camera3D.eyeHeight)
        r.camera.yaw = startAngle
        r.camera.pitch = 0
    }

    private func floorHeight(at p: Vec2) -> Double {
        guard let r = renderer, let s = r.map.sector(at: p), s < r.map.sectors.count else { return 0 }
        return Double(r.map.sectors[s].floorHeight)
    }

    // MARK: Movement

    private func step(_ dt: Double) {
        guard let r = renderer else { return }
        var cam = r.camera
        let shift = NSEvent.modifierFlags.contains(.shift)
        let speed = (shift ? 900.0 : 380.0) * dt
        let fwd = cam.walkMode ? cam.flatForward : cam.forward
        var move = SIMD3<Double>(0, 0, 0)
        if keys.contains(Key.w) || keys.contains(Key.up) { move += fwd }
        if keys.contains(Key.s) || keys.contains(Key.down) { move -= fwd }
        if keys.contains(Key.d) { move += cam.right }
        if keys.contains(Key.a) { move -= cam.right }
        if keys.contains(Key.left) { cam.yaw += 150 * dt }
        if keys.contains(Key.right) { cam.yaw -= 150 * dt }
        if !cam.walkMode {
            if keys.contains(Key.space) || keys.contains(Key.e) { move.z += 1 }
            if keys.contains(Key.c) || keys.contains(Key.q) { move.z -= 1 }
        }
        if simd_length(move) > 0 {
            let delta = simd_normalize(move) * speed
            if cam.walkMode && Preferences.collisions3D {
                // Collisions on: move like the player — slide along walls, climb ≤24, need 56 headroom.
                let c = walkCollider(r)
                let p = Vec2(cam.position.x, cam.position.y)
                let feet = c.floorHeight(at: p) ?? (cam.position.z - Camera3D.eyeHeight)
                let to = c.move(from: p, by: Vec2(delta.x, delta.y), feet: feet)
                cam.position.x = to.x; cam.position.y = to.y
            } else {
                cam.position += delta
            }
        }
        if cam.walkMode {
            let target = floorHeight(at: Vec2(cam.position.x, cam.position.y)) + Camera3D.eyeHeight
            let k = min(1, dt * 14)
            cam.position.z += (target - cam.position.z) * k
        }
        r.camera = cam
        // Re-pick when the camera moves under a still mouse.
        let moved = cam.position != lastHoverCamera || cam.yaw != lastHoverYawPitch.0 || cam.pitch != lastHoverYawPitch.1
        if moved, mouseLocation != nil {
            lastHoverCamera = cam.position
            lastHoverYawPitch = (cam.yaw, cam.pitch)
            updateHover()
        }
        onAfterStep?()
    }

    // MARK: Picking

    /// World-space ray through a point in this view.
    private func ray(through p: NSPoint) -> ((Double, Double, Double), (Double, Double, Double))? {
        guard let r = renderer, bounds.width > 1, bounds.height > 1 else { return nil }
        let cam = r.camera
        let aspect = Double(bounds.width / bounds.height)
        let nx = Double(p.x / bounds.width) * 2 - 1
        let ny = Double(p.y / bounds.height) * 2 - 1
        let tanY = tan(cam.verticalFOV * .pi / 360)
        let f = cam.forward, rt = cam.right, u = simd_cross(rt, f)
        let d = simd_normalize(f + rt * (nx * tanY * aspect) + u * (ny * tanY))
        return ((cam.position.x, cam.position.y, cam.position.z), (d.x, d.y, d.z))
    }

    private func pick(at p: NSPoint) -> SurfaceRef? {
        guard let r = renderer, let (o, d) = ray(through: p) else { return nil }
        return r.map.pickSurface(origin: o, direction: d)?.surface
    }

    private func updateHover() {
        guard let doc, let p = mouseLocation else { return }
        MainActor.assumeIsolated {
            let h = pick(at: p)
            if doc.paint.hover != h { doc.paint.hover = h }
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    override func mouseMoved(with event: NSEvent) {
        mouseLocation = convert(event.locationInWindow, from: nil)
        updateHover()
        if MainActor.assumeIsolated({ doc?.paint.tool == .offset }) { NSCursor.openHand.set() }
    }

    override func mouseExited(with event: NSEvent) {
        mouseLocation = nil
        MainActor.assumeIsolated { doc?.paint.hover = nil }
    }

    private func paintStroke(at p: NSPoint) {
        MainActor.assumeIsolated {
            guard let doc, var set = stroke, let s = pick(at: p), !set.contains(s) else { return }
            set.insert(s)
            stroke = set
            let wall = doc.paint.wallBrush, flat = doc.paint.flatBrush
            doc.updateLive { m in for t in set { m.setTexture(t.isFlat ? flat : wall, on: t) } }
        }
    }

    // MARK: Responder

    override var acceptsFirstResponder: Bool { true }
    override func becomeFirstResponder() -> Bool { true }
    override func resignFirstResponder() -> Bool { keys.removeAll(); return true }

    override func keyDown(with event: NSEvent) {
        let k = event.keyCode
        if k == Key.esc, let doc, MainActor.assumeIsolated({ !doc.paint.selection.isEmpty }) {
            MainActor.assumeIsolated { doc.paint.selection = [] }
            return
        }
        if k == Key.esc || event.charactersIgnoringModifiers == "`" { keys.removeAll(); onExit?(); return }
        if k == Key.tab { super.keyDown(with: event); return }   // leave Tab to keyboard focus navigation
        if event.modifierFlags.contains(.command) { super.keyDown(with: event); return }
        if let doc, handlePaintKey(event, doc: doc) { return }
        if !event.isARepeat {
            switch k {
            case Key.g:
                renderer?.camera.walkMode.toggle()
                if renderer?.camera.walkMode == true { renderer?.camera.pitch = max(-60, min(60, renderer?.camera.pitch ?? 0)) }
                return
            case Key.n:
                Preferences.collisions3D.toggle()
                MainActor.assumeIsolated { doc?.flash(Preferences.collisions3D ? "Collisions on" : "Collisions off") }
                return
            case Key.l: renderer?.fullbright.toggle(); return
            case Key.r: resetCamera(); return
            default: break
            }
        }
        keys.insert(k)
    }

    override func keyUp(with event: NSEvent) { keys.remove(event.keyCode) }

    /// Texture-mode keys. Returns true when the event was consumed.
    private func handlePaintKey(_ event: NSEvent, doc: EditorDocument) -> Bool {
        MainActor.assumeIsolated {
            let k = event.keyCode
            if event.modifierFlags.contains(.option) {
                let step = event.modifierFlags.contains(.shift) ? 8 : 1
                switch k {
                case Key.left: doc.nudgeSurfaces(dx: -step, dy: 0); return true
                case Key.right: doc.nudgeSurfaces(dx: step, dy: 0); return true
                case Key.up: doc.nudgeSurfaces(dx: 0, dy: doc.paintTargets.allSatisfy(\.isFlat) ? 1 : step); return true
                case Key.down: doc.nudgeSurfaces(dx: 0, dy: doc.paintTargets.allSatisfy(\.isFlat) ? -1 : -step); return true
                default: break
                }
            }
            guard !event.isARepeat else { return false }
            switch k {
            case Key.b:
                doc.paint.tool = doc.paint.tool == .paint ? .select : .paint
                doc.flash(doc.paint.tool == .paint ? "Paint tool — click surfaces to apply the brush" : "Select tool")
                return true
            case Key.t:
                let targets = doc.paintTargets
                doc.paint.pickerRequest = (!targets.isEmpty && targets.allSatisfy(\.isFlat)) ? .flat : .wall
                keys.removeAll()
                return true
            case Key.x: doc.alignSelectedWalls(); return true
            case Key.o:
                doc.paint.tool = doc.paint.tool == .offset ? .select : .offset
                doc.flash(doc.paint.tool == .offset ? "Offset tool — drag a wall to slide its texture, a floor or ceiling to move it" : "Select tool")
                return true
            case Key.zero: doc.resetOffsets(); return true
            case Key.delete: doc.clearSurfaceTextures(); return true
            default: return false
            }
        }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard window?.firstResponder === self, let doc, event.modifierFlags.contains(.command),
              let c = event.charactersIgnoringModifiers?.lowercased() else { return super.performKeyEquivalent(with: event) }
        return MainActor.assumeIsolated {
            switch c {
            case "c":
                if let h = doc.paint.hover ?? doc.paint.selection.first { doc.eyedrop(h); return true }
            case "v":
                let t = doc.paintTargets
                doc.applyTexture(doc.paint.wallBrush, flat: false, to: t)
                doc.applyTexture(doc.paint.flatBrush, flat: true, to: t)
                return true
            default: break
            }
            return super.performKeyEquivalent(with: event)
        }
    }

    override func flagsChanged(with event: NSEvent) {}

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let p = convert(event.locationInWindow, from: nil)
        downPoint = p
        dragged = false
        mouseLocation = p
        guard let doc else { return }
        MainActor.assumeIsolated {
            if event.modifierFlags.contains(.option) {
                if let s = pick(at: p) { doc.eyedrop(s) }
                downPoint = nil
                return
            }
            if doc.paint.tool == .offset || event.modifierFlags.contains(.command) {
                beginOffsetDrag(at: p, doc: doc)
                if offsetDrag != nil { return }
            }
            if doc.paint.tool == .paint {
                doc.beginLive()
                stroke = []
                paintStroke(at: p)
            }
        }
    }

    override func mouseDragged(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        mouseLocation = p
        if stroke != nil { paintStroke(at: p); return }
        if offsetDrag != nil { updateOffsetDrag(at: p, snap: event.modifierFlags.contains(.shift)); return }
        if let d = downPoint, hypot(p.x - d.x, p.y - d.y) > 3 { dragged = true }
        look(dx: event.deltaX, dy: event.deltaY, scale: 0.25)
    }

    override func mouseUp(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        defer { downPoint = nil; stroke = nil; offsetDrag = nil }
        guard let doc else { return }
        MainActor.assumeIsolated {
            if let od = offsetDrag {
                if doc.isLive { doc.commitLive(od.grabbed.isFlat ? "Drag Height" : "Drag Offsets") }
                if !od.grabbed.isFlat, !doc.paint.selection.contains(od.grabbed) { doc.paint.selection = [od.grabbed] }
                return
            }
            if let s = stroke {
                doc.commitLive(s.count == 1 ? "Paint" : "Paint \(s.count) Surfaces")
                for t in s { doc.paint.remember(doc.paint.brush(for: t), flat: t.isFlat) }
                return
            }
            guard downPoint != nil, !dragged else { return }
            let hit = pick(at: p)
            let additive = event.modifierFlags.contains(.shift) || event.modifierFlags.contains(.command)
            if let hit {
                if additive {
                    if doc.paint.selection.contains(hit) { doc.paint.selection.remove(hit) } else { doc.paint.selection.insert(hit) }
                } else {
                    doc.paint.selection = [hit]
                }
            } else if !additive {
                doc.paint.selection = []
            }
        }
    }
    // MARK: Offset drag

    private func beginOffsetDrag(at p: NSPoint, doc: EditorDocument) {
        guard let s = pick(at: p), let (o, d) = ray(through: p) else { return }
        let map = doc.map
        let group = doc.paint.selection.contains(s) ? doc.paint.selection.filter { $0.isFlat == s.isFlat } : [s]
        switch s {
        case let .wall(l, front, _):
            let a = map.start(of: l), b = map.end(of: l)
            var dir = SIMD2(b.x - a.x, b.y - a.y)
            let len = simd_length(dir)
            guard len > 0 else { return }
            dir /= len
            if !front { dir = -dir }                 // U runs v2→v1 on the back side
            let origin = front ? SIMD2(a.x, a.y) : SIMD2(b.x, b.y)
            let normal = SIMD2(dir.y, -dir.x)
            guard let hit = planeHit(o: o, d: d, a: origin, normal: normal) else { return }
            var walls: [Int: (x: Int, y: Int)] = [:]
            for w in group { if let sd = map.sidedefIndex(w) { walls[sd] = (map.sidedefs[sd].xOffset, map.sidedefs[sd].yOffset) } }
            offsetDrag = OffsetDrag(grabbed: s, a: origin, dir: dir, normal: normal,
                                    s0: simd_dot(SIMD2(hit.x, hit.y) - origin, dir), z0: hit.z,
                                    walls: walls, flats: [:], startY: p.y)
        case .floor(let sec), .ceiling(let sec):
            _ = sec
            var flats: [SurfaceRef: Int] = [:]
            for f in group {
                switch f {
                case .floor(let i): flats[f] = map.sectors[i].floorHeight
                case .ceiling(let i): flats[f] = map.sectors[i].ceilingHeight
                default: break
                }
            }
            offsetDrag = OffsetDrag(grabbed: s, a: .zero, dir: .zero, normal: .zero, s0: 0, z0: 0, walls: [:], flats: flats, startY: p.y)
        }
        doc.beginLive()
        NSCursor.closedHand.set()
    }

    private func planeHit(o: (Double, Double, Double), d: (Double, Double, Double), a: SIMD2<Double>, normal: SIMD2<Double>) -> SIMD3<Double>? {
        let denom = d.0 * normal.x + d.1 * normal.y
        guard abs(denom) > 1e-4 else { return nil }
        let t = ((a.x - o.0) * normal.x + (a.y - o.1) * normal.y) / denom
        guard t > 0 else { return nil }
        return SIMD3(o.0 + d.0 * t, o.1 + d.1 * t, o.2 + d.2 * t)
    }

    private func updateOffsetDrag(at p: NSPoint, snap: Bool) {
        guard let od = offsetDrag, let doc else { return }
        MainActor.assumeIsolated {
            if od.grabbed.isFlat {
                // 2 px per unit, in steps of 8 (⇧: steps of 1).
                let raw = Double(p.y - od.startY) / 2
                let dz = snap ? Int(raw.rounded()) : Int((raw / 8).rounded()) * 8
                doc.updateLive { m in
                    for (f, h) in od.flats {
                        switch f {
                        case .floor(let i): m.sectors[i].floorHeight = h + dz
                        case .ceiling(let i): m.sectors[i].ceilingHeight = h + dz
                        default: break
                        }
                    }
                }
                doc.flash("Height \(dz >= 0 ? "+" : "")\(dz)")
                return
            }
            guard let (o, d) = ray(through: p), let hit = planeHit(o: o, d: d, a: od.a, normal: od.normal) else { return }
            let s = simd_dot(SIMD2(hit.x, hit.y) - od.a, od.dir)
            var dx = Int((s - od.s0).rounded()), dy = Int((hit.z - od.z0).rounded())
            if snap { dx = Int((Double(dx) / 8).rounded()) * 8; dy = Int((Double(dy) / 8).rounded()) * 8 }
            // Grab-and-slide: the texel under the pointer follows it.
            doc.updateLive { m in
                for (sd, start) in od.walls {
                    m.sidedefs[sd].xOffset = start.x - dx
                    m.sidedefs[sd].yOffset = start.y + dy
                }
            }
            if let sd = doc.map.sidedefIndex(od.grabbed) {
                doc.flash("Offset X \(doc.map.sidedefs[sd].xOffset) · Y \(doc.map.sidedefs[sd].yOffset)")
            }
        }
    }

    override func rightMouseDragged(with event: NSEvent) { look(dx: event.deltaX, dy: event.deltaY, scale: 0.25) }

    override func scrollWheel(with event: NSEvent) {
        if event.hasPreciseScrollingDeltas {
            look(dx: -event.scrollingDeltaX, dy: -event.scrollingDeltaY, scale: 0.3)
        } else if let r = renderer {
            // Mouse wheel: dolly forward/back.
            r.camera.position += r.camera.forward * Double(event.scrollingDeltaY) * 16
        }
    }

    private func look(dx: CGFloat, dy: CGFloat, scale: Double) {
        guard let r = renderer else { return }
        r.camera.yaw -= Double(dx) * scale
        r.camera.pitch = max(-89, min(89, r.camera.pitch - Double(dy) * scale))
    }
}
