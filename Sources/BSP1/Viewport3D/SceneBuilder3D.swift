import Foundation
import BSPCore

/// GPU vertex: position, texture coordinate (normalized), light (0…1, or −1 for sky), and the
/// surface it belongs to (`SceneBuilder3D.surfaceID`, 0 for none) so the hovered one can glow.
struct Vertex3D {
    var x: Float, y: Float, z: Float
    var u: Float, v: Float
    var light: Float
    var surface: Float = 0
}

struct Draw3DBatch {
    var key: String
    var start: Int
    var count: Int
}

struct Scene3DMesh {
    var vertices: [Vertex3D] = []
    var batches: [Draw3DBatch] = []
}

/// A thing ready to be billboarded each frame.
struct Sprite3DInstance {
    var x: Float, y: Float, z: Float      // z = bottom of sprite (floor) or top (hanging)
    var key: String
    var width: Float, height: Float
    var leftOffset: Float, topOffset: Float
    var light: Float
    var hanging: Bool
}

/// Texture keys: "T:NAME" wall textures, "F:NAME" flats, "S:FRAME" sprites, "K:NAME" sky.
enum SceneBuilder3D {

    static let hangingTypes: Set<Int> = [49, 50, 51, 52, 53, 59, 60, 61, 62, 63, 73, 74, 75, 76, 77, 78]

    static func skyTextureName(for mapName: String) -> String {
        let n = mapName.uppercased()
        if n.hasPrefix("MAP"), let num = Int(n.dropFirst(3)) {
            return num < 12 ? "SKY1" : (num < 21 ? "SKY2" : "SKY3")
        }
        if n.count == 4, n.hasPrefix("E"), let ep = Int(String(n[n.index(n.startIndex, offsetBy: 1)])) {
            return "SKY\(max(1, min(4, ep)))"
        }
        return "SKY1"
    }

    static func isSky(_ flat: String) -> Bool { flat.uppercased() == "F_SKY1" }

    /// Per-vertex surface number, dense so it can index a per-surface flag table (exact in a
    /// Float): 0 = none, then each sector's floor and ceiling, then six parts per linedef.
    static func surfaceID(_ s: SurfaceRef, sectorCount: Int) -> Float {
        switch s {
        case let .floor(sec): return Float(1 + sec * 2)
        case let .ceiling(sec): return Float(2 + sec * 2)
        case let .wall(line, front, part):
            let p = part == .upper ? 0 : (part == .middle ? 1 : 2)
            return Float(1 + sectorCount * 2 + line * 6 + (front ? 0 : 3) + p)
        }
    }

    /// Size of the flag table `surfaceID` indexes into.
    static func surfaceCount(_ map: MapData) -> Int { 1 + map.sectors.count * 2 + map.linedefs.count * 6 }

    /// Batch-key suffix for scrolling walls.
    static let scrollSuffix = "#S"

    /// Size lookup so UVs can be normalized at build time.
    final class SizeCache {
        let resources: ResourceManager
        var sizes: [String: (Float, Float)] = [:]
        init(_ r: ResourceManager) { resources = r }
        func size(_ key: String) -> (Float, Float) {
            if let s = sizes[key] { return s }
            let name = String(key.dropFirst(2))
            var s: (Float, Float) = (64, 64)
            switch key.prefix(2) {
            case "T:", "K:": if let p = resources.texture(name) { s = (Float(p.width), Float(p.height)) }
            case "F:": s = (64, 64)
            case "S:": if let p = resources.sprite(name) { s = (Float(p.width), Float(p.height)) }
            default: break
            }
            sizes[key] = s
            return s
        }
    }

