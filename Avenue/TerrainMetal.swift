import CoreVideo
import Foundation
import Metal

/// Artistic sunlight, independent of the GPX clock and the computer's date or location.
enum TerrainTime: Int, CaseIterable {
    case cycle, sunrise, day, sunset, twilight, night

    var title: String {
        switch self {
        case .cycle: return "Day cycle"
        case .sunrise: return "Sunrise"
        case .day: return "Daylight"
        case .sunset: return "Sunset"
        case .twilight: return "Blue hour"
        case .night: return "Night"
        }
    }

    func phase(at fraction: Double) -> Float {
        switch self {
        case .cycle: return Float(fraction.isFinite ? min(1, max(0, fraction)) : 0)
        case .sunrise: return 0.045
        case .day: return 0.49
        case .sunset: return 0.855
        case .twilight: return 0.94
        case .night: return 1
        }
    }
}

struct TerrainLook: Equatable {
    var time: TerrainTime = .cycle
    var shadows = true
    var haze = true
    var studio: CinematicStudio?

    func sun(at fraction: Double) -> SIMD4<Float> {
        let phase = time.phase(at: fraction)
        let angle = Float.pi * (phase / 0.91)
        // Slow the low-angle light so long shadows last into each shot.
        let arc = sin(angle)
        let altitude = 0.063 + arc * (0.50 + 0.17 * arc)
        return SIMD4(cos(angle) * cos(altitude), -sin(angle) * cos(altitude), sin(altitude), phase)
    }
}

/// Keep the same six float4 vectors in Terrain.metal.
private struct MetalFrame {
    let eye, axes, sun, options, film, weather: SIMD4<Float>

    init(_ camera: ATCamera, _ look: TerrainLook, _ fraction: Double, _ pose: FlightPose?) {
        sun = look.sun(at: fraction)
        let vertical = look.studio?.portrait == true
        options = SIMD4(look.shadows ? 1 : 0, look.haze ? 1 : 0, Float(AT_GROUND_RADIUS),
                        vertical ? 9.0/16.0 : 16.0/9.0)
        if let shot = pose, let studio = look.studio {
            let lens: Float = vertical ? 0.72 : 1.06
            eye = SIMD4(shot.east,shot.north,shot.altitude,0)
            axes = SIMD4(cos(shot.radians), -sin(shot.radians), 0.5-lens*tan(shot.pitch), lens)
            film = SIMD4(cos(shot.pitch),sin(shot.pitch),1,Float(fraction))
            weather = SIMD4(studio.clouds,studio.snow,Float(fraction)*studio.seconds,0)
        } else {
            eye = SIMD4(camera.x, camera.y, camera.z + camera.altitude, camera.distance)
            let lens: Float = 1.15
            axes = SIMD4(camera.rightX, camera.rightY, 0.445 - lens * camera.altitude / camera.distance, lens)
            film = .zero
            weather = .zero
        }
    }
}

private let gridSide = Int(AT_GRID_SIDE)

/// The shader is a bundled, versioned resource. Build it once per process
/// using the system Metal compiler, including on Macs without the offline tools.
private final class MetalPipelines {
    enum Failure: Error { case resource, allocation, command, target }
    static let shared = Result { try MetalPipelines() }
    let device: MTLDevice
    let queue: MTLCommandQueue
    let terrain, sky, snow: MTLRenderPipelineState
    let cloudField: MTLTexture
    let particleDepth: MTLDepthStencilState
    let shadow: MTLComputePipelineState
    let depth: MTLDepthStencilState
    let indices: MTLBuffer
    let indexCount: Int

