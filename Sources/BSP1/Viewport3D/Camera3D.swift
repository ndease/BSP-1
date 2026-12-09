import Foundation
import simd
import BSPCore

/// First-person camera in Doom world space (x east, y north, z up). Angles in degrees.
struct Camera3D {
    var position = SIMD3<Double>(0, 0, 41)
    /// Doom convention: 0 = east, counter-clockwise.
    var yaw: Double = 90
    var pitch: Double = 0
    var verticalFOV: Double = 74
    var walkMode = true

    static let eyeHeight = 41.0

    var forward: SIMD3<Double> {
        let y = yaw * .pi / 180, p = pitch * .pi / 180
        return SIMD3(cos(y) * cos(p), sin(y) * cos(p), sin(p))
    }

    var flatForward: SIMD3<Double> {
        let y = yaw * .pi / 180
        return SIMD3(cos(y), sin(y), 0)
    }

    var right: SIMD3<Double> {
        let y = yaw * .pi / 180
        return SIMD3(sin(y), -cos(y), 0)
    }

    func viewProjection(aspect: Double, near: Double = 4, far: Double = 32768) -> simd_float4x4 {
        let f = forward
        let r = right
        let u = simd_cross(r, f)
        let e = position
        // View matrix (camera looks down −Z).
        let view = simd_double4x4(rows: [
            SIMD4(r.x, r.y, r.z, -simd_dot(r, e)),
            SIMD4(u.x, u.y, u.z, -simd_dot(u, e)),
            SIMD4(-f.x, -f.y, -f.z, simd_dot(f, e)),
            SIMD4(0, 0, 0, 1),
        ])
        let ys = 1 / tan(verticalFOV * .pi / 360)
        let xs = ys / aspect
        let proj = simd_double4x4(rows: [
            SIMD4(xs, 0, 0, 0),
            SIMD4(0, ys, 0, 0),
            SIMD4(0, 0, far / (near - far), near * far / (near - far)),
            SIMD4(0, 0, -1, 0),
        ])
        let m = proj * view
        return simd_float4x4(
            SIMD4<Float>(m.columns.0), SIMD4<Float>(m.columns.1),
            SIMD4<Float>(m.columns.2), SIMD4<Float>(m.columns.3))
    }
}