    static func build(map: MapData, resources: ResourceManager) -> Scene3DMesh {
        var groups: [String: [Vertex3D]] = [:]
        let sizes = SizeCache(resources)
        let skyKey = "K:" + skyTextureName(for: map.name)

        func light(_ l: Int, contrast: Int = 0) -> Float {
            Float(max(0, min(255, l + contrast))) / 255
        }

        // MARK: Floors & ceilings
        for s in map.sectors.indices {
            let sec = map.sectors[s]
            let tris = Triangulator.triangulate(sector: s, in: map)
            if tris.isEmpty { continue }
            let fz = Float(sec.floorHeight), cz = Float(sec.ceilingHeight)
            let l = light(sec.light)
            let fKey = isSky(sec.floorTexture) ? skyKey : "F:" + sec.floorTexture
            let cKey = isSky(sec.ceilingTexture) ? skyKey : "F:" + sec.ceilingTexture
            let fID = surfaceID(.floor(sector: s), sectorCount: map.sectors.count), cID = surfaceID(.ceiling(sector: s), sectorCount: map.sectors.count)
            var floorV: [Vertex3D] = [], ceilV: [Vertex3D] = []
            floorV.reserveCapacity(tris.count); ceilV.reserveCapacity(tris.count)
            var i = 0
            while i + 2 < tris.count {
                let a = tris[i], b = tris[i + 1], c = tris[i + 2]
                // Floor viewed from above: reverse winding to match walls (clockwise on screen).
                for p in [a, c, b] {
                    floorV.append(Vertex3D(x: Float(p.x), y: Float(p.y), z: fz, u: Float(p.x) / 64, v: Float(-p.y) / 64,
                                     light: fKey == skyKey ? -1 : l, surface: fID))
                }
                for p in [a, b, c] {
                    ceilV.append(Vertex3D(x: Float(p.x), y: Float(p.y), z: cz, u: Float(p.x) / 64, v: Float(-p.y) / 64,
                                    light: cKey == skyKey ? -1 : l, surface: cID))
                }
                i += 3
            }
            groups[fKey, default: []].append(contentsOf: floorV)
            groups[cKey, default: []].append(contentsOf: ceilV)
        }

        // MARK: Walls
        func wall(_ a: Vec2, _ b: Vec2, bottom: Float, top: Float, texTop: Float,
                  side: Sidedef, texture: String, light l: Float, surface: SurfaceRef, masked: Bool = false, scroll: Bool = false) {
            guard top > bottom, texture != "-", !texture.isEmpty else { return }
            let base = "T:" + texture
            // Scrolling walls (special 48) get their own batch so the renderer can shift their U.
            let key = scroll ? base + scrollSuffix : base
            let (tw, th) = sizes.size(base)
            let len = Float((b - a).length)
            let u0 = Float(side.xOffset) / tw
            let u1 = (Float(side.xOffset) + len) / tw
            // v grows downward from texTop; y offset shifts the texture up.
            let vTop = (texTop - top + Float(side.yOffset)) / th
            let vBot = (texTop - bottom + Float(side.yOffset)) / th
            let ax = Float(a.x), ay = Float(a.y), bx = Float(b.x), by = Float(b.y)
            let id = surfaceID(surface, sectorCount: map.sectors.count)
            let bl = Vertex3D(x: ax, y: ay, z: bottom, u: u0, v: vBot, light: l, surface: id)
            let tl = Vertex3D(x: ax, y: ay, z: top, u: u0, v: vTop, light: l, surface: id)
            let tr = Vertex3D(x: bx, y: by, z: top, u: u1, v: vTop, light: l, surface: id)
            let br = Vertex3D(x: bx, y: by, z: bottom, u: u1, v: vBot, light: l, surface: id)
            groups[key, default: []].append(contentsOf: [bl, tl, tr, bl, tr, br])
            _ = masked
        }

        for li in map.linedefs.indices {
            let line = map.linedefs[li]
            let v1 = map.vertices[line.v1].point, v2 = map.vertices[line.v2].point
            var contrast = 0
            if v1.y == v2.y { contrast = -16 } else if v1.x == v2.x { contrast = 16 }

            for isFront in [true, false] {
                guard let sideIndex = isFront ? line.front : line.back, sideIndex < map.sidedefs.count else { continue }
                let side = map.sidedefs[sideIndex]
                guard side.sector < map.sectors.count else { continue }
                let sec = map.sectors[side.sector]
                let a = isFront ? v1 : v2, b = isFront ? v2 : v1
                let l = light(sec.light, contrast: contrast)
                let f = Float(sec.floorHeight), c = Float(sec.ceilingHeight)
                let scrolls = line.special == 48
                let otherIndex = isFront ? line.back : line.front
                let other: Sector? = otherIndex.flatMap { $0 < map.sidedefs.count ? map.sidedefs[$0].sector : nil }
                    .flatMap { $0 < map.sectors.count ? map.sectors[$0] : nil }

                guard let back = other else {
                    // One-sided wall.
                    let texTop: Float
                    if line.flags.contains(.lowerUnpegged) {
                        texTop = f + sizes.size("T:" + side.middle).1
                    } else {
                        texTop = c
                    }
                    wall(a, b, bottom: f, top: c, texTop: texTop, side: side, texture: side.middle, light: l, surface: .wall(line: li, front: isFront, part: .middle), scroll: scrolls)
                    continue
                }
                let bf = Float(back.floorHeight), bc = Float(back.ceilingHeight)

                // Upper wall.
                if bc < c && !(isSky(sec.ceilingTexture) && isSky(back.ceilingTexture)) {
                    let texTop = line.flags.contains(.upperUnpegged) ? c : bc + sizes.size("T:" + side.upper).1
                    wall(a, b, bottom: max(bc, f), top: c, texTop: texTop, side: side, texture: side.upper, light: l, surface: .wall(line: li, front: isFront, part: .upper), scroll: scrolls)
                }
                // Lower wall.
                if bf > f {
                    let texTop = line.flags.contains(.lowerUnpegged) ? c : bf
                    wall(a, b, bottom: f, top: min(bf, c), texTop: texTop, side: side, texture: side.lower, light: l, surface: .wall(line: li, front: isFront, part: .lower), scroll: scrolls)
                }
                // Masked middle texture: one texture-height tall, clipped to the opening.
                if side.middle != "-" && !side.middle.isEmpty {
                    let th = sizes.size("T:" + side.middle).1
                    let openBottom = max(f, bf), openTop = min(c, bc)
                    var top: Float, bottom: Float
                    if line.flags.contains(.lowerUnpegged) {
                        bottom = openBottom + Float(side.yOffset); top = bottom + th
                    } else {
                        top = openTop + Float(side.yOffset); bottom = top - th
                    }
                    let texTop = top
                    var zeroOff = side; zeroOff.yOffset = 0
                    top = min(top, openTop); bottom = max(bottom, openBottom)
                    wall(a, b, bottom: bottom, top: top, texTop: texTop, side: zeroOff, texture: side.middle, light: l, surface: .wall(line: li, front: isFront, part: .middle), masked: true, scroll: scrolls)
                }
            }
        }

        var mesh = Scene3DMesh()
        // Opaque-ish first; sky last so it never overdraws (depth test handles it anyway).
        for key in groups.keys.sorted(by: { ($0 == skyKey ? 1 : 0, $0) < ($1 == skyKey ? 1 : 0, $1) }) {
            let verts = groups[key]!
            if verts.isEmpty { continue }
            mesh.batches.append(Draw3DBatch(key: key, start: mesh.vertices.count, count: verts.count))
            mesh.vertices.append(contentsOf: verts)
        }
        return mesh
    }

