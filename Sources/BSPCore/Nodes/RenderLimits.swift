import Foundation

/// Estimates vanilla renderer limits — visplanes, drawsegs and openings — by replaying the
/// counting parts of Doom's software renderer (R_RenderBSPNode, R_AddLine, R_StoreWallRange,
/// R_FindPlane/R_CheckPlane) from sampled viewpoints across the map.
///
/// It walks the real node lumps, so the numbers follow the BSP the game will load. Sprites,
/// moving sectors and exact fixed-point rounding are left out, so counts can be off by a few;
/// treat them as estimates and leave headroom.
public enum RenderLimits {
    public static let maxVisplanes = 128
    public static let maxDrawsegs = 256
    public static let maxOpenings = 320 * 64

    public struct Options: Sendable {
        /// Grid spacing between sampled viewpoints, in map units.
        public var spacing: Double = 64
        /// View directions sampled at each point.
        public var angles: Int = 16
        /// Also look from every thing's position (players and monsters stand there).
        public var includeThings = true
        /// 320×168 is vanilla's default view with the status bar showing.
        public var viewWidth = 320
        public var viewHeight = 168
        public init() {}
    }

    /// Counts for one view.
    public struct Sample: Hashable, Sendable {
        public var point: Vec2
        /// Doom angle in degrees (0 = east, counter-clockwise).
        public var angle: Double
        public var sector: Int
        public var visplanes: Int
        public var drawsegs: Int
        public var openings: Int
    }

    public struct Report: Sendable {
        /// One entry per sampled point: the angle with the most visplanes, carrying the point's
        /// highest drawseg and opening counts over all angles.
        public var samples: [Sample] = []
        public var worstVisplanes: Sample?
        public var worstDrawsegs: Sample?
        public var worstOpenings: Sample?
        public var viewsChecked = 0

        public var maxVisplanes: Int { worstVisplanes?.visplanes ?? 0 }
        public var maxDrawsegs: Int { worstDrawsegs?.drawsegs ?? 0 }
        public var maxOpenings: Int { worstOpenings?.openings ?? 0 }
    }

    /// Samples the whole map. Builds nodes first if the map has none.
    public static func estimate(_ map: MapData, options: Options = Options()) -> Report {
        guard let scene = Scene(map: map) else { return Report() }
        var points: [Vec2] = []
        let b = map.bounds
        if options.spacing > 0 {
            var y = (b.minY / options.spacing).rounded(.down) * options.spacing + options.spacing / 2
            while y < b.maxY {
                var x = (b.minX / options.spacing).rounded(.down) * options.spacing + options.spacing / 2
                while x < b.maxX { points.append(Vec2(x, y)); x += options.spacing }
                y += options.spacing
            }
        }
        if options.includeThings { points += map.things.map(\.point) }

        // Keep points inside sectors where a player fits.
        let located: [(Vec2, Int)] = points.compactMap { p in
            guard let s = map.sector(at: p), s < map.sectors.count else { return nil }
            let sec = map.sectors[s]
            return sec.ceilingHeight - sec.floorHeight >= 56 ? (p, s) : nil
        }
        let n = max(1, options.angles)
        // Per point: the view with the most visplanes, drawsegs and openings.
        var results = [(Sample, Sample, Sample)?](repeating: nil, count: located.count)
        results.withUnsafeMutableBufferPointer { out in
            let buffer = out
            let chunks = max(1, min(located.count, ProcessInfo.processInfo.activeProcessorCount * 4))
            parallelFor(chunks) { c in
                var r = Renderer(scene: scene, width: options.viewWidth, height: options.viewHeight)
                var i = c
                while i < located.count {
                    let (p, s) = located[i]
                    let sec = map.sectors[s]
                    let z = Double(min(sec.floorHeight + 41, sec.ceilingHeight - 4))
                    var best: (Sample, Sample, Sample)?
                    for k in 0..<n {
                        let deg = Double(k) * 360 / Double(n)
                        let c = r.render(x: p.x, y: p.y, z: z, angle: deg)
                        let v = Sample(point: p, angle: deg, sector: s, visplanes: c.visplanes, drawsegs: c.drawsegs, openings: c.openings)
                        guard var b = best else { best = (v, v, v); continue }
                        if (v.visplanes, v.drawsegs) > (b.0.visplanes, b.0.drawsegs) { b.0 = v }
                        if v.drawsegs > b.1.drawsegs { b.1 = v }
                        if v.openings > b.2.openings { b.2 = v }
                        best = b
                    }
                    buffer[i] = best
                    i += chunks
                }
            }
        }
        var report = Report()
        let found = results.compactMap { $0 }
        report.samples = found.map { b in
            var s = b.0
            s.drawsegs = b.1.drawsegs; s.openings = b.2.openings
            return s
        }
        report.viewsChecked = located.count * n
        report.worstVisplanes = found.map(\.0).max { ($0.visplanes, $0.drawsegs) < ($1.visplanes, $1.drawsegs) }
        report.worstDrawsegs = found.map(\.1).max { $0.drawsegs < $1.drawsegs }
        report.worstOpenings = found.map(\.2).max { $0.openings < $1.openings }
        return report
    }