    private init() throws {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else {
            throw Failure.allocation
        }
        self.device = device
        self.queue = queue
        guard let file = Bundle(for: MetalPipelines.self).url(forResource: "Terrain", withExtension: "metal")
        else { throw Failure.resource }
        let source = try String(contentsOf: file, encoding: .utf8)
        let library = try device.makeLibrary(source: source, options: nil)
        func pipeline(_ vertex: String, _ fragment: String, blending: Bool = false) throws -> MTLRenderPipelineState {
            let descriptor = MTLRenderPipelineDescriptor()
            descriptor.vertexFunction = library.makeFunction(name: vertex)
            descriptor.fragmentFunction = library.makeFunction(name: fragment)
            descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
            descriptor.depthAttachmentPixelFormat = .depth32Float
            if blending, let attachment = descriptor.colorAttachments[0] {
                attachment.isBlendingEnabled = true
                attachment.sourceRGBBlendFactor = .sourceAlpha
                attachment.destinationRGBBlendFactor = .oneMinusSourceAlpha
                attachment.sourceAlphaBlendFactor = .one
                attachment.destinationAlphaBlendFactor = .oneMinusSourceAlpha
            }
            return try device.makeRenderPipelineState(descriptor: descriptor)
        }
        sky = try pipeline("skyVertex", "skyColor")
        terrain = try pipeline("mountainVertex", "mountainColor")
        snow = try pipeline("flakeVertex", "flakeColor", blending: true)
        guard let kernel = library.makeFunction(name: "castShadows") else { throw Failure.resource }
        shadow = try device.makeComputePipelineState(function: kernel)
        let z = MTLDepthStencilDescriptor()
        z.depthCompareFunction = .less
        z.isDepthWriteEnabled = true
        guard let depth = device.makeDepthStencilState(descriptor: z) else { throw Failure.allocation }
        self.depth = depth
        z.isDepthWriteEnabled = false
        guard let translucent = device.makeDepthStencilState(descriptor: z) else { throw Failure.allocation }
        particleDepth = translucent
        let noise = MTLTextureDescriptor()
        noise.textureType = .type3D
        noise.pixelFormat = .r8Unorm
        noise.width = 192
        noise.height = 192
        noise.depth = 48
        noise.storageMode = .private
        noise.usage = [.shaderRead, .shaderWrite]
        guard let volume = device.makeTexture(descriptor: noise),
              let build = library.makeFunction(name: "cloudVolume"),
              let command = queue.makeCommandBuffer(),
              let encoder = command.makeComputeCommandEncoder() else { throw Failure.allocation }
        encoder.setComputePipelineState(try device.makeComputePipelineState(function: build))
        encoder.setTexture(volume, index: 0)
        encoder.dispatchThreadgroups(MTLSize(width: 24, height: 24, depth: 12),
                                     threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 4))
        encoder.endEncoding()
        command.commit()
        command.waitUntilCompleted()
        guard command.status == .completed else { throw Failure.command }
        cloudField = volume
        // Adjacent strips share their vertices. A restart index ends each row.
        let count = (gridSide - 1) * (2 * gridSide + 1)
        guard let buffer = device.makeBuffer(length: count * 4, options: .storageModeShared) else {
            throw Failure.allocation
        }
        let words = buffer.contents().bindMemory(to: UInt32.self, capacity: count)
        var offset = 0
        for row in 0..<(gridSide - 1) {
            for column in 0..<gridSide {
                let i = row * gridSide + column
                words[offset] = UInt32(i)
                words[offset + 1] = UInt32(i + gridSide)
                offset += 2
            }
            words[offset] = .max
            offset += 1
        }
        indices = buffer
        indexCount = count
    }
}

/// Per-scene immutable height texture plus transient depth/shadow targets.
/// A lock serializes access when the window redraws during a background export.
final class TerrainMetal {
    private typealias Failure = MetalPipelines.Failure
    private let pipelines: MetalPipelines
    private let heights: MTLTexture
    private let shadows: MTLTexture
    private let cache: CVMetalTextureCache
    private let lock = NSLock()
    private var depth: MTLTexture?
    private var previousSun: SIMD4<Float>?

