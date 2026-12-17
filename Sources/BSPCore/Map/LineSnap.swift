import Foundation

extension MapData {
    /// Where a point near linedef `l` snaps onto it: the place the line crosses a grid line
    /// nearest the pointer (when `grid` is given and one is within a grid step), else the foot of
    /// the perpendicular. The result has whole-number coordinates and lies within 0.5 units of
    /// the line, so drawing there splits the line rather than leaving a vertex beside it.
    public func snapPoint(onLinedef l: Int, near p: Vec2, grid: Double?) -> Vec2 {
        let a = start(of: l), b = end(of: l)
        let d = b - a
        let foot = a + d * max(0, min(1, Geo.projection(p, a: a, b: b)))
        var target = foot
        if let g = grid, g > 0 {
            var best: Vec2?
            var bestD = g
            func consider(_ t: Double) {
                guard t >= 0, t <= 1 else { return }
                let c = a + d * t
                let dist = c.distance(to: foot)
                if dist < bestD { bestD = dist; best = c }
            }
            if d.x != 0 {
                let k = (foot.x / g).rounded(.down)
                for x in [k * g, (k + 1) * g] { consider((x - a.x) / d.x) }
            }
            if d.y != 0 {
                let k = (foot.y / g).rounded(.down)
                for y in [k * g, (k + 1) * g] { consider((y - a.y) / d.y) }
            }
            if let best { target = best }
        }
        return Self.latticePoint(onSegment: a, b, near: target)
    }

    /// The whole-number point on segment a→b (with whole-number ends) closest to `p` along it:
    /// step along the line's longer axis and round the other, which is never more than 0.5
    /// units off a line that isn't axis-aligned at a half unit.
    static func latticePoint(onSegment a: Vec2, _ b: Vec2, near p: Vec2) -> Vec2 {
        let d = b - a
        if d.x == 0 && d.y == 0 { return a }
        if abs(d.x) >= abs(d.y) {
            let x = min(max(p.x.rounded(), min(a.x, b.x)), max(a.x, b.x))
            return Vec2(x, (a.y + (x - a.x) * d.y / d.x).rounded())
        } else {
            let y = min(max(p.y.rounded(), min(a.y, b.y)), max(a.y, b.y))
            return Vec2((a.x + (y - a.y) * d.x / d.y).rounded(), y)
        }
    }
}