    /// Counts for a single view, e.g. from the 3D preview's camera. `z` is eye height.
    public static func count(_ map: MapData, x: Double, y: Double, z: Double, angle: Double,
                             width: Int = 320, height: Int = 168) -> (visplanes: Int, drawsegs: Int, openings: Int)? {
        guard let scene = Scene(map: map) else { return nil }
        var r = Renderer(scene: scene, width: width, height: height)
        let c = r.render(x: x, y: y, z: z, angle: angle)
        return (c.visplanes, c.drawsegs, c.openings)
    }

    // MARK: - Scene (decoded node lumps)

    struct SceneSector {
        var floor: Double, ceiling: Double
        var floorPic: Int, ceilingPic: Int
        var light: Int
    }

    struct SceneSeg {
        var x1: Double, y1: Double, x2: Double, y2: Double
        var front: Int
        var back: Int          // -1 = one-sided
        var upper: Bool, lower: Bool, middle: Bool
    }

    struct SceneNode {
        var x: Double, y: Double, dx: Double, dy: Double
        /// top, bottom, left, right — for the right child, then the left.
        var box: (Double, Double, Double, Double, Double, Double, Double, Double)
        var right: UInt16, left: UInt16
    }

    struct Scene: @unchecked Sendable {
        var sectors: [SceneSector] = []
        var segs: [SceneSeg] = []
        var subsectors: [(count: Int, first: Int)] = []
        var nodes: [SceneNode] = []
        var skyPic = -1

        init?(map: MapData) {
            let compiled = map.compiled ?? NodeBuilder.build(map, reject: false)
            guard !compiled.segs.isEmpty, !compiled.subsectors.isEmpty else { return nil }

            var pics: [String: Int] = [:]
            func pic(_ s: String) -> Int {
                let k = s.uppercased()
                if let p = pics[k] { return p }
                pics[k] = pics.count; return pics.count - 1
            }
            skyPic = pic("F_SKY1")
            sectors = map.sectors.map {
                SceneSector(floor: Double($0.floorHeight), ceiling: Double($0.ceilingHeight),
                            floorPic: pic($0.floorTexture), ceilingPic: pic($0.ceilingTexture), light: $0.light)
            }

            var verts = map.vertices.map { Vec2($0.x.rounded(), $0.y.rounded()) }
            let ev = ByteReader(compiled.extraVertices)
            for i in 0..<(compiled.extraVertices.count / 4) {
                verts.append(Vec2(Double(ev.i16(at: i * 4)), Double(ev.i16(at: i * 4 + 2))))
            }

            let sr = ByteReader(compiled.segs)
            for i in 0..<(compiled.segs.count / 12) {
                let o = i * 12
                let v1 = Int(sr.u16(at: o)), v2 = Int(sr.u16(at: o + 2))
                let line = Int(sr.u16(at: o + 6)), side = Int(sr.i16(at: o + 8))
                guard v1 < verts.count, v2 < verts.count, line < map.linedefs.count else {
                    segs.append(SceneSeg(x1: 0, y1: 0, x2: 0, y2: 0, front: -1, back: -1, upper: false, lower: false, middle: false)); continue
                }
                let ld = map.linedefs[line]
                let fsd = side == 0 ? ld.front : ld.back
                let bsd = side == 0 ? ld.back : ld.front
                let fs = fsd.flatMap { $0 < map.sidedefs.count ? map.sidedefs[$0] : nil }
                let bsec = bsd.flatMap { $0 < map.sidedefs.count ? map.sidedefs[$0].sector : nil }
                let fsec = fs?.sector ?? -1
                let valid = fsec >= 0 && fsec < sectors.count
                let back = ld.flags.contains(.twoSided) ? (bsec.map { $0 < sectors.count ? $0 : -1 } ?? -1) : -1
                segs.append(SceneSeg(x1: verts[v1].x, y1: verts[v1].y, x2: verts[v2].x, y2: verts[v2].y,
                                     front: valid ? fsec : -1, back: back,
                                     upper: fs.map { $0.upper != "-" } ?? false,
                                     lower: fs.map { $0.lower != "-" } ?? false,
                                     middle: fs.map { $0.middle != "-" } ?? false))
            }

            let ssr = ByteReader(compiled.subsectors)
            for i in 0..<(compiled.subsectors.count / 4) {
                subsectors.append((Int(ssr.u16(at: i * 4)), Int(ssr.u16(at: i * 4 + 2))))
            }

            let nr = ByteReader(compiled.nodes)
            for i in 0..<(compiled.nodes.count / 28) {
                let o = i * 28
                func d(_ k: Int) -> Double { Double(nr.i16(at: o + k * 2)) }
                nodes.append(SceneNode(x: d(0), y: d(1), dx: d(2), dy: d(3),
                                       box: (d(4), d(5), d(6), d(7), d(8), d(9), d(10), d(11)),
                                       right: nr.u16(at: o + 24), left: nr.u16(at: o + 26)))
            }
        }
    }