    init(ground: OpaquePointer) throws {
        let p = try MetalPipelines.shared.get()
        pipelines = p
        var cache: CVMetalTextureCache?
        guard CVMetalTextureCacheCreate(nil, nil, p.device, nil, &cache) == kCVReturnSuccess,
              let textureCache = cache else { throw Failure.allocation }
        self.cache = textureCache
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r32Float, width: gridSide,
                                                          height: gridSide, mipmapped: false)
        d.usage = .shaderRead
        guard let h = p.device.makeTexture(descriptor: d) else { throw Failure.allocation }
        var values = [Float](repeating: 0, count: gridSide * gridSide)
        ATCopyHeights(ground, &values)
        values.withUnsafeBytes {
            h.replace(region: MTLRegionMake2D(0, 0, gridSide, gridSide), mipmapLevel: 0,
                      withBytes: $0.baseAddress!, bytesPerRow: gridSide * 4)
        }
        heights = h
        d.pixelFormat = .r16Float
        d.usage = [.shaderRead, .shaderWrite]
        d.storageMode = .private
        guard let mask = p.device.makeTexture(descriptor: d) else { throw Failure.allocation }
        shadows = mask
    }

    /// The movie's IOSurface is the render target. Lock it for Core Graphics
    /// only after GPU completion, so the HUD sees the finished terrain.
    func draw(_ buffer: CVPixelBuffer, camera: ATCamera, at fraction: Double, look: TerrainLook, film: FlightPose?) throws {
        lock.lock()
        defer { lock.unlock() }
        let w = CVPixelBufferGetWidth(buffer), h = CVPixelBufferGetHeight(buffer)
        guard (look.studio?.portrait == true ? w * 16 == h * 9 : w * 9 == h * 16), CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_32BGRA else {
            throw Failure.target
        }
        var backing: CVMetalTexture?
        let attributes = [kCVMetalTextureUsage as String: MTLTextureUsage.renderTarget.rawValue]
        guard CVMetalTextureCacheCreateTextureFromImage(nil, cache, buffer, attributes as CFDictionary,
                .bgra8Unorm, w, h, 0, &backing) == kCVReturnSuccess, let surface = backing,
              let color = CVMetalTextureGetTexture(surface) else { throw Failure.target }
        defer { withExtendedLifetime(surface) {} }
        let p = pipelines
        if depth?.width != w || depth?.height != h {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .depth32Float, width: w,
                                                              height: h, mipmapped: false)
            d.storageMode = .private
            d.usage = .renderTarget
            depth = p.device.makeTexture(descriptor: d)
        }
        guard let depth = depth, let command = p.queue.makeCommandBuffer() else { throw Failure.allocation }
        command.label = "Avenue terrain"
        var frame = MetalFrame(camera, look, fraction, film)
        let length = MemoryLayout<MetalFrame>.stride
        let updateShadows = look.shadows && previousSun != frame.sun
        if updateShadows {
            guard let compute = command.makeComputeCommandEncoder() else { throw Failure.command }
            compute.label = "Sun visibility"
            compute.setComputePipelineState(p.shadow)
            compute.setBytes(&frame, length: length, index: 0)
            compute.setTexture(heights, index: 0)
            compute.setTexture(shadows, index: 1)
            let group = MTLSize(width: 16, height: 8, depth: 1)
            let count = MTLSize(width: (gridSide+15)/16, height: (gridSide+7)/8, depth: 1)
            compute.dispatchThreadgroups(count, threadsPerThreadgroup: group)
            compute.endEncoding()
        }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = color
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store
        pass.depthAttachment.texture = depth
        pass.depthAttachment.loadAction = .clear
        pass.depthAttachment.clearDepth = 1
        pass.depthAttachment.storeAction = .dontCare
        guard let render = command.makeRenderCommandEncoder(descriptor: pass) else { throw Failure.command }
        render.label = "Sky and height mesh"
        render.setVertexBytes(&frame, length: length, index: 0)
        render.setFragmentBytes(&frame, length: length, index: 0)
        render.setFragmentTexture(p.cloudField, index: 2)
        render.setRenderPipelineState(p.sky)
        render.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        render.setRenderPipelineState(p.terrain)
        render.setDepthStencilState(p.depth)
        render.setVertexTexture(heights, index: 0)
        render.setFragmentTexture(heights, index: 0)
        render.setFragmentTexture(shadows, index: 1)
        render.drawIndexedPrimitives(type: .triangleStrip, indexCount: p.indexCount, indexType: .uint32,
                                     indexBuffer: p.indices, indexBufferOffset: 0)
        if frame.weather.y > 0 {
            render.setRenderPipelineState(p.snow)
            render.setDepthStencilState(p.particleDepth)
            let count = Int(min(1,frame.weather.y) * 7800)
            if count > 0 { render.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 6, instanceCount: count) }
        }
        render.endEncoding()
        command.commit()
        command.waitUntilCompleted()
        guard command.status == .completed else {
            previousSun = nil
            throw command.error ?? Failure.command
        }
        if updateShadows { previousSun = frame.sun }
    }
}
