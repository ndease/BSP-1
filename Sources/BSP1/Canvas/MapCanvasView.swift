import AppKit
import SwiftUI
import BSPCore

struct MapCanvas: NSViewRepresentable {
    @ObservedObject var doc: EditorDocument

    func makeNSView(context: Context) -> MapCanvasView {
        let v = MapCanvasView()
        v.doc = doc
        v.lastFrameRequest = -1
        return v
    }

    func updateNSView(_ v: MapCanvasView, context: Context) {
        v.doc = doc
        if v.lastFrameRequest != doc.frameRequest {
            v.lastFrameRequest = doc.frameRequest
            DispatchQueue.main.async { v.frameMap() }
        }
        if let r = doc.focusRequest {
            DispatchQueue.main.async {
                v.frame(rect: r, maxScale: 2)
                doc.focusRequest = nil
            }
        }
        if !doc.drawTool && !v.drawPoints.isEmpty { v.drawPoints = [] }
        if doc.drawShape != .lines && !v.drawPoints.isEmpty { v.drawPoints = [] }
        if (!doc.drawTool || doc.drawShape == .lines) && v.shapeStart != nil { v.shapeStart = nil }
        // Leaving the 3D view removes its Metal view, which held keyboard focus. Take focus
        // back so keys like ` reach the canvas again.
        if v.wasShowing3D && !doc.show3D {
            DispatchQueue.main.async {
                guard let w = v.window, w.attachedSheet == nil, !(w.firstResponder is NSTextView) else { return }
                w.makeFirstResponder(v)
            }
        }
        v.wasShowing3D = doc.show3D
        v.updateCursor()
        v.needsDisplay = true
    }
}

final class MapCanvasView: NSView {
    weak var doc: EditorDocument?
    var lastFrameRequest = 0
    var wasShowing3D = false

    // View transform
    var center = Vec2(0, 0)
    var scale: Double = 0.5

    // Interaction
    enum DragState {
        case none
        case pending(start: NSPoint, hit: Int?, additive: Bool)
        case box(start: Vec2, current: Vec2, additive: Bool)
        case move(anchor: Vec2, grabWorld: Vec2)
        case pan(last: NSPoint)
        case camera(grab: Vec2)      // moving the 3D camera marker
        case cameraAim               // turning it
    }
    var drag: DragState = .none
    var drawPoints: [Vec2] = []
    /// First corner of a rectangle, ellipse or grid being drawn.
    var shapeStart: Vec2?
    private var shapeDragged = false
    var spaceDown = false
    /// Thing type being dragged in from the thing palette, drawn as a ghost under the pointer.
    var dropThingType: Int?

    // Caches
    private var sectorPathVersion = -1
    private var sectorPaths: [CGPath?] = []
    private var sectorBoxes: [Rect] = []