    // MARK: - Renderer

    struct Counts { var visplanes = 0, drawsegs = 0, openings = 0 }

    struct Renderer {
        let scene: Scene
        let width: Int, height: Int
        let centerX: Double, centerY: Double, projection: Double
        /// Half the field of view as a BAM angle (vanilla's clipangle).
        let clipAngle: UInt32

        // View
        var vx = 0.0, vy = 0.0, vz = 0.0
        var vangle: UInt32 = 0
        var cosA = 1.0, sinA = 0.0

        // Per-frame state
        var solid: [(first: Int, last: Int)] = []
        var ceilingClip: [Int] = [], floorClip: [Int] = []
        var planeH: [Double] = [], planePic: [Int] = [], planeLight: [Int] = []
        var planeMin: [Int] = [], planeMax: [Int] = []
        var planeUsed: [Bool] = []          // width columns per plane, flattened
        var floorPlane = -1, ceilingPlane = -1
        var counts = Counts()
        var front = 0

        init(scene: Scene, width: Int, height: Int) {
            self.scene = scene
            self.width = width; self.height = height
            centerX = Double(width) / 2; centerY = Double(height) / 2
            projection = centerX                     // 90° field of view
            clipAngle = 0x2000_0000                  // ANG45
        }

        static func bam(_ radians: Double) -> UInt32 {
            var t = radians / (2 * .pi)
            t -= t.rounded(.down)
            return UInt32(truncatingIfNeeded: Int64((t * 4_294_967_296).rounded()) & 0xFFFF_FFFF)
        }

        @inline(__always) func pointToAngle(_ x: Double, _ y: Double) -> UInt32 {
            Self.bam(atan2(y - vy, x - vx))
        }

        /// vanilla viewangletox: screen column for a view-relative angle within ±clipAngle.
        @inline(__always) func angleToX(_ a: UInt32) -> Int {
            let rad = Double(Int32(bitPattern: a)) / 2_147_483_648 * .pi
            let x = Int((centerX - tan(rad) * projection).rounded(.up))
            return max(0, min(width, x))
        }

        mutating func render(x: Double, y: Double, z: Double, angle: Double) -> Counts {
            vx = x; vy = y; vz = z
            vangle = Self.bam(angle * .pi / 180)
            cosA = cos(angle * .pi / 180); sinA = sin(angle * .pi / 180)
            solid = [(Int.min / 2, -1), (width, Int.max / 2)]
            ceilingClip = Array(repeating: -1, count: width)
            floorClip = Array(repeating: height, count: width)
            planeH.removeAll(keepingCapacity: true); planePic.removeAll(keepingCapacity: true)
            planeLight.removeAll(keepingCapacity: true); planeMin.removeAll(keepingCapacity: true)
            planeMax.removeAll(keepingCapacity: true); planeUsed.removeAll(keepingCapacity: true)
            counts = Counts()
            if scene.nodes.isEmpty { subsector(0) } else { node(UInt16(scene.nodes.count - 1)) }
            counts.visplanes = planeH.count
            return counts
        }

