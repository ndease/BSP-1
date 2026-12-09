import Foundation
import Metal
import MetalKit
import simd
import CoreGraphics
import QuartzCore
import BSPCore

private struct Uniforms3D {
    var viewProj: simd_float4x4
    var camPos: SIMD4<Float>
    var params: SIMD4<Float>
    var skyTop: SIMD4<Float>
    var hover: SIMD4<Float> = .zero
    var hoverTint: SIMD4<Float> = .zero
    var selTint: SIMD4<Float> = .zero
    var line: SIMD4<Float> = .zero
}

/// Metal renderer for the 3D preview. Owns GPU resources; geometry is rebuilt when the map changes.
final class Renderer3D: NSObject, MTKViewDelegate {
    let device: MTLDevice
    private let queue: MTLCommandQueue
    private let pipeline: MTLRenderPipelineState
    private let linePipeline: MTLRenderPipelineState
    private let lineDepthState: MTLDepthStencilState
    private let depthState: MTLDepthStencilState
    private let skyDepthState: MTLDepthStencilState
    private let wallSampler: MTLSamplerState
    private let skySampler: MTLSamplerState

    private(set) var map: MapData
    /// Bumped whenever `map` changes, so dependants (collision) know to rebuild.
    private(set) var mapGeneration = 0
    private(set) var resources: ResourceManager
    var camera = Camera3D()
    /// Surface under the pointer, washed faintly toward `hoverTint` (skipped when selected).
    var hoverSurface: SurfaceRef?
    var hoverTint = SIMD3<Float>(1, 1, 1)
    /// Selected surfaces: tinted toward `selectionTint` and outlined (depth-tested, so walls in
    /// front hide the outline).
    var selection: Set<SurfaceRef> = [] {
        didSet { if selection != oldValue { rebuildSelection() } }
    }
    var selectionTint = SIMD3<Float>(1, 0.42, 0.2)
    /// Outline width in points; multiplied by `pixelScale` (the window's backing scale).
    var outlineWidth: Float = 1.5
    var pixelScale: Float = 1
    private var flagBuffer: MTLBuffer?
    private var flagCount = 0
    private var edgeBuffer: MTLBuffer?
    private var edgeVertexCount = 0

    private var sceneBuffer: MTLBuffer?
    private var batches: [Draw3DBatch] = []
    private var sprites: [Sprite3DInstance] = []
    private var textures: [String: MTLTexture] = [:]
    private var colormap: MTLTexture!
    private var missingTexture: MTLTexture!
    private var skyHeight: Float = 128
    private var skyTop = SIMD4<Float>(0.5, 0.5, 0.5, 1)
    private var skyKey = "K:SKY1"
    private var animations: TextureAnimations
    private let startTime = CACurrentMediaTime()
    /// Animate flats, walls and scrolling lines (35 tics a second, like the game).
    var animate = true
    /// Ignore light levels and distance shading.
    var fullbright = false

    /// Called once per frame before drawing, with the frame delta in seconds.
    var onFrame: ((Double) -> Void)?
    private var lastTime: CFTimeInterval = 0
    /// When the display link drives drawing: the time this frame will be shown. Using it instead
    /// of "now" keeps movement steady even when a frame is handled a little late.
    var frameTimestamp: CFTimeInterval?
    private(set) var fps: Double = 0
    static let clearColor = MTLClearColor(red: 14 / 255, green: 14 / 255, blue: 15 / 255, alpha: 1)
    static let colorFormat: MTLPixelFormat = .bgra8Unorm
    static let depthFormat: MTLPixelFormat = .depth32Float

