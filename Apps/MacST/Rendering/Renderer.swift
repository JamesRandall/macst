import MetalKit
import STKit

/// Draws the ST's picture with Metal, letterboxed at the monitor's shape.
@MainActor
final class Renderer: NSObject, MTKViewDelegate {
    let device: MTLDevice
    private let queue: MTLCommandQueue
    private let pipeline: MTLRenderPipelineState
    private var texture: MTLTexture?
    private var shown: UInt64 = .max
    private var shownAt: UInt64 = .max
    /// Whichever machine's on now. (Windows come and go, and so do machines: there's nothing here to go stale.)
    private var host: EmulatorHost? { Machine.shared.host }
    private weak var drawn: EmulatorHost?
    /// How many times the window's been drawn.
    private(set) var draws = 0

    private var lines = 312.0
    /// The part of the texture that's shown; and the style, and how tall it's drawn.
    struct Uniforms { var crop: SIMD4<Float>, more: SIMD4<Float> }

    init?(device: MTLDevice, format: MTLPixelFormat) {
        guard let q = device.makeCommandQueue() else { return nil }
        self.device = device
        queue = q
        do {
            let library = try device.makeLibrary(source: Self.shaders, options: nil)
            let d = MTLRenderPipelineDescriptor()
            d.vertexFunction = library.makeFunction(name: "vertexMain")
            d.fragmentFunction = library.makeFunction(name: "fragmentMain")
            d.colorAttachments[0].pixelFormat = format
            pipeline = try device.makeRenderPipelineState(descriptor: d)
        } catch {
            NSLog("MacST: Metal: \(error)")
            return nil
        }
        super.init()
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        draws += 1
        guard let pass = view.currentRenderPassDescriptor, let drawable = view.currentDrawable, let c = queue.makeCommandBuffer() else { return }
        encode(c, pass, view.drawableSize)
        c.present(drawable)
        c.commit()
    }

    /// The part of the frame that's shown, in its pixels and lines, and its shape.
    private(set) var area = STKit.Picture().screen
    private var width = 1024.0
    private(set) var lineHeight = 2.0
    private var smallerSince: CFTimeInterval?
    /// What there is to see grows at once, but only shrinks when it's stayed smaller for a while.
    private func choose(_ f: STKit.Picture) {
        lineHeight = f.lineHeight
        width = Double(f.width)
        switch AppSettings.shared.pictureSize {
        case .monitor: area = f.screen
        case .everything: area = f.everything
        case .used:
            let e = f.everything, u = f.used
            let x = max(e.x, u.x - 8), y = max(e.y, u.y - 4)
            var w = STKit.Picture.Area(x, y, min(e.right, u.right + 8) - x, min(e.bottom, u.bottom + 4) - y)
            if w.width < 320 || w.height < 100 { w = f.screen }
            let fits = w.x >= area.x && w.y >= area.y && w.right <= area.right && w.bottom <= area.bottom
            if w == area { smallerSince = nil; return }
            if fits {
                let t = CACurrentMediaTime()
                if smallerSince == nil { smallerSince = t }
                guard t - smallerSince! > 1.5 else { return }
            } else if area != f.screen && area != f.everything {
                let x = min(w.x, area.x), y = min(w.y, area.y)
                w = STKit.Picture.Area(x, y, max(w.right, area.right) - x, max(w.bottom, area.bottom) - y)
            }
            area = w
            smallerSince = nil
        }
    }
    /// Where the picture goes in a space, keeping its shape.
    func place(in size: CGSize) -> CGRect {
        let aspect = area.width / (area.height * lineHeight)
        var w = size.width, h = size.width / aspect
        if h > size.height { h = size.height; w = h * aspect }
        return CGRect(x: (size.width - w) / 2, y: (size.height - h) / 2, width: w, height: h)
    }