        /// R_RenderBSPNode: near side first, far side only if its box can still be seen.
        mutating func node(_ n: UInt16) {
            if n & 0x8000 != 0 { subsector(Int(n & 0x7FFF)); return }
            guard Int(n) < scene.nodes.count else { return }
            let nd = scene.nodes[Int(n)]
            let side = pointOnSide(nd)
            node(side == 0 ? nd.right : nd.left)
            let b = side == 0
                ? (nd.box.4, nd.box.5, nd.box.6, nd.box.7)
                : (nd.box.0, nd.box.1, nd.box.2, nd.box.3)
            if checkBBox(top: b.0, bottom: b.1, left: b.2, right: b.3) { node(side == 0 ? nd.left : nd.right) }
        }

        func pointOnSide(_ nd: SceneNode) -> Int {
            if nd.dx == 0 { return vx <= nd.x ? (nd.dy > 0 ? 1 : 0) : (nd.dy < 0 ? 1 : 0) }
            if nd.dy == 0 { return vy <= nd.y ? (nd.dx < 0 ? 1 : 0) : (nd.dx > 0 ? 1 : 0) }
            let left = nd.dy * (vx - nd.x), right = (vy - nd.y) * nd.dx
            return right < left ? 0 : 1
        }

        static let checkCoord: [Int] = [3, 0, 2, 1, 3, 0, 2, 0, 3, 1, 2, 0, 0, 0, 0, 0,
                                        2, 0, 2, 1, 0, 0, 0, 0, 3, 1, 3, 0, 0, 0, 0, 0,
                                        2, 0, 3, 1, 2, 1, 3, 1, 2, 1, 3, 0]

        func checkBBox(top: Double, bottom: Double, left: Double, right: Double) -> Bool {
            let bx = vx <= left ? 0 : (vx < right ? 1 : 2)
            let by = vy >= top ? 0 : (vy > bottom ? 1 : 2)
            let pos = by * 4 + bx
            if pos == 5 { return true }
            // vanilla checkcoord: the two box corners that bound the box's silhouette.
            @inline(__always) func coord(_ i: Int) -> Double {
                switch Self.checkCoord[pos * 4 + i] { case 0: return top; case 1: return bottom; case 2: return left; default: return right }
            }
            var a1 = pointToAngle(coord(0), coord(1)) &- vangle
            var a2 = pointToAngle(coord(2), coord(3)) &- vangle
            let span = a1 &- a2
            if span >= 0x8000_0000 { return true }
            var t = a1 &+ clipAngle
            if t > 2 &* clipAngle { t = t &- 2 &* clipAngle; if t >= span { return false }; a1 = clipAngle }
            t = clipAngle &- a2
            if t > 2 &* clipAngle { t = t &- 2 &* clipAngle; if t >= span { return false }; a2 = 0 &- clipAngle }
            let sx1 = angleToX(a1)
            var sx2 = angleToX(a2)
            if sx1 == sx2 { return false }
            sx2 -= 1
            var i = 0
            while solid[i].last < sx2 { i += 1 }
            return !(sx1 >= solid[i].first && sx2 <= solid[i].last)
        }

        mutating func subsector(_ i: Int) {
            guard i < scene.subsectors.count else { return }
            let ss = scene.subsectors[i]
            guard ss.first < scene.segs.count else { return }
            front = scene.segs[ss.first].front
            guard front >= 0 else { return }
            let s = scene.sectors[front]
            floorPlane = s.floor < vz ? findPlane(s.floor, s.floorPic, s.light) : -1
            ceilingPlane = (s.ceiling > vz || s.ceilingPic == scene.skyPic) ? findPlane(s.ceiling, s.ceilingPic, s.light) : -1
            for k in ss.first..<min(ss.first + ss.count, scene.segs.count) { addLine(k) }
        }

        mutating func findPlane(_ h: Double, _ pic: Int, _ light: Int) -> Int {
            var h = h, light = light
            if pic == scene.skyPic { h = 0; light = 0 }
            for p in planeH.indices where planeH[p] == h && planePic[p] == pic && planeLight[p] == light { return p }
            return newPlane(h, pic, light, minX: width, maxX: -1)
        }

        mutating func newPlane(_ h: Double, _ pic: Int, _ light: Int, minX: Int, maxX: Int) -> Int {
            planeH.append(h); planePic.append(pic); planeLight.append(light)
            planeMin.append(minX); planeMax.append(maxX)
            planeUsed.append(contentsOf: repeatElement(false, count: width))
            return planeH.count - 1
        }

