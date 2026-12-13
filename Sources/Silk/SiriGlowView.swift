import AppKit
import QuartzCore

@MainActor
final class SiriGlowView: NSView {
    static let sweepEnd: Double = 0.6, holdEnd: Double = 2.2, duration: Double = 2.7
    static var debugHoldTime: Double?
    static let colors: [NSColor] = [
        NSColor(srgbRed: 1, green: 0.18, blue: 0.47, alpha: 1), NSColor(srgbRed: 1, green: 0.54, blue: 0.24, alpha: 1),
        NSColor(srgbRed: 1, green: 0.82, blue: 0.30, alpha: 1), NSColor(srgbRed: 0.24, green: 0.85, blue: 1, alpha: 1),
        NSColor(srgbRed: 0.36, green: 0.42, blue: 1, alpha: 1), NSColor(srgbRed: 0.71, green: 0.29, blue: 1, alpha: 1),
    ]
    static let wheel: [NSColor] = (0..<180).map { s in
        let p = CGFloat(s) / 180 * CGFloat(colors.count), i = Int(p) % colors.count
        return colors[i].blended(withFraction: p - floor(p), of: colors[(i + 1) % colors.count]) ?? colors[i]
    }
    private static let rgb: [(Float, Float, Float)] = wheel.map { let c = $0.usingColorSpace(.sRGB) ?? $0; return (Float(c.redComponent), Float(c.greenComponent), Float(c.blueComponent)) }

    struct Frame: Equatable { var intensity: CGFloat = 0, width: CGFloat = 0, flow: CGFloat = 0, front: CGFloat = 0, wash: CGFloat = 0 }
    static func edgeAlpha(distance d: CGFloat, width: CGFloat) -> CGFloat { width > 0.01 ? min(0.95 * exp(-d / (2.2 * width)) + 0.5 * exp(-d / (13 * width)), 1) : 0 }
    static func washAlpha(at u: CGFloat, front: CGFloat, wash: CGFloat) -> CGFloat { let a = u - front; return a >= 0.07 ? 0 : a > 0 ? 0.55 * wash * (1 - a / 0.07) : wash * max(0.55 * exp(a / 0.1), 0.12) }
    static func reveal(at u: CGFloat, front: CGFloat) -> CGFloat { let a = u - front; return a <= 0 ? 1 : a < 0.07 ? 1 - a / 0.07 : 0 }
    static func shine(at u: CGFloat, front: CGFloat) -> CGFloat { let d = (u - front) / 0.035; return 0.35 * exp(-d * d) }
    private static func smooth(_ x: CGFloat) -> CGFloat { let c = min(max(x, 0), 1); return c * c * (3 - 2 * c) }

    static func frame(at t: Double, reduceMotion: Bool = false) -> Frame {
        guard t >= 0, t < duration else { return Frame() }
        if reduceMotion { return Frame(intensity: CGFloat(min(min(t / 0.25, 1), min(max((duration - t) / 0.5, 0), 1))) * 0.8, width: 1, flow: 0, front: 2, wash: 0) }
        let t = CGFloat(t), se = CGFloat(sweepEnd), he = CGFloat(holdEnd), end = CGFloat(duration), sweep = min(t / se, 1)
        let surge = t < se ? 1 + 0.25 * sin(.pi * sweep) : 1, breath = t < se ? 0 : 0.5 - 0.5 * cos((t - se) * 2 * .pi / 1.3), fade = t < he ? 1 : 1 - smooth((t - he) / (end - he))
        return Frame(intensity: min(t / 0.06, 1) * fade * (0.8 + 0.2 * breath), width: surge * (0.9 + 0.25 * breath) * (0.5 + 0.5 * fade),
                     flow: t * 0.9, front: -0.12 + 1.3 * (1 - pow(1 - sweep, 3)), wash: t < se ? 1 : 1 - smooth((t - se) / 0.45))
    }

