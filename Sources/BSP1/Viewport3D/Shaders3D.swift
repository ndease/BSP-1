import Foundation

/// Metal shader source, compiled at runtime (no offline `metal` compiler is required).
///
/// Textures are uploaded as palette indices (R) + coverage (G). The fragment shader resolves the
/// final colour through a 256×34 COLORMAP texture, reproducing Doom's light banding exactly.
enum Shaders3D {
    static let source = """
    #include <metal_stdlib>
    using namespace metal;

    struct V3 { float x, y, z, u, v, light, surface; };

    struct Uniforms {
        float4x4 viewProj;
        float4 camPos;   // xyz = camera, w = unused
        float4 params;   // x = visibility, y = sky texture height, z = fullbright, w = U scroll
        float4 skyTop;   // average colour of the sky's top rows, used above the texture
        float4 hover;    // x = hovered surface id (0 = none), y = glow amount, z = flag table size
        float4 hoverTint;
        float4 selTint;  // rgb = selection colour, w = fill amount
        float4 line;     // xy = drawable half-size in pixels, z = outline half-width in pixels
    };

    struct VOut {
        float4 pos [[position]];
        float2 uv;
        float light;
        float3 world;
        float dist;
        float surface [[flat]];
    };

    vertex VOut v3main(uint vid [[vertex_id]],
                       const device V3 *verts [[buffer(0)]],
                       constant Uniforms &u [[buffer(1)]]) {
        V3 v = verts[vid];
        VOut o;
        float4 w = float4(v.x, v.y, v.z, 1.0);
        o.pos = u.viewProj * w;
        o.uv = float2(v.u + u.params.w, v.v);
        o.light = v.light;
        o.world = w.xyz;
        o.dist = o.pos.w;
        o.surface = v.surface;
        return o;
    }

    fragment float4 f3main(VOut in [[stage_in]],
                           texture2d<float> tex [[texture(0)]],
                           texture2d<float> cmap [[texture(1)]],
                           sampler wallSampler [[sampler(0)]],
                           sampler skySampler [[sampler(1)]],
                           constant Uniforms &u [[buffer(1)]],
                           const device uchar *flags [[buffer(2)]]) {
        if (in.light < 0.0) {
            // Sky: cylindrical projection, 4 repeats over 360°, horizon near texture row 100.
            float3 d = in.world - u.camPos.xyz;
            float ang = atan2(d.y, d.x);
            float horiz = max(length(d.xy), 0.001);
            float t = clamp(d.z / horiz, -1.5, 3.0);
            float su = -ang / (2.0 * M_PI_F) * 4.0;
            float row = 100.0 - 160.0 * t;
            float sv = row / u.params.y;
            float4 s = tex.sample(skySampler, float2(su, sv));
            uint sidx = uint(s.r * 255.0 + 0.5);
            float4 c = cmap.read(uint2(sidx, 0));
            // Fade into a solid colour above the texture instead of stretching row 0.
            float fade = smoothstep(20.0, -36.0, row);
            float3 rgb = mix(c.rgb, u.skyTop.rgb, fade);
            // Below the texture (only visible when flying outside the map) fade to the backdrop.
            float below = smoothstep(u.params.y - 24.0, u.params.y + 48.0, row);
            return float4(mix(rgb, float3(14.0, 14.0, 15.0) / 255.0, below), 1.0);
        }
        float4 t = tex.sample(wallSampler, in.uv);
        if (t.g < 0.5) discard_fragment();
        uint idx = uint(t.r * 255.0 + 0.5);
        float4 c;
        if (u.params.z > 0.5) {
            c = cmap.read(uint2(idx, 0));
        } else {
            // Doom lighting equation (as used by GZDoom's software light mode).
            float L = in.light * 255.0;
            float z = max(in.dist, 1.0);
            float vis = min(u.params.x / z, 24.0 / 32.0);
            float shade = 2.0 - (L + 12.0) / 128.0;
            float ls = clamp(shade - vis, 0.0, 31.0 / 32.0);
            uint row = min(uint(ls * 32.0), 31u);
            c = cmap.read(uint2(idx, row));
        }
        // Selected surfaces: a steady wash toward the selection colour (outlines are drawn after).
        uint sid = uint(in.surface + 0.5);
        if (sid > 0 && sid < uint(u.hover.z) && flags[sid] != 0) {
            c.rgb = mix(c.rgb, u.selTint.rgb, u.selTint.w);
        }
        // Hovered surface: a faint wash toward the tint, so the texture stays readable.
        if (u.hover.x > 0.5 && abs(in.surface - u.hover.x) < 0.5) {
            c.rgb = mix(c.rgb, u.hoverTint.rgb, u.hover.y);
        }
        return c;
    }

    // Selection outlines: each edge is a screen-space quad of constant pixel width. Endpoints are
    // pulled slightly toward the camera so the edge wins the depth test against its own surface,
    // while nearer walls still hide it.
    struct Edge { float ax, ay, az, bx, by, bz, side, end; };
    struct LOut { float4 pos [[position]]; };

    vertex LOut v3line(uint vid [[vertex_id]],
                       const device Edge *edges [[buffer(0)]],
                       constant Uniforms &u [[buffer(1)]]) {
        Edge e = edges[vid];
        float3 cam = u.camPos.xyz;
        float3 a = cam + (float3(e.ax, e.ay, e.az) - cam) * 0.994;
        float3 b = cam + (float3(e.bx, e.by, e.bz) - cam) * 0.994;
        float4 pa = u.viewProj * float4(a, 1.0);
        float4 pb = u.viewProj * float4(b, 1.0);
        LOut o;
        const float nearW = 4.5;   // just past the camera's near plane (4)
        if (pa.w < nearW && pb.w < nearW) { o.pos = float4(0.0, 0.0, 2.0, 1.0); return o; }
        if (pa.w < nearW) pa = mix(pa, pb, (nearW - pa.w) / (pb.w - pa.w));
        if (pb.w < nearW) pb = mix(pb, pa, (nearW - pb.w) / (pa.w - pb.w));
        float2 sa = pa.xy / pa.w * u.line.xy, sb = pb.xy / pb.w * u.line.xy;
        float2 d = sb - sa;
        float len = length(d);
        float2 dir = len > 1e-4 ? d / len : float2(1.0, 0.0);
        float2 n = float2(-dir.y, dir.x);
        bool atB = e.end > 0.5;
        float4 p = atB ? pb : pa;
        // Widen sideways and extend past each end by half the width so corners meet cleanly.
        float2 off = (n * e.side + dir * (atB ? 1.0 : -1.0)) * u.line.z / u.line.xy;
        p.xy += off * p.w;
        o.pos = p;
        return o;
    }

    fragment float4 f3line(constant Uniforms &u [[buffer(1)]]) {
        return float4(u.selTint.rgb, 0.9);
    }
    """
}