    private func encode(_ c: MTLCommandBuffer, _ pass: MTLRenderPassDescriptor, _ size: CGSize) {
        let host = self.host
        if host !== drawn { (drawn, texture) = (host, nil) }
        if let p = host?.published {
            let f = p.picture
            if f.number != shown || p.now != shownAt || texture == nil {
                (shown, shownAt) = (f.number, p.now)
                if texture?.width != f.width || texture?.height != f.rows {
                    let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: f.width, height: f.rows, mipmapped: false)
                    d.usage = .shaderRead
                    texture = device.makeTexture(descriptor: d)
                }
                f.pixels.withUnsafeBytes { texture?.replace(region: MTLRegionMake2D(0, 0, f.width, f.rows), mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: f.width * 4) }
                lines = f.lines
            }
            choose(f)
        }
        guard let e = c.makeRenderCommandEncoder(descriptor: pass) else { return }
        // (With nothing on, it's still cleared.)
        guard let texture else { return e.endEncoding() }
        let r = place(in: size)
        e.setViewport(MTLViewport(originX: r.minX, originY: r.minY, width: r.width, height: r.height, znear: 0, zfar: 1))
        e.setRenderPipelineState(pipeline)
        e.setFragmentTexture(texture, index: 0)
        let style: Float = switch AppSettings.shared.displayStyle { case .sharp: 0; case .smooth: 1; case .crt: 2 }
        var u = Uniforms(crop: SIMD4(Float(area.x / width), Float(area.y / lines), Float(area.width / width), Float(area.height / lines)), more: SIMD4(style, Float(r.height), 0, 0))
        e.setVertexBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 0)
        e.setFragmentBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 0)
        e.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        e.endEncoding()
    }

    /// The picture as the window would show it.
    func image(width: Int, height: Int) -> CGImage? {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
        d.usage = [.renderTarget, .shaderRead]
        d.storageMode = .shared
        guard let t = device.makeTexture(descriptor: d), let c = queue.makeCommandBuffer() else { return nil }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = t
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        encode(c, pass, CGSize(width: width, height: height))
        c.commit()
        c.waitUntilCompleted()
        var px = [UInt32](repeating: 0, count: width * height)
        t.getBytes(&px, bytesPerRow: width * 4, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
        return CGImage.pixels(px.map { $0 & 0xFF00_FF00 | $0 >> 16 & 0xFF | ($0 & 0xFF) << 16 }, width: width, height: height)
    }

    static let shaders = """
    #include <metal_stdlib>
    using namespace metal;
    struct VOut { float4 position [[position]]; float2 uv; float2 unit; };
    struct Uniforms { float4 crop; float4 more; };

    vertex VOut vertexMain(uint id [[vertex_id]], constant Uniforms &u [[buffer(0)]]) {
        float2 c[4] = { float2(-1, -1), float2(1, -1), float2(-1, 1), float2(1, 1) };
        VOut o;
        o.position = float4(c[id], 0, 1);
        o.unit = float2((c[id].x + 1) * 0.5, (1 - c[id].y) * 0.5);
        o.uv = u.crop.xy + o.unit * u.crop.zw;
        return o;
    }

    // Whole pixels, with only their edges blended: no shimmer at odd sizes.
    float2 crisp(float2 uv, float2 size) {
        float2 p = uv * size, seam = floor(p + 0.5), w = fwidth(p);
        return (seam + clamp((p - seam) / w, -0.5, 0.5)) / size;
    }
    // A raster line's colour in linear light, spread a little like a real spot.
    float3 rasterLine(texture2d<float> t, float x, float line, float lines) {
        constexpr sampler s(filter::linear, address::clamp_to_edge);
        float y = (clamp(line, 0.0, lines - 1) + 0.5) / lines, dx = 0.55 / t.get_width();
        float3 c = t.sample(s, float2(x, y)).rgb * 0.5 + t.sample(s, float2(x - dx, y)).rgb * 0.25 + t.sample(s, float2(x + dx, y)).rgb * 0.25;
        return pow(c, 2.2);
    }
    // The beam across the line; bright lines are wider.
    float3 spot(float3 c, float d) {
        float3 w = mix(float3(0.24), float3(0.36), sqrt(c));
        return c * exp(-0.5 * d * d / (w * w));
    }

    fragment float4 fragmentMain(VOut in [[stage_in]], texture2d<float> t [[texture(0)]], constant Uniforms &u [[buffer(0)]]) {
        constexpr sampler linear(filter::linear, address::clamp_to_edge);
        float2 size = float2(t.get_width(), t.get_height());
        int style = int(u.more.x);
        if (style == 0) { return float4(t.sample(linear, crisp(in.uv, size)).rgb, 1); }
        if (style == 1) { return float4(t.sample(linear, in.uv).rgb, 1); }
        float lines = size.y, perLine = u.more.y / (lines * u.crop.w), strength = saturate((perLine - 1.5) / 1.5);
        float y = in.uv.y * lines, line = floor(y), off = y - line - 0.5;
        float3 a = rasterLine(t, in.uv.x, line, lines), b = rasterLine(t, in.uv.x, off < 0 ? line - 1 : line + 1, lines);
        float3 scanned = (spot(a, off) + spot(b, 1 - abs(off))) * 1.25;
        float3 c = mix(mix(a, b, abs(off) * 0.5), scanned, strength);
        if (perLine >= 3) {
            uint stripe = uint(in.position.x) % 3;
            c *= float3(stripe == 0 ? 1.0 : 0.88, stripe == 1 ? 1.0 : 0.88, stripe == 2 ? 1.0 : 0.88) * 1.08;
        }
        float2 d = in.unit - 0.5;
        c *= 1 - dot(d, d) * 0.22;
        return float4(pow(saturate(c), 1 / 2.2), 1);
    }
    """
}