    var startAngle: CGFloat = 3 * .pi / 4, cornerRadius: CGFloat = 16
    private var link: CADisplayLink?, start: CFTimeInterval = 0, grid: Grid?, gridKey: (NSSize, CGFloat, CGFloat, CGFloat)?
    private(set) var elapsed: Double = -1, isPlaying = false
    private let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    private struct Grid { let w: Int, h: Int; var dist: [Float], angle: [Float], along: [Float] }

    override init(frame: NSRect) { super.init(frame: frame); setAccessibilityElement(false) }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
    override var isOpaque: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func play() {
        isPlaying = true; if let hold = Self.debugHoldTime { elapsed = hold; needsDisplay = true; return }
        elapsed = 0; needsDisplay = true; start = CACurrentMediaTime()
        let l = displayLink(target: self, selector: #selector(step(_:))); l.add(to: .main, forMode: .common); link = l
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.duration + 0.05) { [weak self] in MainActor.assumeIsolated { if self?.isPlaying == true { self?.finish() } } }
    }
    @objc private func step(_ link: CADisplayLink) { elapsed = CACurrentMediaTime() - start; if elapsed >= Self.duration { return finish() }; needsDisplay = true }
    private func finish() { link?.invalidate(); link = nil; isPlaying = false; removeFromSuperview() }
    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); if window == nil, link != nil { finish() } }

    private func makeGrid(from: CGPoint, to: CGPoint) -> Grid? {
        let scale = max((window?.backingScaleFactor ?? 2) / 2, 1)
        if let grid, let k = gridKey, k.0 == bounds.size, k.1 == startAngle, k.2 == scale, k.3 == cornerRadius { return grid }
        let w = Int((bounds.width * scale).rounded(.up)), h = Int((bounds.height * scale).rounded(.up)); guard w > 0, h > 0 else { return nil }
        let hw = bounds.width / 2, hh = bounds.height / 2, r = min(cornerRadius, hw, hh), ax = to.x - from.x, ay = to.y - from.y, len2 = max(ax * ax + ay * ay, 1)
        var g = Grid(w: w, h: h, dist: .init(repeating: 0, count: w * h), angle: .init(repeating: 0, count: w * h), along: .init(repeating: 0, count: w * h))
        for row in 0..<h {
            let py = hh - (CGFloat(row) + 0.5) / scale
            for col in 0..<w {
                let px = (CGFloat(col) + 0.5) / scale - hw, qx = abs(px) - (hw - r), qy = abs(py) - (hh - r), idx = row * w + col
                g.dist[idx] = Float(max(r - (hypot(max(qx, 0), max(qy, 0)) + min(max(qx, qy), 0)), 0))
                g.angle[idx] = Float(atan2(py, px)); g.along[idx] = Float(((px + bounds.midX - from.x) * ax + (py + bounds.midY - from.y) * ay) / len2)
            }
        }
        grid = g; gridKey = (bounds.size, startAngle, scale, cornerRadius); return g
    }

    private func edgeImage(state: Frame, from: CGPoint, to: CGPoint) -> CGImage? {
        guard let g = makeGrid(from: from, to: to),
              let ctx = CGContext(data: nil, width: g.w, height: g.h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let ptr = ctx.data?.bindMemory(to: UInt8.self, capacity: ctx.bytesPerRow * g.h) else { return nil }
        let rgb = Self.rgb, count = Float(rgb.count), turn = count / (2 * .pi), flow = Float(state.flow)
        let invSharp = Float(-1 / (2.2 * max(state.width, 0.01))), invSoft = Float(-1 / (13 * max(state.width, 0.01)))
        let revealing = state.front < 1.07, front = Float(state.front), maxDist = Float(75 * state.width)
        for row in 0..<g.h {
            let base = row * ctx.bytesPerRow
            for col in 0..<g.w {
                let idx = row * g.w + col, d = g.dist[idx]; if d > maxDist { continue }
                var a = min(0.95 * exp(d * invSharp) + 0.5 * exp(d * invSoft), 1)
                if revealing { let ahead = g.along[idx] - front; if ahead >= 0.07 { continue }; if ahead > 0 { a *= 1 - ahead / 0.07 } }
                guard a > 0.002 else { continue }
                var pos = (g.angle[idx] - flow) * turn; pos -= floor(pos / count) * count
                let i = Int(pos) % rgb.count, j = (i + 1) % rgb.count, f = pos - floor(pos), s = a * 255, o = base + col * 4
                ptr[o] = UInt8((rgb[i].0 * (1 - f) + rgb[j].0 * f) * s); ptr[o + 1] = UInt8((rgb[i].1 * (1 - f) + rgb[j].1 * f) * s)
                ptr[o + 2] = UInt8((rgb[i].2 * (1 - f) + rgb[j].2 * f) * s); ptr[o + 3] = UInt8(s)
            }
        }
        return ctx.makeImage()
    }

    private static func mask(_ f: (CGFloat) -> CGFloat) -> CGGradient {
        let locs = (0...64).map { CGFloat($0) / 64 }
        return CGGradient(colorSpace: CGColorSpaceCreateDeviceGray(), colorComponents: locs.flatMap { [CGFloat(0), min(max(f($0), 0), 1)] }, locations: locs, count: locs.count)!
    }

    override func draw(_ dirtyRect: NSRect) {
        guard isPlaying, let ctx = NSGraphicsContext.current?.cgContext else { return }
        let st = Self.frame(at: elapsed, reduceMotion: reduceMotion); guard st.intensity > 0.001 else { return }
        let c = CGPoint(x: bounds.midX, y: bounds.midY), d = CGPoint(x: -cos(startAngle), y: -sin(startAngle)), p = CGPoint(x: -d.y, y: d.x)
        let h1 = (abs(d.x) * bounds.width + abs(d.y) * bounds.height) / 2, h2 = (abs(p.x) * bounds.width + abs(p.y) * bounds.height) / 2
        let from = CGPoint(x: c.x - d.x * h1, y: c.y - d.y * h1), to = CGPoint(x: c.x + d.x * h1, y: c.y + d.y * h1)
        let ext: CGGradientDrawingOptions = [.drawsBeforeStartLocation, .drawsAfterEndLocation]
        ctx.saveGState(); defer { ctx.restoreGState() }
        ctx.addPath(CGPath(roundedRect: bounds, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil)); ctx.clip()
        if st.wash > 0.001 {
            ctx.saveGState(); ctx.setAlpha(st.intensity); let shift = st.flow / (2 * .pi)
            let cols = (0..<13).map { Self.wheel[min(Int((CGFloat($0) / 12 * 0.85 + shift).truncatingRemainder(dividingBy: 1) * CGFloat(Self.wheel.count)), Self.wheel.count - 1)].cgColor }
            let rainbow = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: cols as CFArray, locations: (0..<13).map { CGFloat($0) / 12 })!
            ctx.beginTransparencyLayer(auxiliaryInfo: nil)
            ctx.drawLinearGradient(rainbow, start: CGPoint(x: c.x - p.x * h2, y: c.y - p.y * h2), end: CGPoint(x: c.x + p.x * h2, y: c.y + p.y * h2), options: ext)
            ctx.setBlendMode(.destinationIn); ctx.drawLinearGradient(Self.mask { Self.washAlpha(at: $0, front: st.front, wash: st.wash) }, start: from, end: to, options: ext); ctx.endTransparencyLayer()
            ctx.beginTransparencyLayer(auxiliaryInfo: nil); ctx.setFillColor(NSColor.white.cgColor); ctx.fill(bounds); ctx.setBlendMode(.destinationIn)
            ctx.drawLinearGradient(Self.mask { Self.shine(at: $0, front: st.front) * st.wash }, start: from, end: to, options: ext); ctx.endTransparencyLayer(); ctx.restoreGState()
        }
        if let edge = edgeImage(state: st, from: from, to: to) { ctx.setAlpha(st.intensity); ctx.draw(edge, in: bounds) }
    }
}