    override var acceptsFirstResponder: Bool { true }
    override var isOpaque: Bool { true }
    override var isFlipped: Bool { false }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.drawsAsynchronously = true
        registerForDraggedTypes([.string])
    }
    required init?(coder: NSCoder) { fatalError() }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseMoved, .activeInKeyWindow, .inVisibleRect, .mouseEnteredAndExited, .cursorUpdate], owner: self))
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        window?.makeFirstResponder(self)
        window?.acceptsMouseMovedEvents = true
    }

    // MARK: Transforms

    @inline(__always) func toView(_ p: Vec2) -> CGPoint {
        CGPoint(x: (p.x - center.x) * scale + bounds.midX, y: (p.y - center.y) * scale + bounds.midY)
    }

    @inline(__always) func toWorld(_ p: NSPoint) -> Vec2 {
        Vec2((p.x - bounds.midX) / scale + center.x, (p.y - bounds.midY) / scale + center.y)
    }

    var visibleWorld: Rect {
        Rect(toWorld(NSPoint(x: bounds.minX, y: bounds.minY)), toWorld(NSPoint(x: bounds.maxX, y: bounds.maxY)))
    }

    func frameMap() {
        guard let doc else { return }
        frame(rect: doc.map.bounds, maxScale: 1.5)
    }

    func frame(rect r: Rect, maxScale: Double) {
        guard bounds.width > 10, bounds.height > 10 else { return }
        let w = max(r.width, 64), h = max(r.height, 64)
        scale = min(maxScale, min(bounds.width / (w * 1.15), bounds.height / (h * 1.15)))
        center = r.center
        doc?.canvas.zoom = scale
        needsDisplay = true
    }

    func zoom(by f: Double, at p: NSPoint) {
        let before = toWorld(p)
        scale = max(0.01, min(64, scale * f))
        let after = toWorld(p)
        center = center + (before - after)
        doc?.canvas.zoom = scale
        needsDisplay = true
    }

    // MARK: - Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.setFillColor(CGTheme.canvas)
        ctx.fill(bounds)
        guard let doc else { return }
        let map = doc.map
        ctx.setShouldAntialias(true)
        drawGrid(ctx, doc: doc)
        rebuildSectorPathsIfNeeded(map)
        drawSectors(ctx, doc: doc)
        drawLinedefs(ctx, doc: doc)
        drawVertices(ctx, doc: doc)
        drawThings(ctx, doc: doc)
        drawOverlays(ctx, doc: doc)
        drawCameraMark(ctx, doc: doc)
        drawCurvePreview(ctx, doc: doc)
        drawPlacement(ctx, doc: doc)
        if let t = dropThingType { drawThingGhost(ctx, type: t, angle: 90, at: doc.snapped(doc.canvas.cursor), doc: doc) }
    }

    /// While the CURVE button is hovered: the arcs the selected lines would become.
    private func drawCurvePreview(_ ctx: CGContext, doc: EditorDocument) {
        guard doc.curvePreview, doc.mode == .linedefs else { return }
        let c = doc.curve
        ctx.setStrokeColor(CGTheme.draw)
        ctx.setLineWidth(2)
        ctx.setLineDash(phase: 0, lengths: [5, 3])
        for l in doc.selection where l < doc.map.linedefs.count {
            let a = doc.map.start(of: l), b = doc.map.end(of: l)
            let pts = [a] + MapData.arcPoints(from: a, to: b, degrees: c.signedDegrees, segments: c.segments) + [b]
            ctx.move(to: toView(pts[0]))
            for p in pts.dropFirst() { ctx.addLine(to: toView(p)) }
        }
        ctx.strokePath()
        ctx.setLineDash(phase: 0, lengths: [])
    }

    // MARK: 3D camera marker

    private static let cameraBodyRadius: CGFloat = 8
    private static let cameraAimLength: CGFloat = 34

    private func cameraAimPoint(_ c: CGPoint, yaw: Double) -> CGPoint {
        let a = yaw * .pi / 180
        return CGPoint(x: c.x + cos(a) * Self.cameraAimLength, y: c.y + sin(a) * Self.cameraAimLength)
    }

    /// What part of the camera marker, if any, is under a view point.
    private enum CameraHit { case body, aim }
    private func cameraHit(at p: NSPoint, doc: EditorDocument) -> CameraHit? {
        let m = doc.cameraMark
        let c = toView(m.position)
        let tip = cameraAimPoint(c, yaw: m.yaw)
        if hypot(p.x - tip.x, p.y - tip.y) <= 7 { return .aim }
        guard hypot(p.x - c.x, p.y - c.y) <= Self.cameraBodyRadius + 3 else { return nil }
        // The marker starts on player 1's start: in Things mode a thing underneath wins, and
        // the camera can still be turned by its knob or moved from the right-click menu.
        if doc.mode == .things, hit(at: toWorld(p)) != nil { return nil }
        return .body
    }

    /// Where the 3D view opens (and where it was left): a camera with its field of view.
    private func drawCameraMark(_ ctx: CGContext, doc: EditorDocument) {
        let m = doc.cameraMark
        let c = toView(m.position)
        guard bounds.insetBy(dx: -200, dy: -200).contains(c) else { return }
        let a = m.yaw * .pi / 180
        let accent = NSColor(hex: 0xFF5A1F)
        let active: Bool = { if case .camera = drag { return true }; if case .cameraAim = drag { return true }; return false }()

        // Field of view (90°), fading out.
        let reach = max(70, min(220, 256 * scale))
        let cone = CGMutablePath()
        cone.move(to: c)
        cone.addArc(center: c, radius: reach, startAngle: a - .pi / 4, endAngle: a + .pi / 4, clockwise: false)
        cone.closeSubpath()
        ctx.saveGState()
        ctx.addPath(cone); ctx.clip()
        let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                              colors: [accent.withAlphaComponent(active ? 0.32 : 0.22).cgColor, accent.withAlphaComponent(0).cgColor] as CFArray,
                              locations: [0, 1])!
        ctx.drawRadialGradient(grad, startCenter: c, startRadius: 0, endCenter: c, endRadius: reach, options: [])
        ctx.restoreGState()
        ctx.setStrokeColor(accent.withAlphaComponent(0.45).cgColor)
        ctx.setLineWidth(1)
        for e in [a - .pi / 4, a + .pi / 4] {
            ctx.move(to: c); ctx.addLine(to: CGPoint(x: c.x + cos(e) * reach * 0.6, y: c.y + sin(e) * reach * 0.6))
        }
        ctx.strokePath()

        // Aim handle: a line to a small knob you can drag to turn the camera.
        let tip = cameraAimPoint(c, yaw: m.yaw)
        ctx.setStrokeColor(accent.cgColor)
        ctx.setLineWidth(2)
        ctx.move(to: c); ctx.addLine(to: tip); ctx.strokePath()
        ctx.setFillColor(CGTheme.canvas)
        ctx.fillEllipse(in: CGRect(x: tip.x - 4, y: tip.y - 4, width: 8, height: 8))
        ctx.setLineWidth(1.5)
        ctx.strokeEllipse(in: CGRect(x: tip.x - 4, y: tip.y - 4, width: 8, height: 8))

        // Body.
        let r = Self.cameraBodyRadius
        ctx.setFillColor(accent.cgColor)
        ctx.fillEllipse(in: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2))
        ctx.setStrokeColor(CGTheme.canvas)
        ctx.setLineWidth(2)
        ctx.strokeEllipse(in: CGRect(x: c.x - r + 3, y: c.y - r + 3, width: r * 2 - 6, height: r * 2 - 6))
        drawLabel(ctx, doc.camera3D == nil ? "3D START" : "3D CAMERA", at: CGPoint(x: c.x, y: c.y - r - 12))
    }

    /// A translucent thing (sprite, footprint and facing) showing where it will land.
    private func drawThingGhost(_ ctx: CGContext, type: Int, angle: Int, at w: Vec2, doc: EditorDocument) {
        let def = GameConfig.thing(type)
        let c = toView(w)
        let r = max(6, CGFloat(Double(def.radius) * scale))
        let rect = CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2)
        ctx.setFillColor(def.category.color.withAlphaComponent(0.18).cgColor)
        ctx.fill(rect)
        if r > 8, let sprite = def.sprite, let img = ImageCache.shared.sprite(sprite, doc.resources) {
            let iw = CGFloat(img.width), ih = CGFloat(img.height)
            let s = min(rect.width * 0.95 / iw, rect.height * 0.95 / ih)
            ctx.saveGState()
            ctx.setAlpha(0.75)
            ctx.interpolationQuality = .none
            ctx.draw(img, in: CGRect(x: c.x - iw * s / 2, y: c.y - ih * s / 2, width: iw * s, height: ih * s))
            ctx.restoreGState()
        }
        ctx.setStrokeColor(CGTheme.draw)
        ctx.setLineWidth(1.5)
        ctx.setLineDash(phase: 0, lengths: [4, 3])
        ctx.stroke(rect)
        ctx.setLineDash(phase: 0, lengths: [])
        let ang = Double(angle) * .pi / 180
        ctx.move(to: c); ctx.addLine(to: CGPoint(x: c.x + cos(ang) * r, y: c.y + sin(ang) * r))
        ctx.strokePath()
    }

    /// Ghost of geometry being placed (paste / prefab), centred on the snapped pointer.
    private func drawPlacement(_ ctx: CGContext, doc: EditorDocument) {
        guard let f = doc.placement else { return }
        let off = doc.placementOffset(for: f, at: doc.canvas.cursor)
        func p(_ v: Vertex) -> CGPoint { toView(Vec2(v.x + off.x, v.y + off.y)) }
        ctx.setStrokeColor(NSColor(hex: 0xFF5A1F, alpha: 0.9).cgColor)
        for l in f.linedefs {
            let open = [l.front, l.back].compactMap { $0 }.contains { f.sidedefs[$0].sector == MapFragment.openSector }
            let solid = l.front == nil || l.back == nil
            ctx.setLineWidth(solid ? 2 : 1.2)
            ctx.setLineDash(phase: 0, lengths: open && !solid ? [5, 4] : [])
            ctx.move(to: p(f.vertices[l.v1])); ctx.addLine(to: p(f.vertices[l.v2]))
            ctx.strokePath()
        }
        ctx.setLineDash(phase: 0, lengths: [])
        // Light tint over the footprint so it reads as "held".
        let b = f.bounds
        if !b.isEmpty && !f.linedefs.isEmpty {   // things alone are drawn as ghosts below
            let a = toView(Vec2(b.minX + off.x, b.minY + off.y)), c = toView(Vec2(b.maxX + off.x, b.maxY + off.y))
            let r = CGRect(x: min(a.x, c.x), y: min(a.y, c.y), width: abs(c.x - a.x), height: abs(c.y - a.y))
            ctx.setFillColor(NSColor(hex: 0xFF5A1F, alpha: 0.05).cgColor); ctx.fill(r.insetBy(dx: -6, dy: -6))
            ctx.setStrokeColor(NSColor(hex: 0xFF5A1F, alpha: 0.35).cgColor); ctx.setLineWidth(1)
            for (x, y) in [(r.minX - 6, r.minY - 6), (r.maxX + 6, r.minY - 6), (r.minX - 6, r.maxY + 6), (r.maxX + 6, r.maxY + 6)] {
                let dx: CGFloat = x < r.midX ? 8 : -8, dy: CGFloat = y < r.midY ? 8 : -8
                ctx.move(to: CGPoint(x: x + dx, y: y)); ctx.addLine(to: CGPoint(x: x, y: y)); ctx.addLine(to: CGPoint(x: x, y: y + dy))
            }
            ctx.strokePath()
            drawLabel(ctx, f.name == "Selection" ? "PASTE" : f.name.uppercased(), at: CGPoint(x: r.midX, y: r.maxY + 12))
        }
        for t in f.things {
            drawThingGhost(ctx, type: t.type, angle: t.angle, at: Vec2(t.x + off.x, t.y + off.y), doc: doc)
        }
    }

    private func drawGrid(_ ctx: CGContext, doc: EditorDocument) {
        let vis = visibleWorld
        let g = Double(doc.gridSize)
        let gpx = g * scale
        // Major lines every 8 grid cells (or 1024 units when the grid is too dense).
        var major = g * 8
        while major * scale < 48 { major *= 2 }
        ctx.setLineWidth(1)
        ctx.setStrokeColor(CGTheme.gridMajor)
        let mp = CGMutablePath()
        var x = (vis.minX / major).rounded(.down) * major
        while x <= vis.maxX {
            let px = toView(Vec2(x, 0)).x.rounded() + 0.5
            mp.move(to: CGPoint(x: px, y: bounds.minY)); mp.addLine(to: CGPoint(x: px, y: bounds.maxY))
            x += major
        }
        var y = (vis.minY / major).rounded(.down) * major
        while y <= vis.maxY {
            let py = toView(Vec2(0, y)).y.rounded() + 0.5
            mp.move(to: CGPoint(x: bounds.minX, y: py)); mp.addLine(to: CGPoint(x: bounds.maxX, y: py))
            y += major
        }
        ctx.addPath(mp); ctx.strokePath()

        if gpx >= 14 {
            // Dot grid — the signature look.
            ctx.setFillColor(CGTheme.gridDot)
            let dots = CGMutablePath()
            let d: CGFloat = gpx > 40 ? 2 : 1.5
            var gx = (vis.minX / g).rounded(.down) * g
            while gx <= vis.maxX {
                let px = toView(Vec2(gx, 0)).x
                var gy = (vis.minY / g).rounded(.down) * g
                while gy <= vis.maxY {
                    let py = toView(Vec2(0, gy)).y
                    dots.addRect(CGRect(x: px - d / 2, y: py - d / 2, width: d, height: d))
                    gy += g
                }
                gx += g
            }
            ctx.addPath(dots); ctx.fillPath()
        } else if gpx >= 6 {
            ctx.setStrokeColor(CGTheme.gridMinor)
            let mp2 = CGMutablePath()
            var gx = (vis.minX / g).rounded(.down) * g
            while gx <= vis.maxX {
                let px = toView(Vec2(gx, 0)).x.rounded() + 0.5
                mp2.move(to: CGPoint(x: px, y: bounds.minY)); mp2.addLine(to: CGPoint(x: px, y: bounds.maxY))
                gx += g
            }
            var gy = (vis.minY / g).rounded(.down) * g
            while gy <= vis.maxY {
                let py = toView(Vec2(0, gy)).y.rounded() + 0.5
                mp2.move(to: CGPoint(x: bounds.minX, y: py)); mp2.addLine(to: CGPoint(x: bounds.maxX, y: py))
                gy += g
            }
            ctx.addPath(mp2); ctx.strokePath()
        }
        // Origin axes
        ctx.setStrokeColor(CGTheme.axis)
        let o = toView(.zero)
        ctx.move(to: CGPoint(x: o.x.rounded() + 0.5, y: bounds.minY)); ctx.addLine(to: CGPoint(x: o.x.rounded() + 0.5, y: bounds.maxY))
        ctx.move(to: CGPoint(x: bounds.minX, y: o.y.rounded() + 0.5)); ctx.addLine(to: CGPoint(x: bounds.maxX, y: o.y.rounded() + 0.5))
        ctx.strokePath()
    }

    private func rebuildSectorPathsIfNeeded(_ map: MapData) {
        guard let doc, sectorPathVersion != doc.version else { return }
        sectorPathVersion = doc.version
        // World-space paths; transformed at draw time.
        var paths = [CGMutablePath?](repeating: nil, count: map.sectors.count)
        var boxes = [Rect](repeating: .empty, count: map.sectors.count)
        for i in map.linedefs.indices {
            let a = map.start(of: i), b = map.end(of: i)
            for s in [map.frontSector(of: i), map.backSector(of: i)] {
                guard let s, s < paths.count else { continue }
                if paths[s] == nil { paths[s] = CGMutablePath() }
                paths[s]!.move(to: CGPoint(x: a.x, y: a.y))
                paths[s]!.addLine(to: CGPoint(x: b.x, y: b.y))
                boxes[s].include(a); boxes[s].include(b)
            }
        }
        // Proper fill paths from loops.
        sectorPaths = map.sectors.indices.map { s in
            guard paths[s] != nil else { return nil }
            let p = CGMutablePath()
            for loop in map.sectorLoops(s) {
                p.addLines(between: loop.map { CGPoint(x: $0.x, y: $0.y) })
                p.closeSubpath()
            }
            return p
        }
        sectorBoxes = boxes
    }

    private var worldToView: CGAffineTransform {
        CGAffineTransform(translationX: bounds.midX, y: bounds.midY)
            .scaledBy(x: scale, y: scale)
            .translatedBy(x: -center.x, y: -center.y)
    }

    private func drawSectors(_ ctx: CGContext, doc: EditorDocument) {
        let map = doc.map
        let vis = visibleWorld
        let inSectors = doc.mode == .sectors
        var t = worldToView
        let hover = inSectors ? doc.canvas.hover : nil
        let taggedSectors = tagHighlightSectors(doc)

        if inSectors && doc.showTextures && scale > 0.18 {
            for (i, p) in sectorPaths.enumerated() {
                guard let p, i < sectorBoxes.count, sectorBoxes[i].intersects(vis) else { continue }
                guard let img = ImageCache.shared.flat(map.sectors[i].floorTexture, doc.resources) else { continue }
                ctx.saveGState()
                guard let tp = p.copy(using: &t) else { ctx.restoreGState(); continue }
                ctx.addPath(tp)
                ctx.clip(using: .evenOdd)
                ctx.interpolationQuality = .none
                let origin = toView(Vec2(0, 0))
                let size = 64 * scale
                ctx.setAlpha(0.42 * Double(max(64, map.sectors[i].light)) / 255)
                ctx.draw(img, in: CGRect(x: origin.x, y: origin.y, width: size, height: size), byTiling: true)
                ctx.restoreGState()
            }
        }

        for (i, p) in sectorPaths.enumerated() {
            guard let p, i < sectorBoxes.count, sectorBoxes[i].intersects(vis) else { continue }
            let selected = inSectors && doc.selection.contains(i)
            let tagged = taggedSectors.contains(i)
            var fill: CGColor?
            if selected { fill = CGTheme.selectionFill }
            else if hover == i { fill = CGTheme.hoverFill }
            else if tagged { fill = NSColor(hex: 0x34C77B, alpha: 0.26).cgColor }
            else if inSectors && !doc.showTextures {
                let l = Double(map.sectors[i].light) / 255
                fill = NSColor(white: 1, alpha: 0.015 + 0.05 * l).cgColor
            }
            guard let fill, let tp = p.copy(using: &t) else { continue }
            ctx.addPath(tp)
            ctx.setFillColor(fill)
            ctx.fillPath(using: .evenOdd)
        }
    }

    /// Makes tag links easy to see, even for a thin door: outlines the selected line's tagged
    /// sectors in green (Lines mode), and draws a dashed lead from the selection to each partner
    /// with its tag (both modes).
    private func drawTagLinks(_ ctx: CGContext, doc: EditorDocument) {
        let map = doc.map
        func centre(ofSector s: Int) -> Vec2? {
            guard s < sectorBoxes.count else { return nil }
            let b = sectorBoxes[s]
            return Vec2((b.minX + b.maxX) / 2, (b.minY + b.maxY) / 2)
        }
        func mid(ofLine l: Int) -> Vec2 { (map.start(of: l) + map.end(of: l)) / 2 }
        var leads: [(from: Vec2, to: Vec2, tag: Int)] = []
        ctx.saveGState()
        switch doc.mode {
        case .linedefs:
            let sectors = tagHighlightSectors(doc)
            guard !sectors.isEmpty else { ctx.restoreGState(); return }
            // Outline every tagged sector.
            ctx.setStrokeColor(CGTheme.tagged); ctx.setLineWidth(2.5)
            for l in map.linedefs.indices {
                let touches = [map.frontSector(of: l), map.backSector(of: l)].contains { $0.map(sectors.contains) ?? false }
                guard touches else { continue }
                ctx.move(to: toView(map.start(of: l))); ctx.addLine(to: toView(map.end(of: l)))
            }
            ctx.strokePath()
            for l in doc.selection where l < map.linedefs.count && map.linedefs[l].tag != 0 {
                let tag = map.linedefs[l].tag
                for s in sectors where map.sectors[s].tag == tag {
                    if let c = centre(ofSector: s) { leads.append((mid(ofLine: l), c, tag)) }
                }
            }
        case .sectors:
            let lines = tagHighlightLines(doc)
            guard !lines.isEmpty else { ctx.restoreGState(); return }
            for s in doc.selection where s < map.sectors.count && map.sectors[s].tag != 0 {
                let tag = map.sectors[s].tag
                guard let c = centre(ofSector: s) else { continue }
                for l in lines where map.linedefs[l].tag == tag { leads.append((c, mid(ofLine: l), tag)) }
            }
        default: break
        }
        // Too many leads would just be noise.
        if leads.count <= 24 {
            ctx.setStrokeColor(CGTheme.tagged); ctx.setLineWidth(1.5)
            ctx.setLineDash(phase: 0, lengths: [6, 4])
            for lead in leads { ctx.move(to: toView(lead.from)); ctx.addLine(to: toView(lead.to)) }
            ctx.strokePath()
            ctx.setLineDash(phase: 0, lengths: [])
            ctx.setFillColor(CGTheme.tagged)
            for lead in leads {
                let e = toView(lead.to)
                ctx.fillEllipse(in: CGRect(x: e.x - 3.5, y: e.y - 3.5, width: 7, height: 7))
            }
            var labelled = Set<Int>()
            for lead in leads where labelled.insert(lead.tag).inserted {
                let a = toView(lead.from), b = toView(lead.to)
                drawTagLabel(ctx, "TAG \(lead.tag)", at: CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2 + 6))
            }
        }
        ctx.restoreGState()
    }

    private func drawTagLabel(_ ctx: CGContext, _ s: String, at p: CGPoint) {
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedSystemFont(ofSize: 10, weight: .semibold),
            .foregroundColor: NSColor(hex: 0x0C0C0D),
        ]
        let str = NSAttributedString(string: s, attributes: attrs)
        let size = str.size()
        let r = CGRect(x: p.x - size.width / 2 - 5, y: p.y - 2, width: size.width + 10, height: size.height + 4)
        ctx.setFillColor(CGTheme.tagged)
        ctx.fill(r)
        NSGraphicsContext.saveGraphicsState()
        str.draw(at: CGPoint(x: r.minX + 5, y: r.minY + 2))
        NSGraphicsContext.restoreGraphicsState()
    }

    /// Sectors whose tag matches the selected linedef(s), and vice versa.
    private func tagHighlightSectors(_ doc: EditorDocument) -> Set<Int> {
        guard doc.mode == .linedefs else { return [] }
        let tags = Set(doc.selection.compactMap { $0 < doc.map.linedefs.count ? doc.map.linedefs[$0].tag : nil }.filter { $0 != 0 })
        guard !tags.isEmpty else { return [] }
        return Set(doc.map.sectors.indices.filter { tags.contains(doc.map.sectors[$0].tag) })
    }

    private func tagHighlightLines(_ doc: EditorDocument) -> Set<Int> {
        guard doc.mode == .sectors else { return [] }
        let tags = Set(doc.selection.compactMap { $0 < doc.map.sectors.count ? doc.map.sectors[$0].tag : nil }.filter { $0 != 0 })
        guard !tags.isEmpty else { return [] }
        return Set(doc.map.linedefs.indices.filter { tags.contains(doc.map.linedefs[$0].tag) })
    }

    private func drawLinedefs(_ ctx: CGContext, doc: EditorDocument) {
        let map = doc.map
        let vis = visibleWorld
        let oneSided = CGMutablePath(), twoSided = CGMutablePath(), special = CGMutablePath()
        let selected = CGMutablePath(), ticks = CGMutablePath(), tagged = CGMutablePath()
        let isLines = doc.mode == .linedefs
        let selSectors = doc.mode == .sectors ? doc.selection : []
        let tagLines = tagHighlightLines(doc)
        let showTicks = isLines && scale > 0.25

        for i in map.linedefs.indices {
            let a = map.start(of: i), b = map.end(of: i)
            if max(a.x, b.x) < vis.minX || min(a.x, b.x) > vis.maxX || max(a.y, b.y) < vis.minY || min(a.y, b.y) > vis.maxY { continue }
            let pa = toView(a), pb = toView(b)
            let l = map.linedefs[i]
            let path: CGMutablePath
            if isLines && doc.selection.contains(i) { path = selected }
            else if !selSectors.isEmpty && ((map.frontSector(of: i).map(selSectors.contains) ?? false) || (map.backSector(of: i).map(selSectors.contains) ?? false)) { path = selected }
            else if tagLines.contains(i) { path = tagged }
            else if l.special != 0 { path = special }
            else if l.back != nil { path = twoSided }
            else { path = oneSided }
            path.move(to: pa); path.addLine(to: pb)
            if showTicks {
                let len = hypot(pb.x - pa.x, pb.y - pa.y)
                if len > 14 {
                    let mx = (pa.x + pb.x) / 2, my = (pa.y + pb.y) / 2
                    // Front side is on the right.
                    let nx = (pb.y - pa.y) / len, ny = -(pb.x - pa.x) / len
                    let tl: CGFloat = min(6, max(3, len * 0.08))
                    ticks.move(to: CGPoint(x: mx, y: my)); ticks.addLine(to: CGPoint(x: mx + nx * tl, y: my + ny * tl))
                }
            }
        }
        ctx.setLineCap(.round)
        func stroke(_ p: CGPath, _ c: CGColor, _ w: CGFloat) {
            ctx.addPath(p); ctx.setStrokeColor(c); ctx.setLineWidth(w); ctx.strokePath()
        }
        stroke(twoSided, CGTheme.twoSided, 1)
        stroke(oneSided, CGTheme.oneSided, 1.25)
        stroke(special, CGTheme.special, 1.25)
        stroke(tagged, CGTheme.tagged, 3)
        stroke(ticks, CGTheme.twoSided, 1)
        stroke(selected, CGTheme.selection, 2)

        if isLines, let h = doc.canvas.hover, h < map.linedefs.count {
            let pa = toView(map.start(of: h)), pb = toView(map.end(of: h))
            ctx.setStrokeColor(CGTheme.hover); ctx.setLineWidth(3)
            ctx.move(to: pa); ctx.addLine(to: pb); ctx.strokePath()
        }
    }

    private func drawVertices(_ ctx: CGContext, doc: EditorDocument) {
        let map = doc.map
        let isVerts = doc.mode == .vertices
        guard isVerts || doc.drawTool || scale > 1.2 else { return }
        let vis = visibleWorld
        let normal = CGMutablePath(), sel = CGMutablePath()
        let r: CGFloat = isVerts ? 2.5 : 1.75
        for (i, v) in map.vertices.enumerated() where vis.contains(v.point) {
            let p = toView(v.point)
            let rect = CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2)
            if isVerts && doc.selection.contains(i) { sel.addRect(rect.insetBy(dx: -1, dy: -1)) } else { normal.addRect(rect) }
        }
        ctx.setFillColor(isVerts ? CGTheme.vertex : CGTheme.twoSided)
        ctx.addPath(normal); ctx.fillPath()
        ctx.setFillColor(CGTheme.selection)
        ctx.addPath(sel); ctx.fillPath()
        if isVerts, let h = doc.canvas.hover, h < map.vertices.count {
            let p = toView(map.vertices[h].point)
            ctx.setStrokeColor(CGTheme.hover); ctx.setLineWidth(1.5)
            ctx.stroke(CGRect(x: p.x - 5, y: p.y - 5, width: 10, height: 10))
        }
    }

    private func drawThings(_ ctx: CGContext, doc: EditorDocument) {
        let map = doc.map
        let isThings = doc.mode == .things
        let vis = visibleWorld
        let alpha: CGFloat = isThings ? 1 : 0.4
        for (i, t) in map.things.enumerated() {
            let def = GameConfig.thing(t.type)
            let rw = Double(def.radius)
            guard vis.intersects(Rect(minX: t.x - rw, minY: t.y - rw, maxX: t.x + rw, maxY: t.y + rw)) else { continue }
            let c = toView(t.point)
            let r = max(3, CGFloat(rw * scale))
            let rect = CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2)
            let color = def.category.color.withAlphaComponent(alpha).cgColor
            let selected = isThings && doc.selection.contains(i)
            let hovered = isThings && doc.canvas.hover == i

            ctx.setFillColor(def.category.color.withAlphaComponent(0.12 * alpha).cgColor)
            ctx.fill(rect)

            if doc.showTextures, r > 11, let sprite = def.sprite, let img = ImageCache.shared.sprite(sprite, doc.resources) {
                let iw = CGFloat(img.width), ih = CGFloat(img.height)
                let s = min(rect.width * 0.95 / iw, rect.height * 0.95 / ih)
                let dr = CGRect(x: c.x - iw * s / 2, y: c.y - ih * s / 2, width: iw * s, height: ih * s)
                ctx.saveGState()
                ctx.setAlpha(alpha)
                ctx.interpolationQuality = .none
                ctx.draw(img, in: dr)
                ctx.restoreGState()
            }

            ctx.setStrokeColor(selected ? CGTheme.selection : (hovered ? CGTheme.hover : color))
            ctx.setLineWidth(selected ? 2 : 1)
            ctx.stroke(rect)
            // Facing indicator
            let ang = Double(t.angle) * .pi / 180
            let tip = CGPoint(x: c.x + cos(ang) * r, y: c.y + sin(ang) * r)
            ctx.move(to: c); ctx.addLine(to: tip)
            ctx.strokePath()
            if selected {
                ctx.setFillColor(CGTheme.selectionFill); ctx.fill(rect)
            }
        }
    }

    private func drawOverlays(_ ctx: CGContext, doc: EditorDocument) {
        // Box selection
        if case let .box(s, c, _) = drag {
            let a = toView(s), b = toView(c)
            let r = CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
            ctx.setFillColor(NSColor(hex: 0xFF5A1F, alpha: 0.07).cgColor); ctx.fill(r)
            ctx.setStrokeColor(CGTheme.selection); ctx.setLineWidth(1)
            ctx.setLineDash(phase: 0, lengths: [4, 3]); ctx.stroke(r); ctx.setLineDash(phase: 0, lengths: [])
        }
        // Draw tool
        if doc.drawTool {
            let snap = drawSnap(doc)
            let cursor = snap.point
            let cp = toView(cursor)
            drawSnapMark(ctx, snap, doc: doc)
            // Crosshair
            ctx.setStrokeColor(NSColor(hex: 0xFF5A1F, alpha: 0.5).cgColor); ctx.setLineWidth(1)
            ctx.move(to: CGPoint(x: cp.x - 10, y: cp.y)); ctx.addLine(to: CGPoint(x: cp.x + 10, y: cp.y))
            ctx.move(to: CGPoint(x: cp.x, y: cp.y - 10)); ctx.addLine(to: CGPoint(x: cp.x, y: cp.y + 10))
            ctx.strokePath()
            let shape = shapePaths(doc: doc)
            if !shape.isEmpty, let (a, b) = shapeCorners(doc: doc) {
                ctx.setStrokeColor(CGTheme.draw); ctx.setLineWidth(2)
                for (i, path) in shape.enumerated() {
                    ctx.move(to: toView(path[0]))
                    for p in path.dropFirst() { ctx.addLine(to: toView(p)) }
                    if i == 0 { ctx.closePath() }
                }
                ctx.strokePath()
                let label = doc.drawShape == .ellipse
                    ? String(format: "%.0f × %.0f · %d SIDES", abs(b.x - a.x), abs(b.y - a.y), doc.ellipseSides)
                    : String(format: "%.0f × %.0f", abs(b.x - a.x), abs(b.y - a.y))
                let top = toView(Vec2((a.x + b.x) / 2, max(a.y, b.y)))
                drawLabel(ctx, label, at: CGPoint(x: top.x, y: top.y + 14))
            }
            if !drawPoints.isEmpty {
                ctx.setStrokeColor(CGTheme.draw); ctx.setLineWidth(2)
                ctx.move(to: toView(drawPoints[0]))
                for p in drawPoints.dropFirst() { ctx.addLine(to: toView(p)) }
                ctx.strokePath()
                ctx.setLineDash(phase: 0, lengths: [5, 4])
                ctx.move(to: toView(drawPoints.last!)); ctx.addLine(to: cp); ctx.strokePath()
                ctx.setLineDash(phase: 0, lengths: [])
                ctx.setFillColor(CGTheme.draw)
                for (i, p) in drawPoints.enumerated() {
                    let v = toView(p)
                    let r: CGFloat = i == 0 ? 4.5 : 3
                    ctx.fill(CGRect(x: v.x - r, y: v.y - r, width: r * 2, height: r * 2))
                }
                // Length label
                let len = drawPoints.last!.distance(to: cursor)
                drawLabel(ctx, String(format: "%.0f", len), at: CGPoint(x: (toView(drawPoints.last!).x + cp.x) / 2, y: (toView(drawPoints.last!).y + cp.y) / 2 + 8))
            }
        }
        drawTagLinks(ctx, doc: doc)
        // Picking a remote door's switch: light up its door sectors' outlines and the line that
        // a click would pick.
        if let doc = self.doc, let pending = doc.pendingDoorSwitch {
            ctx.saveGState()
            ctx.setStrokeColor(CGTheme.tagged); ctx.setLineWidth(2.5)
            for l in doc.map.linedefs.indices {
                let tagged = [doc.map.frontSector(of: l), doc.map.backSector(of: l)].contains { s in s.map { doc.map.sectors[$0].tag == pending.tag } ?? false }
                guard tagged else { continue }
                ctx.move(to: toView(doc.map.start(of: l))); ctx.addLine(to: toView(doc.map.end(of: l)))
            }
            ctx.strokePath()
            if let l = doc.map.nearestLinedef(to: doc.canvas.cursor, within: pickRadius) {
                let a = toView(doc.map.start(of: l)), b = toView(doc.map.end(of: l))
                ctx.setStrokeColor(CGTheme.draw); ctx.setLineWidth(4)
                ctx.move(to: a); ctx.addLine(to: b); ctx.strokePath()
                drawLabel(ctx, "SWITCH · TAG \(pending.tag)", at: CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2 + 10))
            }
            ctx.restoreGState()
        }
        // Moving: show delta
        if case let .move(anchor, _) = drag, let doc = self.doc {
            _ = doc
            drawLabel(ctx, String(format: "%.0f, %.0f", anchor.x, anchor.y), at: CGPoint(x: toView(anchor).x + 12, y: toView(anchor).y + 12))
        }
    }

    /// Shows what the draw tool snapped to: the line it will split, lit up, with a diamond where
    /// the new vertex goes; or a ring round an existing vertex it will join.
    private func drawSnapMark(_ ctx: CGContext, _ snap: DrawSnap, doc: EditorDocument) {
        let c = toView(snap.point)
        if let l = snap.linedef {
            ctx.saveGState()
            ctx.setStrokeColor(CGTheme.hover); ctx.setLineWidth(3)
            ctx.move(to: toView(doc.map.start(of: l))); ctx.addLine(to: toView(doc.map.end(of: l)))
            ctx.strokePath()
            let r: CGFloat = 6
            ctx.move(to: CGPoint(x: c.x, y: c.y - r)); ctx.addLine(to: CGPoint(x: c.x + r, y: c.y))
            ctx.addLine(to: CGPoint(x: c.x, y: c.y + r)); ctx.addLine(to: CGPoint(x: c.x - r, y: c.y)); ctx.closePath()
            ctx.setFillColor(CGTheme.canvas); ctx.setStrokeColor(CGTheme.draw); ctx.setLineWidth(2)
            ctx.drawPath(using: .fillStroke)
            ctx.restoreGState()
            if drawPoints.isEmpty {
                drawLabel(ctx, String(format: "%.0f, %.0f", snap.point.x, snap.point.y), at: CGPoint(x: c.x, y: c.y + 12))
            }
        } else if snap.vertex != nil {
            ctx.saveGState()
            ctx.setStrokeColor(CGTheme.draw); ctx.setLineWidth(2)
            ctx.strokeEllipse(in: CGRect(x: c.x - 7, y: c.y - 7, width: 14, height: 14))
            ctx.restoreGState()
        }
    }

    private func drawLabel(_ ctx: CGContext, _ s: String, at p: CGPoint) {
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedSystemFont(ofSize: 10, weight: .semibold),
            .foregroundColor: NSColor(hex: 0x0C0C0D),
        ]
        let str = NSAttributedString(string: s, attributes: attrs)
        let size = str.size()
        let r = CGRect(x: p.x - size.width / 2 - 5, y: p.y - 2, width: size.width + 10, height: size.height + 4)
        ctx.setFillColor(CGTheme.selection)
        ctx.fill(r)
        NSGraphicsContext.saveGraphicsState()
        str.draw(at: CGPoint(x: r.minX + 5, y: r.minY + 2))
        NSGraphicsContext.restoreGraphicsState()
    }

    // MARK: - Hit testing

    var pickRadius: Double { 8 / scale }

    func hit(at w: Vec2) -> Int? {
        guard let doc else { return nil }
        let map = doc.map
        switch doc.mode {
        case .vertices: return map.nearestVertex(to: w, within: pickRadius * 1.2)
        case .linedefs: return map.nearestLinedef(to: w, within: pickRadius)
        case .sectors: return map.sector(at: w)
        case .things:
            let extra = 4 / scale
            return map.nearestThing(to: w) { Double(GameConfig.thing($0).radius) + extra }
        }
    }

    /// Where the draw tool would put a point, and what it snapped to.
    struct DrawSnap {
        var point: Vec2
        var vertex: Int? = nil
        var linedef: Int? = nil
    }

    /// Snapping for the draw tool, strongest first: an existing vertex, the path's first point,
    /// a nearby line (on a grid crossing if there's one close by), then the grid. ⌥ turns it off.
    func drawSnap(_ doc: EditorDocument) -> DrawSnap {
        let w = doc.canvas.cursor
        if let v = doc.map.nearestVertex(to: w, within: pickRadius) { return DrawSnap(point: doc.map.vertices[v].point, vertex: v) }
        if let first = drawPoints.first, first.distance(to: w) <= pickRadius { return DrawSnap(point: first) }
        if NSEvent.modifierFlags.contains(.option) { return DrawSnap(point: Vec2(w.x.rounded(), w.y.rounded())) }
        if let l = doc.map.nearestLinedef(to: w, within: pickRadius) {
            let p = doc.map.snapPoint(onLinedef: l, near: w, grid: doc.snap ? Double(doc.gridSize) : nil)
            return DrawSnap(point: p, linedef: l)
        }
        return DrawSnap(point: doc.snapped(w))
    }

    func drawCursorWorld(_ doc: EditorDocument) -> Vec2 { drawSnap(doc).point }

    // MARK: - Drag and drop (thing palette)

    private func dropUpdate(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard let doc, let t = ThingDrag.type(from: sender.draggingPasteboard.string(forType: .string)) else {
            if dropThingType != nil { dropThingType = nil; needsDisplay = true }
            return []
        }
        dropThingType = t
        doc.canvas.cursor = toWorld(convert(sender.draggingLocation, from: nil))
        needsDisplay = true
        return .copy
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { dropUpdate(sender) }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { dropUpdate(sender) }
    override func draggingExited(_ sender: NSDraggingInfo?) { dropThingType = nil; needsDisplay = true }
    override func draggingEnded(_ sender: NSDraggingInfo) { dropThingType = nil; needsDisplay = true }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        defer { dropThingType = nil; needsDisplay = true }
        guard let doc, let t = ThingDrag.type(from: sender.draggingPasteboard.string(forType: .string)) else { return false }
        doc.insertThing(at: toWorld(convert(sender.draggingLocation, from: nil)), type: t)
        window?.makeFirstResponder(self)
        return true
    }

    // MARK: - Mouse

    override func mouseMoved(with event: NSEvent) {
        guard let doc else { return }
        let p = convert(event.locationInWindow, from: nil)
        let w = toWorld(p)
        doc.canvas.cursor = w
        doc.canvas.hoverSector = doc.map.sector(at: w)
        let h = doc.drawTool ? nil : hit(at: w)
        if h != doc.canvas.hover { doc.canvas.hover = h }
        updateCursor()
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        doc?.canvas.hover = nil
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        guard let doc else { return }
        window?.makeFirstResponder(self)
        let p = convert(event.locationInWindow, from: nil)
        let w = toWorld(p)

        if spaceDown { drag = .pan(last: p); return }

        if doc.placement != nil {
            // ⌥-click stamps repeatedly; a plain click drops it and returns to editing.
            doc.commitPlacement(at: w, keepGoing: event.modifierFlags.contains(.option))
            needsDisplay = true
            return
        }

        if doc.pendingDoorSwitch != nil {
            if let l = doc.map.nearestLinedef(to: w, within: pickRadius) { doc.linkDoorSwitch(l) }
            else { doc.flash("Click a line to make it the door's switch · Esc to skip") }
            needsDisplay = true
            return
        }

        if doc.drawTool {
            if doc.drawShape != .lines { handleShapeDown(doc: doc) }
            else { handleDrawClick(doc: doc, double: event.clickCount == 2) }
            return
        }

        if cameraMouseDown(event, at: p, doc: doc) { return }

        if event.clickCount == 2 {
            if doc.mode == .things && hit(at: w) == nil { doc.insertThing(at: w) }
            else if doc.mode == .sectors || doc.mode == .linedefs, hit(at: w) != nil { /* inspector already shows */ }
            return
        }
        let h = hit(at: w)
        let additive = event.modifierFlags.contains(.shift) || event.modifierFlags.contains(.command)
        drag = .pending(start: p, hit: h, additive: additive)
    }

    /// Clicks on the 3D camera marker: drag the body to move it, the knob to turn it,
    /// double-click to open the 3D view there. Returns true if the click was the marker's.
    private func cameraMouseDown(_ event: NSEvent, at p: NSPoint, doc: EditorDocument) -> Bool {
        guard let part = cameraHit(at: p, doc: doc) else { return false }
        if event.clickCount == 2 { doc.open3D(); return true }
        let m = doc.cameraMark
        doc.camera3D = m
        switch part {
        case .body: drag = .camera(grab: toWorld(p) - m.position)
        case .aim: drag = .cameraAim
        }
        NSCursor.closedHand.set()
        needsDisplay = true
        return true
    }

    override func mouseDragged(with event: NSEvent) {
        guard let doc else { return }
        let p = convert(event.locationInWindow, from: nil)
        let w = toWorld(p)
        doc.canvas.cursor = w
        if doc.drawTool, shapeStart != nil { shapeDragged = true; needsDisplay = true; return }
        switch drag {
        case .pan(let last):
            center = center - Vec2(p.x - last.x, p.y - last.y) / scale
            drag = .pan(last: p)
            needsDisplay = true
        case .pending(let start, let h, let additive):
            guard hypot(p.x - start.x, p.y - start.y) > 3 else { return }
            let sw = toWorld(start)
            if let h {
                if !doc.selection.contains(h) {
                    doc.selection = additive ? doc.selection.union([h]) : [h]
                }
                let anchor = anchorPoint(for: h, doc: doc) ?? doc.snapped(sw)
                doc.beginLive()
                drag = .move(anchor: anchor, grabWorld: sw)
                mouseDragged(with: event)
            } else {
                if !additive { doc.selection = [] }
                drag = .box(start: sw, current: w, additive: additive)
            }
        case .box(let s, _, let additive):
            drag = .box(start: s, current: w, additive: additive)
            needsDisplay = true
        case .camera(let grab):
            let raw = w - grab
            let pos = event.modifierFlags.contains(.option) ? Vec2(raw.x.rounded(), raw.y.rounded()) : doc.snapped(raw)
            doc.camera3D = CameraMark(position: pos, yaw: doc.cameraMark.yaw)
            needsDisplay = true
        case .cameraAim:
            let c = doc.cameraMark.position
            guard w.distance(to: c) > 1 else { return }
            var yaw = atan2(w.y - c.y, w.x - c.x) * 180 / .pi
            if yaw < 0 { yaw += 360 }
            // Snap to 45° steps unless ⌥ is held.
            if !event.modifierFlags.contains(.option) { yaw = ((yaw / 45).rounded() * 45).truncatingRemainder(dividingBy: 360) }
            doc.camera3D = CameraMark(position: c, yaw: yaw)
            needsDisplay = true
        case .move(let anchor, let grab):
            let raw = anchor + (w - grab)
            let target = event.modifierFlags.contains(.option) ? Vec2(raw.x.rounded(), raw.y.rounded()) : doc.snapped(raw)
            let anchorStart = anchorPoint(forSelectionIn: doc) ?? anchor
            _ = anchorStart
            let delta = target - anchor
            let sel = doc.selection
            let mode = doc.mode
            doc.updateLive { m in
                switch mode {
                case .things: m.move(things: sel, by: delta)
                case .vertices: m.move(vertices: sel, by: delta)
                case .linedefs: m.move(vertices: m.vertices(ofLinedefs: sel), by: delta)
                case .sectors: m.move(vertices: m.vertices(ofSectors: sel), by: delta)
                }
            }
            needsDisplay = true
        case .none: break
        }
    }

    override func mouseUp(with event: NSEvent) {
        guard let doc else { return }
        // A dragged shape finishes on release; a click leaves it open for a second click.
        if doc.drawTool, shapeStart != nil, shapeDragged { commitShape(doc: doc); return }
        switch drag {
        case .pending(_, let h, let additive):
            if let h {
                if additive { if doc.selection.contains(h) { doc.selection.remove(h) } else { doc.selection.insert(h) } }
                else { doc.selection = [h] }
            } else if !additive {
                doc.selection = []
            }
        case .box(let s, let c, let additive):
            let picked = objects(in: Rect(s, c), doc: doc)
            doc.selection = additive ? doc.selection.union(picked) : picked
        case .move:
            let sel = doc.selection
            let mode = doc.mode
            doc.commitLive(mode == .things ? "Move Things" : "Move Geometry") { m in
                switch mode {
                case .things: break
                case .vertices: m.mergeCoincidentVertices(involving: sel)
                case .linedefs: m.mergeCoincidentVertices(involving: m.vertices(ofLinedefs: sel))
                case .sectors: m.mergeCoincidentVertices(involving: m.vertices(ofSectors: sel))
                }
            }
        default: break
        }
        drag = .none
        updateCursor()
        needsDisplay = true
    }

    override func rightMouseDown(with event: NSEvent) {
        guard let doc else { return }
        if doc.drawTool && !drawPoints.isEmpty { commitDraw(doc: doc, closed: false); return }
        let w = toWorld(convert(event.locationInWindow, from: nil))
        if let h = hit(at: w), !doc.selection.contains(h) { doc.selection = [h] }
        NSMenu.popUpContextMenu(contextMenu(at: w, doc: doc), with: event, for: self)
    }

    override func otherMouseDown(with event: NSEvent) { drag = .pan(last: convert(event.locationInWindow, from: nil)) }
    override func otherMouseDragged(with event: NSEvent) { mouseDragged(with: event) }
    override func otherMouseUp(with event: NSEvent) { drag = .none }

    override func scrollWheel(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if event.hasPreciseScrollingDeltas && !event.modifierFlags.contains(.command) {
            center = center + Vec2(-event.scrollingDeltaX, event.scrollingDeltaY) / scale
            needsDisplay = true
        } else {
            let dy = event.scrollingDeltaY
            guard dy != 0 else { return }
            let f = event.hasPreciseScrollingDeltas ? pow(1.01, dy) : (dy > 0 ? 1.18 : 1 / 1.18)
            zoom(by: f, at: p)
        }
        if let doc { doc.canvas.cursor = toWorld(p) }
    }

    override func magnify(with event: NSEvent) {
        zoom(by: 1 + event.magnification, at: convert(event.locationInWindow, from: nil))
    }

    private func anchorPoint(for h: Int, doc: EditorDocument) -> Vec2? {
        let m = doc.map
        switch doc.mode {
        case .vertices: return h < m.vertices.count ? m.vertices[h].point : nil
        case .things: return h < m.things.count ? m.things[h].point : nil
        case .linedefs: return h < m.linedefs.count ? m.start(of: h) : nil
        case .sectors:
            let verts = m.vertices(ofSectors: [h])
            return verts.first.map { m.vertices[$0].point }
        }
    }

    private func anchorPoint(forSelectionIn doc: EditorDocument) -> Vec2? { nil }

    private func objects(in r: Rect, doc: EditorDocument) -> Set<Int> {
        let m = doc.map
        switch doc.mode {
        case .vertices: return Set(m.vertices.indices.filter { r.contains(m.vertices[$0].point) })
        case .things: return Set(m.things.indices.filter { r.contains(m.things[$0].point) })
        case .linedefs: return Set(m.linedefs.indices.filter { r.contains(m.start(of: $0)) && r.contains(m.end(of: $0)) })
        case .sectors:
            var inside = [Bool](repeating: true, count: m.sectors.count)
            var any = [Bool](repeating: false, count: m.sectors.count)
            for l in m.linedefs.indices {
                let ok = r.contains(m.start(of: l)) && r.contains(m.end(of: l))
                for s in [m.frontSector(of: l), m.backSector(of: l)] {
                    guard let s, s < inside.count else { continue }
                    any[s] = true
                    if !ok { inside[s] = false }
                }
            }
            return Set(m.sectors.indices.filter { inside[$0] && any[$0] })
        }
    }

    // MARK: - Draw tool

    private func handleDrawClick(doc: EditorDocument, double: Bool) {
        let p = drawCursorWorld(doc)
        if let first = drawPoints.first, p == first, drawPoints.count >= 3 {
            commitDraw(doc: doc, closed: true)
            return
        }
        if drawPoints.last == p {
            if double && drawPoints.count >= 2 { commitDraw(doc: doc, closed: false) }
            return
        }
        drawPoints.append(p)
        // Ending on existing geometry (not the start) finishes an open path, e.g. to split a sector.
        if drawPoints.count >= 2 {
            let onVertex = doc.map.vertices.contains { $0.x == p.x && $0.y == p.y }
            let onLine = doc.map.linedefs.indices.contains { Geo.distance(p, segmentFrom: doc.map.start(of: $0), to: doc.map.end(of: $0)) < 0.5 }
            if onVertex || onLine { commitDraw(doc: doc, closed: false) }
        }
        needsDisplay = true
    }

    private func handleShapeDown(doc: EditorDocument) {
        if shapeStart == nil {
            shapeStart = drawCursorWorld(doc)
            shapeDragged = false
        } else {
            commitShape(doc: doc)
        }
        needsDisplay = true
    }

    /// The shape's corners: the first corner and the (snapped) pointer, squared with ⇧.
    private func shapeCorners(doc: EditorDocument) -> (Vec2, Vec2)? {
        guard let a = shapeStart else { return nil }
        var b = drawCursorWorld(doc)
        if NSEvent.modifierFlags.contains(.shift) {
            let size = max(abs(b.x - a.x), abs(b.y - a.y))
            b = Vec2(a.x + (b.x >= a.x ? size : -size), a.y + (b.y >= a.y ? size : -size))
        }
        return (a, b)
    }

    /// The outlines a shape will draw (the closed outline first, then any grid lines).
    private func shapePaths(doc: EditorDocument) -> [[Vec2]] {
        guard let (a, b) = shapeCorners(doc: doc), a.x != b.x, a.y != b.y else { return [] }
        switch doc.drawShape {
        case .lines: return []
        case .rectangle: return [MapData.rectanglePath(a, b)]
        case .ellipse: return [MapData.ellipsePath(a, b, sides: doc.ellipseSides)]
        case .grid:
            let x0 = min(a.x, b.x), x1 = max(a.x, b.x), y0 = min(a.y, b.y), y1 = max(a.y, b.y)
            var paths = [MapData.rectanglePath(a, b)]
            for i in 1..<max(1, doc.gridCols) {
                let x = (x0 + (x1 - x0) * Double(i) / Double(doc.gridCols)).rounded()
                paths.append([Vec2(x, y0), Vec2(x, y1)])
            }
            for j in 1..<max(1, doc.gridRows) {
                let y = (y0 + (y1 - y0) * Double(j) / Double(doc.gridRows)).rounded()
                paths.append([Vec2(x0, y), Vec2(x1, y)])
            }
            return paths
        }
    }

    private func commitShape(doc: EditorDocument) {
        defer { shapeStart = nil; shapeDragged = false; needsDisplay = true }
        guard let (a, b) = shapeCorners(doc: doc), a.x != b.x, a.y != b.y else { return }
        let defaults = doc.defaults
        switch doc.drawShape {
        case .lines: return
        case .rectangle:
            doc.edit("Draw Rectangle") { $0.draw(path: MapData.rectanglePath(a, b), closed: true, defaults: defaults) }
        case .ellipse:
            let pts = MapData.ellipsePath(a, b, sides: doc.ellipseSides)
            guard pts.count >= 3 else { doc.flash("Too small for \(doc.ellipseSides) sides — draw it bigger"); return }
            doc.edit("Draw Ellipse") { $0.draw(path: pts, closed: true, defaults: defaults) }
        case .grid:
            let (c, r) = (doc.gridCols, doc.gridRows)
            doc.edit("Draw Grid") { $0.drawGrid(a, b, cols: c, rows: r, defaults: defaults) }
        }
    }

    func commitDraw(doc: EditorDocument, closed: Bool) {
        let pts = drawPoints
        drawPoints = []
        guard pts.count >= 2 else { needsDisplay = true; return }
        let defaults = doc.defaults
        doc.edit(closed ? "Draw Sector" : "Draw Lines") { $0.draw(path: pts, closed: closed, defaults: defaults) }
        needsDisplay = true
    }

    // MARK: - Keyboard

    override func keyDown(with event: NSEvent) {
        guard let doc else { return }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if flags.contains(.command) { super.keyDown(with: event); return }
        let shift = flags.contains(.shift)
        switch event.keyCode {
        case 48 where doc.drawTool: // tab cycles draw shapes
            let all = DrawShape.allCases
            let i = all.firstIndex(of: doc.drawShape) ?? 0
            doc.drawShape = all[(i + (shift ? all.count - 1 : 1)) % all.count]
            drawPoints = []; shapeStart = nil
            needsDisplay = true; return
        case 53: // esc
            if doc.pendingDoorSwitch != nil { doc.cancelDoorSwitch() }
            else if doc.placement != nil { doc.cancelPlacement() }
            else if !drawPoints.isEmpty { drawPoints = [] }
            else if shapeStart != nil { shapeStart = nil }
            else if doc.drawTool { doc.drawTool = false }
            else if doc.isLive { doc.cancelLive(); drag = .none }
            else { doc.selectNone() }
            needsDisplay = true; return
        case 36, 76: // return
            if doc.placement != nil { doc.commitPlacement(at: doc.canvas.cursor, keepGoing: false); needsDisplay = true; return }
            if doc.drawTool && drawPoints.count >= 2 { commitDraw(doc: doc, closed: false) }
            return
        case 51, 117: // delete
            if doc.drawTool && !drawPoints.isEmpty { drawPoints.removeLast(); needsDisplay = true }
            else { doc.deleteSelection() }
            return
        case 123: doc.nudge(Vec2(-1, 0)); return
        case 124: doc.nudge(Vec2(1, 0)); return
        case 125: doc.nudge(Vec2(0, -1)); return
        case 126: doc.nudge(Vec2(0, 1)); return
        case 116: shift ? doc.adjustSectorHeights(floor: 0, ceiling: 8) : doc.adjustSectorHeights(floor: 8, ceiling: 0); return // page up
        case 121: shift ? doc.adjustSectorHeights(floor: 0, ceiling: -8) : doc.adjustSectorHeights(floor: -8, ceiling: 0); return
        case 115: frameMap(); return // home
        case 49: spaceDown = true; NSCursor.openHand.set(); return
        default: break
        }
        guard let ch = event.charactersIgnoringModifiers?.lowercased() else { return }
        if doc.placement != nil, ch == "r" || ch == "m" {
            ch == "r" ? doc.rotatePlacement() : doc.mirrorPlacement()
            needsDisplay = true
            return
        }
        switch ch {
        case "v", "1": doc.setMode(.vertices)
        case "l", "2": doc.setMode(.linedefs)
        case "s", "3": doc.setMode(.sectors)
        case "t", "4": doc.setMode(.things)
        case "d": doc.drawTool.toggle(); drawPoints = []
        case "i": insertAtCursor(doc)
        case "f": doc.flipLinedefs()
        case "x": doc.splitSelectedLinedefs()
        case "g": doc.snap.toggle(); doc.flash(doc.snap ? "Snap On" : "Snap Off")
        case "[": doc.cycleGrid(-1)
        case "]": doc.cycleGrid(1)
        case "h": frameMap()
        case "z": doc.focusOnSelection()
        case "p": doc.showTextures.toggle()
        case "o": doc.requestDoor()
        case "`": doc.show3D.toggle()
        case ",": doc.mode == .things ? doc.rotateThings(45) : doc.adjustLight(-16)
        case ".": doc.mode == .things ? doc.rotateThings(-45) : doc.adjustLight(16)
        case "=", "+": zoom(by: 1.4, at: NSPoint(x: bounds.midX, y: bounds.midY))
        case "-": zoom(by: 1 / 1.4, at: NSPoint(x: bounds.midX, y: bounds.midY))
        default: super.keyDown(with: event)
        }
        needsDisplay = true
    }

    override func keyUp(with event: NSEvent) {
        if event.keyCode == 49 { spaceDown = false; updateCursor() }
    }

    func insertAtCursor(_ doc: EditorDocument) {
        let w = doc.canvas.cursor
        switch doc.mode {
        case .things: doc.insertThing(at: w)
        case .vertices, .linedefs:
            if let l = doc.map.nearestLinedef(to: w, within: pickRadius * 2) {
                let a = doc.map.start(of: l), b = doc.map.end(of: l)
                let t = max(0, min(1, Geo.projection(w, a: a, b: b)))
                var p = a + (b - a) * t
                p = Vec2(p.x.rounded(), p.y.rounded())
                doc.edit("Split Linedef") { $0.splitLinedef(l, at: p) }
            }
        case .sectors:
            doc.drawTool = true
        }
    }

    func updateCursor() {
        guard let doc else { return }
        if doc.drawTool { NSCursor.crosshair.set() }
        else if spaceDown { return }
        else if case .camera = drag { NSCursor.closedHand.set() }
        else if case .cameraAim = drag { NSCursor.closedHand.set() }
        else if doc.placement == nil, let window, cameraHit(at: convert(window.mouseLocationOutsideOfEventStream, from: nil), doc: doc) != nil {
            NSCursor.openHand.set()
        }
        else { NSCursor.arrow.set() }
    }

    override func cursorUpdate(with event: NSEvent) { updateCursor() }

    // MARK: - Context menu

    private func contextMenu(at w: Vec2, doc: EditorDocument) -> NSMenu {
        let menu = NSMenu()
        func item(_ title: String, _ key: String = "", _ action: @escaping () -> Void) {
            let i = ClosureMenuItem(title: title, keyEquivalent: key, action: action)
            menu.addItem(i)
        }
        let hasSel = !doc.selection.isEmpty
        switch doc.mode {
        case .things:
            item("Insert Thing Here") { doc.insertThing(at: w) }
            if hasSel {
                item("Duplicate") { doc.duplicateSelection() }
                item("Rotate 45° CCW") { doc.rotateThings(45) }
                item("Rotate 45° CW") { doc.rotateThings(-45) }
            }
        case .linedefs:
            if hasSel {
                item("Insert Door…") { doc.requestDoor() }
                item("Flip Linedefs") { doc.flipLinedefs() }
                item("Split in Half") { doc.splitSelectedLinedefs() }
            }
            item("Split Nearest Line Here") { self.insertAtCursor(doc) }
        case .sectors:
            if hasSel {
                item("Make Door…") { doc.requestDoor() }
                if doc.selection.count >= 2 {
                    item("Join Sectors") { doc.joinSelectedSectors(merge: false) }
                    item("Merge Sectors") { doc.joinSelectedSectors(merge: true) }
                }
                item("Raise Floor 8") { doc.adjustSectorHeights(floor: 8, ceiling: 0) }
                item("Lower Floor 8") { doc.adjustSectorHeights(floor: -8, ceiling: 0) }
                item("Raise Ceiling 8") { doc.adjustSectorHeights(floor: 0, ceiling: 8) }
                item("Lower Ceiling 8") { doc.adjustSectorHeights(floor: 0, ceiling: -8) }
                item("Brighter") { doc.adjustLight(16) }
                item("Darker") { doc.adjustLight(-16) }
            }
            item("Draw New Sector") { doc.drawTool = true }
        case .vertices:
            item("Split Nearest Line Here") { self.insertAtCursor(doc) }
        }
        menu.addItem(.separator())
        if hasSel {
            item("Cut") { doc.cutSelection() }
            item("Copy") { doc.copySelection() }
        }
        if let f = EditorDocument.readClipboard() {
            item("Paste Here") { doc.place(f, offset: doc.placementOffset(for: f, at: w)) }
        }
        if hasSel && doc.mode != .things {
            item("Save as Prefab…") { doc.saveSelectionAsPrefab() }
        }
        if hasSel {
            menu.addItem(.separator())
            item("Zoom to Selection") { doc.focusOnSelection() }
            item("Delete") { doc.deleteSelection() }
        }
        menu.addItem(.separator())
        item("Open 3D View Here") { doc.open3D(at: w) }
        item("Test from Here") {
            doc.camera3D = CameraMark(position: doc.snapped(w), yaw: doc.cameraMark.yaw)
            self.needsDisplay = true
            doc.testPlay(fromCamera: true)
        }
        item("Move 3D Camera Here") { doc.camera3D = CameraMark(position: doc.snapped(w), yaw: doc.cameraMark.yaw); self.needsDisplay = true }
        if doc.mode == .things, doc.selection.count == 1, let t = doc.selection.first, t < doc.map.things.count {
            let th = doc.map.things[t]
            item("Open 3D View from This Thing") { doc.open3D(at: th.point, yaw: Double(th.angle)) }
        }
        return menu
    }
}

final class ClosureMenuItem: NSMenuItem {
    private let handler: () -> Void
    init(title: String, keyEquivalent: String, action: @escaping () -> Void) {
        handler = action
        super.init(title: title, action: #selector(fire), keyEquivalent: keyEquivalent)
        target = self
    }
    required init(coder: NSCoder) { fatalError() }
    @objc private func fire() { handler() }
}