    init?(device: MTLDevice? = MTLCreateSystemDefaultDevice(), map: MapData, resources: ResourceManager) {
        guard let device, let queue = device.makeCommandQueue() else { return nil }
        self.device = device
        self.queue = queue
        self.map = map
        self.resources = resources
        self.animations = TextureAnimations(resources: resources)

        do {
            let lib = try device.makeLibrary(source: Shaders3D.source, options: nil)
            let desc = MTLRenderPipelineDescriptor()
            desc.vertexFunction = lib.makeFunction(name: "v3main")
            desc.fragmentFunction = lib.makeFunction(name: "f3main")
            desc.colorAttachments[0].pixelFormat = Self.colorFormat
            desc.depthAttachmentPixelFormat = Self.depthFormat
            pipeline = try device.makeRenderPipelineState(descriptor: desc)
            desc.vertexFunction = lib.makeFunction(name: "v3line")
            desc.fragmentFunction = lib.makeFunction(name: "f3line")
            let ca = desc.colorAttachments[0]!
            ca.isBlendingEnabled = true
            ca.sourceRGBBlendFactor = .sourceAlpha
            ca.destinationRGBBlendFactor = .oneMinusSourceAlpha
            ca.sourceAlphaBlendFactor = .one
            ca.destinationAlphaBlendFactor = .oneMinusSourceAlpha
            linePipeline = try device.makeRenderPipelineState(descriptor: desc)
        } catch {
            NSLog("BSP-1 3D: shader compile failed: \(error)")
            return nil
        }
        let ds = MTLDepthStencilDescriptor()
        ds.depthCompareFunction = .less
        ds.isDepthWriteEnabled = true
        depthState = device.makeDepthStencilState(descriptor: ds)!
        ds.isDepthWriteEnabled = false
        ds.depthCompareFunction = .always
        skyDepthState = device.makeDepthStencilState(descriptor: ds)!
        ds.depthCompareFunction = .lessEqual
        lineDepthState = device.makeDepthStencilState(descriptor: ds)!

        let sd = MTLSamplerDescriptor()
        sd.minFilter = .nearest; sd.magFilter = .nearest
        sd.sAddressMode = .repeat; sd.tAddressMode = .repeat
        wallSampler = device.makeSamplerState(descriptor: sd)!
        sd.tAddressMode = .clampToEdge
        skySampler = device.makeSamplerState(descriptor: sd)!
        super.init()
        buildStaticTextures()
        rebuildGeometry()
    }

    // MARK: Updates

    func update(map newMap: MapData, resources newResources: ResourceManager) {
        let resourcesChanged = newResources !== resources
        if resourcesChanged {
            resources = newResources
            animations = TextureAnimations(resources: newResources)
            textures.removeAll()
            buildStaticTextures()
        }
        if resourcesChanged || newMap != map {
            map = newMap
            mapGeneration &+= 1
            rebuildGeometry()
        }
    }