    static func sprites(map: MapData, resources: ResourceManager) -> [Sprite3DInstance] {
        var out: [Sprite3DInstance] = []
        for t in map.things {
            let def = GameConfig.thing(t.type)
            guard let frame = def.sprite, let pic = resources.sprite(frame) else { continue }
            let sector = map.sector(at: t.point).flatMap { $0 < map.sectors.count ? map.sectors[$0] : nil }
            let hanging = hangingTypes.contains(t.type)
            let z = Float(hanging ? (sector?.ceilingHeight ?? 128) : (sector?.floorHeight ?? 0))
            out.append(Sprite3DInstance(
                x: Float(t.x), y: Float(t.y), z: z, key: "S:" + frame,
                width: Float(pic.width), height: Float(pic.height),
                leftOffset: Float(pic.leftOffset), topOffset: Float(pic.topOffset),
                light: Float(sector?.light ?? 160) / 255, hanging: hanging))
        }
        return out
    }

    /// Camera-facing quads for every sprite, grouped by texture.
    static func billboards(_ sprites: [Sprite3DInstance], camera: Camera3D) -> Scene3DMesh {
        let r = camera.right
        let rx = Float(r.x), ry = Float(r.y)
        var groups: [String: [Vertex3D]] = [:]
        let cx = Float(camera.position.x), cy = Float(camera.position.y)
        for s in sprites {
            // Skip sprites the camera is standing inside (e.g. the player start it spawned on).
            if abs(s.x - cx) < 20 && abs(s.y - cy) < 20 { continue }
            let x0 = -s.leftOffset, x1 = s.width - s.leftOffset
            let top: Float = s.hanging ? s.z : s.z + s.topOffset
            let bottom = top - s.height
            let ax = s.x + rx * x0, ay = s.y + ry * x0
            let bx = s.x + rx * x1, by = s.y + ry * x1
            let bl = Vertex3D(x: ax, y: ay, z: bottom, u: 0, v: 1, light: s.light)
            let tl = Vertex3D(x: ax, y: ay, z: top, u: 0, v: 0, light: s.light)
            let tr = Vertex3D(x: bx, y: by, z: top, u: 1, v: 0, light: s.light)
            let br = Vertex3D(x: bx, y: by, z: bottom, u: 1, v: 1, light: s.light)
            groups[s.key, default: []].append(contentsOf: [bl, tl, tr, bl, tr, br])
        }
        var mesh = Scene3DMesh()
        for (key, verts) in groups {
            mesh.batches.append(Draw3DBatch(key: key, start: mesh.vertices.count, count: verts.count))
            mesh.vertices.append(contentsOf: verts)
        }
        return mesh
    }
}