        /// R_CheckPlane: reuse the plane if the new columns don't overlap marked ones, else start a new one.
        mutating func checkPlane(_ p: Int, _ start: Int, _ stop: Int) -> Int {
            let intrl = max(start, planeMin[p]), intrh = min(stop, planeMax[p])
            let unionl = min(start, planeMin[p]), unionh = max(stop, planeMax[p])
            var x = intrl
            let base = p * width
            while x <= intrh, !planeUsed[base + x] { x += 1 }
            if x > intrh { planeMin[p] = unionl; planeMax[p] = unionh; return p }
            return newPlane(planeH[p], planePic[p], planeLight[p], minX: start, maxX: stop)
        }

        mutating func addLine(_ k: Int) {
            let seg = scene.segs[k]
            guard seg.front >= 0 else { return }
            var a1 = pointToAngle(seg.x1, seg.y1)
            var a2 = pointToAngle(seg.x2, seg.y2)
            let span = a1 &- a2
            if span >= 0x8000_0000 { return }
            a1 = a1 &- vangle; a2 = a2 &- vangle
            var t = a1 &+ clipAngle
            if t > 2 &* clipAngle { t = t &- 2 &* clipAngle; if t >= span { return }; a1 = clipAngle }
            t = clipAngle &- a2
            if t > 2 &* clipAngle { t = t &- 2 &* clipAngle; if t >= span { return }; a2 = 0 &- clipAngle }
            let x1 = angleToX(a1), x2 = angleToX(a2)
            if x1 == x2 { return }

            let fs = scene.sectors[seg.front]
            guard seg.back >= 0 else { clipSolid(k, x1, x2 - 1); return }
            let bs = scene.sectors[seg.back]
            if bs.ceiling <= fs.floor || bs.floor >= fs.ceiling { clipSolid(k, x1, x2 - 1); return }
            if bs.ceiling != fs.ceiling || bs.floor != fs.floor { clipPass(k, x1, x2 - 1); return }
            if bs.ceilingPic == fs.ceilingPic && bs.floorPic == fs.floorPic && bs.light == fs.light && !seg.middle { return }
            clipPass(k, x1, x2 - 1)
        }

        mutating func clipSolid(_ k: Int, _ first: Int, _ last: Int) {
            var i = 0
            while solid[i].last < first - 1 { i += 1 }
            if first < solid[i].first {
                if last < solid[i].first - 1 {
                    storeWall(k, first, last)
                    solid.insert((first, last), at: i)
                    return
                }
                storeWall(k, first, solid[i].first - 1)
                solid[i].first = first
            }
            if last <= solid[i].last { return }
            var next = i
            while last >= solid[next + 1].first - 1 {
                storeWall(k, solid[next].last + 1, solid[next + 1].first - 1)
                next += 1
                if last <= solid[next].last {
                    solid[i].last = solid[next].last
                    solid.removeSubrange((i + 1)...next)
                    return
                }
            }
            storeWall(k, solid[next].last + 1, last)
            solid[i].last = last
            if next > i { solid.removeSubrange((i + 1)...next) }
        }

        mutating func clipPass(_ k: Int, _ first: Int, _ last: Int) {
            var i = 0
            while solid[i].last < first - 1 { i += 1 }
            if first < solid[i].first {
                if last < solid[i].first - 1 { storeWall(k, first, last); return }
                storeWall(k, first, solid[i].first - 1)
            }
            if last <= solid[i].last { return }
            while last >= solid[i + 1].first - 1 {
                storeWall(k, solid[i].last + 1, solid[i + 1].first - 1)
                i += 1
                if last <= solid[i].last { return }
            }
            storeWall(k, solid[i].last + 1, last)
        }

        /// Pixels per map unit at screen column x for the seg's line.
        @inline(__always) func scale(_ seg: SceneSeg, _ x: Int) -> Double {
            // Ray through the column's left edge, in world space.
            let k = (centerX - Double(x)) / projection
            let dx = cosA - sinA * k, dy = sinA + cosA * k
            let ex = seg.x2 - seg.x1, ey = seg.y2 - seg.y1
            let denom = dx * ey - dy * ex
            var depth = 1e9
            if abs(denom) > 1e-12 {
                depth = ((seg.x1 - vx) * ey - (seg.y1 - vy) * ex) / denom
            }
            return max(1.0 / 256, min(64, projection / max(depth, 1e-6)))
        }