    private func rebuildGeometry() {
        let mesh = SceneBuilder3D.build(map: map, resources: resources)
        batches = mesh.batches
        if mesh.vertices.isEmpty {
            sceneBuffer = nil
        } else {
            sceneBuffer = mesh.vertices.withUnsafeBytes {
                device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared)
            }
        }
        sprites = SceneBuilder3D.sprites(map: map, resources: resources)
        rebuildSelection()
        let skyName = SceneBuilder3D.skyTextureName(for: map.name)
        skyKey = "K:" + skyName
        if let sky = resources.texture(skyName) {
            skyHeight = Float(sky.height)
            var acc = SIMD3<Float>(0, 0, 0), n: Float = 0
            for y in 0..<min(6, sky.height) {
                for x in 0..<sky.width where sky.indices[y * sky.width + x] >= 0 {
                    let o = (y * sky.width + x) * 4
                    acc += SIMD3(Float(sky.rgba[o]), Float(sky.rgba[o + 1]), Float(sky.rgba[o + 2])) / 255
                    n += 1
                }
            }
            if n > 0 { let a = acc / n; skyTop = SIMD4(a.x, a.y, a.z, 1) }
        } else {
            skyHeight = 128
        }
    }

    // MARK: Textures

    private func buildStaticTextures() {
        // COLORMAP → 256×34 RGBA lookup (row = light level, column = palette index).
        let pal = resources.palette
        var rgba = [UInt8](repeating: 255, count: 256 * 34 * 4)
        let cm = [UInt8](resources.colormap)
        for row in 0..<34 {
            for i in 0..<256 {
                var idx = i
                if cm.count >= (row + 1) * 256 {
                    idx = Int(cm[row * 256 + i])
                }
                var c = pal.isEmpty ? (UInt8(i), UInt8(i), UInt8(i)) : pal[idx]
                if cm.count < (row + 1) * 256 {
                    // Synthesize a light ramp when the WAD has no COLORMAP.
                    let k = row < 32 ? 1 - Double(row) / 32 : (row == 32 ? 1 : 0)
                    c = (UInt8(Double(c.0) * k), UInt8(Double(c.1) * k), UInt8(Double(c.2) * k))
                }
                let o = (row * 256 + i) * 4
                rgba[o] = c.0; rgba[o + 1] = c.1; rgba[o + 2] = c.2; rgba[o + 3] = 255
            }
        }
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: 256, height: 34, mipmapped: false)
        d.usage = .shaderRead
        colormap = device.makeTexture(descriptor: d)!
        colormap.replace(region: MTLRegionMake2D(0, 0, 256, 34), mipmapLevel: 0, withBytes: rgba, bytesPerRow: 256 * 4)

        // Checkerboard for missing textures (two contrasting palette entries).
        var check = [UInt8](repeating: 0, count: 64 * 64 * 2)
        let dark = nearestIndex(r: 30, g: 30, b: 30), hot = nearestIndex(r: 255, g: 90, b: 31)
        for y in 0..<64 {
            for x in 0..<64 {
                let o = (y * 64 + x) * 2
                check[o] = ((x / 16) + (y / 16)) % 2 == 0 ? dark : hot
                check[o + 1] = 255
            }
        }
        missingTexture = makeIndexTexture(width: 64, height: 64, bytes: check)
    }

    private func nearestIndex(r: Int, g: Int, b: Int) -> UInt8 {
        var best = 0, bestD = Int.max
        for (i, c) in resources.palette.enumerated() {
            let d = (Int(c.0) - r) * (Int(c.0) - r) + (Int(c.1) - g) * (Int(c.1) - g) + (Int(c.2) - b) * (Int(c.2) - b)
            if d < bestD { bestD = d; best = i }
        }
        return UInt8(best)
    }

    private func makeIndexTexture(width: Int, height: Int, bytes: [UInt8]) -> MTLTexture? {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rg8Unorm, width: width, height: height, mipmapped: false)
        d.usage = .shaderRead
        guard let t = device.makeTexture(descriptor: d) else { return nil }
        t.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0, withBytes: bytes, bytesPerRow: width * 2)
        return t
    }

    private func texture(for key: String) -> MTLTexture {
        if let t = textures[key] { return t }
        let name = String(key.dropFirst(2))
        let pic: BSPCore.Picture?
        switch key.prefix(2) {
        case "T:", "K:": pic = resources.texture(name)
        case "F:": pic = resources.flat(name) ?? resources.texture(name)
        case "S:": pic = resources.sprite(name)
        default: pic = nil
        }
        var result: MTLTexture = missingTexture
        if let pic, pic.width > 0, pic.height > 0 {
            var bytes = [UInt8](repeating: 0, count: pic.width * pic.height * 2)
            for i in 0..<(pic.width * pic.height) {
                let idx = pic.indices[i]
                if idx >= 0 { bytes[i * 2] = UInt8(idx); bytes[i * 2 + 1] = 255 }
            }
            if let t = makeIndexTexture(width: pic.width, height: pic.height, bytes: bytes) { result = t }
        }
        textures[key] = result
        return result
    }

    /// Refreshes the per-surface selected flags and the outline edges (on selection or map change).
    private func rebuildSelection() {
        let n = SceneBuilder3D.surfaceCount(map)
        var flags = [UInt8](repeating: 0, count: max(n, 1))
        struct Key: Hashable { var a: SIMD3<Float>, b: SIMD3<Float> }
        var seen = Set<Key>()
        var verts: [Float] = []
        for s in selection {
            let id = Int(SceneBuilder3D.surfaceID(s, sectorCount: map.sectors.count))
            if id > 0 && id < n { flags[id] = 1 }
            for loop in map.outline(of: s) where loop.count >= 2 {
                for i in loop.indices {
                    let p = loop[i], q = loop[(i + 1) % loop.count]
                    let a = SIMD3<Float>(Float(p.0), Float(p.1), Float(p.2)), b = SIMD3<Float>(Float(q.0), Float(q.1), Float(q.2))
                    // Shared edges between selected neighbours are drawn once.
                    guard a != b, seen.insert(Key(a: a, b: b)).inserted, seen.insert(Key(a: b, b: a)).inserted else { continue }
                    for (end, side) in [(0, -1), (0, 1), (1, 1), (0, -1), (1, 1), (1, -1)] as [(Float, Float)] {
                        verts += [a.x, a.y, a.z, b.x, b.y, b.z, side, end]
                    }
                }
            }
        }
        flagCount = n
        flagBuffer = flags.withUnsafeBytes { device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared) }
        edgeVertexCount = verts.count / 8
        edgeBuffer = verts.isEmpty ? nil : verts.withUnsafeBytes {
            device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared)
        }
    }

    // MARK: Drawing

    func encode(_ enc: MTLRenderCommandEncoder, size: CGSize) {
        enc.setRenderPipelineState(pipeline)
        enc.setDepthStencilState(depthState)
        enc.setFrontFacing(.clockwise)
        enc.setCullMode(.back)
        let aspect = Double(max(size.width, 1) / max(size.height, 1))
        let pos = camera.position
        // Visibility tuned so the diminishing matches vanilla at ~1080p.
        var u = Uniforms3D(viewProj: camera.viewProjection(aspect: aspect),
                           camPos: SIMD4(Float(pos.x), Float(pos.y), Float(pos.z), 0),
                           params: SIMD4(160, skyHeight, fullbright ? 1 : 0, 0),
                           skyTop: skyTop)
        if let h = hoverSurface {
            // A slow, shallow breathe (12–18%) so it reads as "pointed at" without hiding the texture.
            let t = Float(CACurrentMediaTime() - startTime)
            u.hover = SIMD4(SceneBuilder3D.surfaceID(h, sectorCount: map.sectors.count), 0.15 + 0.03 * sin(t * 4), 0, 0)
            u.hoverTint = SIMD4(hoverTint, 1)
        }
        u.hover.z = Float(flagCount)
        u.selTint = SIMD4(selectionTint, 0.16)
        u.line = SIMD4(Float(size.width) / 2, Float(size.height) / 2, outlineWidth * pixelScale / 2, 0)
        enc.setVertexBytes(&u, length: MemoryLayout<Uniforms3D>.stride, index: 1)
        enc.setFragmentBytes(&u, length: MemoryLayout<Uniforms3D>.stride, index: 1)
        enc.setFragmentTexture(colormap, index: 1)
        if let flagBuffer { enc.setFragmentBuffer(flagBuffer, offset: 0, index: 2) }
        enc.setFragmentSamplerState(wallSampler, index: 0)
        enc.setFragmentSamplerState(skySampler, index: 1)

        // Sky backdrop: a camera-centred box drawn first without depth writes, so any gap
        // (e.g. upper walls skipped between two sky ceilings) shows sky like vanilla.
        if map.sectors.contains(where: { SceneBuilder3D.isSky($0.ceilingTexture) }) {
            let box = skyBox(around: pos)
            enc.setDepthStencilState(skyDepthState)
            enc.setCullMode(.none)
            box.withUnsafeBytes { enc.setVertexBytes($0.baseAddress!, length: $0.count, index: 0) }
            enc.setFragmentTexture(texture(for: skyKey), index: 0)
            enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: box.count)
            enc.setDepthStencilState(depthState)
            enc.setCullMode(.back)
        }

        if let buf = sceneBuffer {
            enc.setVertexBuffer(buf, offset: 0, index: 0)
            let tic = animate ? Int((CACurrentMediaTime() - startTime) * 35) : 0
            for b in batches {
                var key = b.key
                let scroll = key.hasSuffix(SceneBuilder3D.scrollSuffix)
                if scroll { key.removeLast(SceneBuilder3D.scrollSuffix.count) }
                let prefix = key.prefix(2)
                if prefix == "T:" || prefix == "F:" {
                    let name = String(key.dropFirst(2))
                    key = String(prefix) + animations.frame(of: name, flat: prefix == "F:", tic: tic)
                }
                let tex = texture(for: key)
                if scroll {
                    // Special 48 moves the texture one unit left per tic.
                    var su = u
                    su.params.w = Float(tic % tex.width) / Float(tex.width)
                    enc.setVertexBytes(&su, length: MemoryLayout<Uniforms3D>.stride, index: 1)
                }
                enc.setFragmentTexture(tex, index: 0)
                enc.drawPrimitives(type: .triangle, vertexStart: b.start, vertexCount: b.count)
                if scroll { enc.setVertexBytes(&u, length: MemoryLayout<Uniforms3D>.stride, index: 1) }
            }
        }

        // Sprites: rebuilt each frame to face the camera.
        let spriteMesh = SceneBuilder3D.billboards(sprites, camera: camera)
        if !spriteMesh.vertices.isEmpty {
            enc.setCullMode(.none)
            let bytes = spriteMesh.vertices.count * MemoryLayout<Vertex3D>.stride
            let buf: MTLBuffer? = bytes <= 4096
                ? nil
                : spriteMesh.vertices.withUnsafeBytes { device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared) }
            if let buf {
                enc.setVertexBuffer(buf, offset: 0, index: 0)
            } else {
                spriteMesh.vertices.withUnsafeBytes { enc.setVertexBytes($0.baseAddress!, length: $0.count, index: 0) }
            }
            for b in spriteMesh.batches {
                enc.setFragmentTexture(texture(for: b.key), index: 0)
                enc.drawPrimitives(type: .triangle, vertexStart: b.start, vertexCount: b.count)
            }
        }

        // Selection outlines last, so sprites and nearer walls can hide them.
        if let edgeBuffer, edgeVertexCount > 0 {
            enc.setRenderPipelineState(linePipeline)
            enc.setDepthStencilState(lineDepthState)
            enc.setCullMode(.none)
            enc.setVertexBuffer(edgeBuffer, offset: 0, index: 0)
            enc.setVertexBytes(&u, length: MemoryLayout<Uniforms3D>.stride, index: 1)
            enc.setFragmentBytes(&u, length: MemoryLayout<Uniforms3D>.stride, index: 1)
            enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: edgeVertexCount)
        }
    }

    private func skyBox(around c: SIMD3<Double>) -> [Vertex3D] {
        let r: Float = 2048
        let x = Float(c.x), y = Float(c.y), z = Float(c.z)
        let p = [SIMD3<Float>(-1, -1, -1), SIMD3(1, -1, -1), SIMD3(1, 1, -1), SIMD3(-1, 1, -1),
                 SIMD3(-1, -1, 1), SIMD3(1, -1, 1), SIMD3(1, 1, 1), SIMD3(-1, 1, 1)]
        let faces = [[0, 1, 2, 3], [4, 5, 6, 7], [0, 1, 5, 4], [1, 2, 6, 5], [2, 3, 7, 6], [3, 0, 4, 7]]
        var out: [Vertex3D] = []
        for f in faces {
            for i in [0, 1, 2, 0, 2, 3] {
                let v = p[f[i]] * r
                out.append(Vertex3D(x: x + v.x, y: y + v.y, z: z + v.z, u: 0, v: 0, light: -1))
            }
        }
        return out
    }

    // MARK: MTKViewDelegate

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        let now = frameTimestamp ?? CACurrentMediaTime()
        let dt = lastTime == 0 ? 1.0 / 60 : min(0.1, max(1.0 / 1000, now - lastTime))
        lastTime = now
        fps = fps == 0 ? 1 / dt : fps * 0.92 + (1 / dt) * 0.08
        onFrame?(dt)

        guard let pass = view.currentRenderPassDescriptor, let drawable = view.currentDrawable,
              let cmd = queue.makeCommandBuffer(),
              let enc = cmd.makeRenderCommandEncoder(descriptor: pass) else { return }
        encode(enc, size: view.drawableSize)
        enc.endEncoding()
        cmd.present(drawable)
        cmd.commit()
    }

    // MARK: Benchmark

    /// Renders `frames` offscreen frames while turning on the spot. Returns average CPU encode
    /// time and GPU time per frame, in milliseconds.
    func benchmark(frames: Int, size: CGSize) -> (cpu: Double, gpu: Double) {
        let w = Int(size.width), h = Int(size.height)
        let cd = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: Self.colorFormat, width: w, height: h, mipmapped: false)
        cd.usage = .renderTarget; cd.storageMode = .private
        let dd = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: Self.depthFormat, width: w, height: h, mipmapped: false)
        dd.usage = .renderTarget; dd.storageMode = .private
        guard let color = device.makeTexture(descriptor: cd), let depth = device.makeTexture(descriptor: dd) else { return (0, 0) }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = color
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        pass.depthAttachment.texture = depth
        pass.depthAttachment.loadAction = .clear
        pass.depthAttachment.clearDepth = 1
        pass.depthAttachment.storeAction = .dontCare
        var cpu = 0.0, gpu = 0.0
        for i in 0..<(frames + 10) {
            camera.yaw += 3
            let t0 = CACurrentMediaTime()
            guard let cmd = queue.makeCommandBuffer(), let enc = cmd.makeRenderCommandEncoder(descriptor: pass) else { break }
            encode(enc, size: size)
            enc.endEncoding()
            let t1 = CACurrentMediaTime()
            cmd.commit()
            cmd.waitUntilCompleted()
            if i >= 10 { cpu += t1 - t0; gpu += cmd.gpuEndTime - cmd.gpuStartTime }
        }
        return (cpu / Double(frames) * 1000, gpu / Double(frames) * 1000)
    }

    // MARK: Snapshot

    /// Renders one frame offscreen. Eye height defaults to 41 above the floor under `position`.
    static func snapshot(map: MapData, resources: ResourceManager, position: Vec2, angle: Double,
                         size: CGSize, z: Double? = nil, pitch: Double = 0, fullbright: Bool = false) -> CGImage? {
        guard let r = Renderer3D(map: map, resources: resources) else { return nil }
        let floor = map.sector(at: position).map { Double(map.sectors[$0].floorHeight) } ?? 0
        r.camera.position = SIMD3(position.x, position.y, z ?? floor + Camera3D.eyeHeight)
        r.camera.yaw = angle
        r.camera.pitch = pitch
        r.fullbright = fullbright
        return r.renderImage(size: size)
    }

    func renderImage(size: CGSize) -> CGImage? {
        let w = Int(size.width), h = Int(size.height)
        let cd = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: Self.colorFormat, width: w, height: h, mipmapped: false)
        cd.usage = [.renderTarget, .shaderRead]
        cd.storageMode = .shared
        let dd = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: Self.depthFormat, width: w, height: h, mipmapped: false)
        dd.usage = .renderTarget
        dd.storageMode = .private
        guard let color = device.makeTexture(descriptor: cd), let depth = device.makeTexture(descriptor: dd) else { return nil }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = color
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = Self.clearColor
        pass.colorAttachments[0].storeAction = .store
        pass.depthAttachment.texture = depth
        pass.depthAttachment.loadAction = .clear
        pass.depthAttachment.clearDepth = 1
        pass.depthAttachment.storeAction = .dontCare
        guard let cmd = queue.makeCommandBuffer(), let enc = cmd.makeRenderCommandEncoder(descriptor: pass) else { return nil }
        encode(enc, size: size)
        enc.endEncoding()
        cmd.commit()
        cmd.waitUntilCompleted()

        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        color.getBytes(&bytes, bytesPerRow: w * 4, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
        guard let provider = CGDataProvider(data: Data(bytes) as CFData) else { return nil }
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
                       space: CGColorSpaceCreateDeviceRGB(),
                       bitmapInfo: CGBitmapInfo(rawValue: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.noneSkipFirst.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }
}