        mutating func storeWall(_ k: Int, _ start: Int, _ stop: Int) {
            guard start <= stop else { return }
            counts.drawsegs += 1
            let seg = scene.segs[k]
            let fs = scene.sectors[seg.front]
            var worldTop = fs.ceiling - vz
            let worldBottom = fs.floor - vz
            var markFloor = true, markCeiling = true
            var top = false, bottom = false, oneSided = true
            var worldHigh = 0.0, worldLow = 0.0
            var silTop = false, silBottom = false, clipsTop = false, clipsBottom = false

            if seg.back >= 0 {
                oneSided = false
                let bs = scene.sectors[seg.back]
                worldHigh = bs.ceiling - vz
                worldLow = bs.floor - vz
                if fs.ceilingPic == scene.skyPic && bs.ceilingPic == scene.skyPic { worldTop = worldHigh }
                markFloor = worldLow != worldBottom || bs.floorPic != fs.floorPic || bs.light != fs.light
                markCeiling = worldHigh != worldTop || bs.ceilingPic != fs.ceilingPic || bs.light != fs.light
                if bs.ceiling <= fs.floor || bs.floor >= fs.ceiling { markFloor = true; markCeiling = true }
                top = worldHigh < worldTop && seg.upper
                bottom = worldLow > worldBottom && seg.lower
                silBottom = fs.floor > bs.floor || bs.floor > vz
                silTop = fs.ceiling < bs.ceiling || bs.ceiling < vz
                clipsBottom = bs.ceiling <= fs.floor
                clipsTop = bs.floor >= fs.ceiling
            }
            let masked = !oneSided && seg.middle
            if fs.floor >= vz { markFloor = false }
            if fs.ceiling <= vz && fs.ceilingPic != scene.skyPic { markCeiling = false }
            if markCeiling, ceilingPlane >= 0 { ceilingPlane = checkPlane(ceilingPlane, start, stop) } else { markCeiling = false }
            if markFloor, floorPlane >= 0 { floorPlane = checkPlane(floorPlane, start, stop) } else { markFloor = false }

            let cw = ceilingPlane * width, fw = floorPlane * width
            for x in start...stop {
                let sc = scale(seg, x)
                var yl = Int((centerY - worldTop * sc).rounded(.up))
                if yl < ceilingClip[x] + 1 { yl = ceilingClip[x] + 1 }
                if markCeiling {
                    let t = ceilingClip[x] + 1
                    var b = yl - 1
                    if b >= floorClip[x] { b = floorClip[x] - 1 }
                    if t <= b { planeUsed[cw + x] = true }
                }
                var yh = Int((centerY - worldBottom * sc).rounded(.down))
                if yh >= floorClip[x] { yh = floorClip[x] - 1 }
                if markFloor {
                    var t = yh + 1
                    let b = floorClip[x] - 1
                    if t <= ceilingClip[x] { t = ceilingClip[x] + 1 }
                    if t <= b { planeUsed[fw + x] = true }
                }
                if oneSided {
                    ceilingClip[x] = height; floorClip[x] = -1
                    continue
                }
                if top {
                    var mid = Int((centerY - worldHigh * sc).rounded(.down))
                    if mid >= floorClip[x] { mid = floorClip[x] - 1 }
                    ceilingClip[x] = mid >= yl ? mid : yl - 1
                } else if markCeiling {
                    ceilingClip[x] = yl - 1
                }
                if bottom {
                    var mid = Int((centerY - worldLow * sc).rounded(.up))
                    if mid <= ceilingClip[x] { mid = ceilingClip[x] + 1 }
                    floorClip[x] = mid <= yh ? mid : yh + 1
                } else if markFloor {
                    floorClip[x] = yh + 1
                }
            }

            // Openings: clip columns saved for sprites and masked middles.
            let n = stop - start + 1
            if masked { counts.openings += n }
            if (silTop || masked) && !clipsTop { counts.openings += n }
            if (silBottom || masked) && !clipsBottom { counts.openings += n }
        }
    }
}

/// Runs `body` for 0..<n: in parallel on platforms with threads, in turn on WebAssembly (WASI),
/// which has no Dispatch.
private func parallelFor(_ n: Int, _ body: (Int) -> Void) {
#if os(WASI)
    for i in 0..<n { body(i) }
#else
    DispatchQueue.concurrentPerform(iterations: n, execute: body)
#endif
}
