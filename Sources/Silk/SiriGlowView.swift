import AppKit
import QuartzCore

/// AI 改写小窗打开时的炫彩光，参照 Siri 的光效。
///
/// 节奏分三段：
/// 1. 斜扫（0–0.6 秒）：一道彩色光从选区所在的方向斜着扫过整个小窗，前沿最亮，身后拖一层淡淡的彩色；
///    光扫过的地方，小窗边缘随之亮起。
/// 2. 呼吸（0.6–2.2 秒）：扫完后里面的彩色退去，只留边缘一圈光。光的粗细和亮度轻轻起伏，颜色沿边缘慢慢流动。
/// 3. 消失（2.2–2.7 秒）：边缘的光收细、变淡，最后移除自己。
///
/// 每帧用 Core Graphics 画：先在透明层里铺满颜色，再用一道沿扫描方向的渐变当遮罩（destinationIn），
/// 不用图层遮罩，这样调试截图（cacheDisplay）也能画出来。打开「减少动态效果」时只淡入淡出边缘光。
@MainActor
final class SiriGlowView: NSView {
    static let sweepEnd: Double = 0.6
    static let holdEnd: Double = 2.2
    static let duration: Double = 2.7
    /// 调试用：设成某个时间点（秒），光就停在那一帧，方便截图。
    static var debugHoldTime: Double?

    static let colors: [NSColor] = [
        NSColor(srgbRed: 1.00, green: 0.18, blue: 0.47, alpha: 1), // 玫红
        NSColor(srgbRed: 1.00, green: 0.54, blue: 0.24, alpha: 1), // 橙
        NSColor(srgbRed: 1.00, green: 0.82, blue: 0.30, alpha: 1), // 金
        NSColor(srgbRed: 0.24, green: 0.85, blue: 1.00, alpha: 1), // 青
        NSColor(srgbRed: 0.36, green: 0.42, blue: 1.00, alpha: 1), // 蓝
        NSColor(srgbRed: 0.71, green: 0.29, blue: 1.00, alpha: 1), // 紫
    ]

    /// 边缘光亮度随离边距离的衰减：一层清楚的亮边，加一层往里渗开的柔光，像 Siri 那样不出现方框。
    /// `d` 是到边的距离（点），`width` 是当前的粗细倍数。
    static func edgeAlpha(distance d: CGFloat, width: CGFloat) -> CGFloat {
        guard width > 0.01 else { return 0 }
        let sharp = exp(-d / (2.2 * width))
        let soft = exp(-d / (13 * width))
        return min(0.95 * sharp + 0.5 * soft, 1)
    }

    /// 一圈 180 份的颜色，相邻两色之间线性插值，首尾相接。
    static let wheel: [NSColor] = {
        let steps = 180
        return (0..<steps).map { step in
            let position = CGFloat(step) / CGFloat(steps) * CGFloat(colors.count)
            let index = Int(position) % colors.count
            let next = colors[(index + 1) % colors.count]
            return colors[index].blended(withFraction: position - floor(position), of: next) ?? colors[index]
        }
    }()

    /// 某一时刻的样子。纯函数，测试和调试截图都用它。
    struct Frame: Equatable {
        /// 整体亮度 0–1。
        var intensity: CGFloat = 0
        /// 边缘光粗细倍数，1 是正常粗细。
        var width: CGFloat = 0
        /// 颜色流动的相位（弧度），一直在慢慢变。
        var flow: CGFloat = 0
        /// 斜扫前沿的位置：沿扫描方向，0 是起点那一侧的边，1 是对面的边。
        var front: CGFloat = 0
        /// 小窗里面那层彩色的强度。扫的时候是 1，扫完退到 0。
        var wash: CGFloat = 0
    }

    static func frame(at t: Double, reduceMotion: Bool = false) -> Frame {
        guard t >= 0, t < duration else { return Frame() }
        if reduceMotion {
            let up = min(t / 0.25, 1), down = min(max((duration - t) / 0.5, 0), 1)
            return Frame(intensity: CGFloat(min(up, down)) * 0.8, width: 1, flow: 0, front: 2, wash: 0)
        }
        let t = CGFloat(t)
        let sweepEnd = CGFloat(sweepEnd), holdEnd = CGFloat(holdEnd), end = CGFloat(duration)
        // 斜扫：开头冲得快、到对面放慢，有力量感。从起点边外面一点开始，扫出对面边外面一点结束。
        let sweep = min(t / sweepEnd, 1)
        let front = -0.12 + 1.3 * (1 - pow(1 - sweep, 3))
        let rise = min(t / 0.06, 1)
        // 扫完后里面的彩色在 0.45 秒内退去。
        let wash = t < sweepEnd ? 1 : 1 - smoothstep((t - sweepEnd) / 0.45)
        // 扫的时候边缘光略粗，扫完落回正常粗细再开始呼吸：约 1.3 秒一个来回，起伏不大。
        let surge = t < sweepEnd ? 1 + 0.25 * sin(.pi * sweep) : 1
        let breath = t < sweepEnd ? 0 : 0.5 - 0.5 * cos((t - sweepEnd) * 2 * .pi / 1.3)
        let fade = t < holdEnd ? 1 : 1 - smoothstep((t - holdEnd) / (end - holdEnd))
        return Frame(
            intensity: rise * fade * (0.8 + 0.2 * breath),
            width: surge * (0.9 + 0.25 * breath) * (0.5 + 0.5 * fade),
            flow: t * 0.9,
            front: front,
            wash: wash
        )
    }

    /// 小窗里面那层彩色在位置 u（0–1，沿扫描方向）的透明度：前沿最亮，前面一点点软边，身后很快变淡，留一层薄色。
    static func washAlpha(at u: CGFloat, front: CGFloat, wash: CGFloat) -> CGFloat {
        let ahead = u - front
        if ahead >= 0.07 { return 0 }
        if ahead > 0 { return 0.55 * wash * (1 - ahead / 0.07) }
        return wash * max(0.55 * exp(ahead / 0.1), 0.12)
    }

    /// 边缘光在位置 u 是否已经被扫到：扫过的地方是 1，前沿有一小段软边。
    static func reveal(at u: CGFloat, front: CGFloat) -> CGFloat {
        let ahead = u - front
        return ahead <= 0 ? 1 : ahead < 0.07 ? 1 - ahead / 0.07 : 0
    }

    /// 前沿上那道细细的白色高光。
    static func shine(at u: CGFloat, front: CGFloat) -> CGFloat {
        let distance = (u - front) / 0.035
        return 0.35 * exp(-distance * distance)
    }

    private static func smoothstep(_ x: CGFloat) -> CGFloat {
        let x = min(max(x, 0), 1)
        return x * x * (3 - 2 * x)
    }

    /// 光从哪个方向来（弧度，以小窗中心为原点，0 是右边，π/2 是上边），一般是选中文字所在的方向。
    var startAngle: CGFloat = 3 * .pi / 4
    /// 和弹出框的圆角一致，光不会画到圆角外面。
    var cornerRadius: CGFloat = 16
    private var link: CADisplayLink?
    private var start: CFTimeInterval = 0
    private(set) var elapsed: Double = -1
    private(set) var isPlaying = false
    private let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion

    override init(frame: NSRect) {
        super.init(frame: frame)
        setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isOpaque: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func play() {
        isPlaying = true
        if let hold = Self.debugHoldTime {
            elapsed = hold
            needsDisplay = true
            return
        }
        elapsed = 0
        needsDisplay = true
        start = CACurrentMediaTime()
        let link = displayLink(target: self, selector: #selector(step(_:)))
        link.add(to: .main, forMode: .common)
        self.link = link
        // 窗口不在屏幕上时显示链接不跑，到点也要收掉，不能一直挂着。
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.duration + 0.05) { [weak self] in
            MainActor.assumeIsolated { if self?.isPlaying == true { self?.finish() } }
        }
    }

    @objc private func step(_ link: CADisplayLink) {
        elapsed = CACurrentMediaTime() - start
        if elapsed >= Self.duration { return finish() }
        needsDisplay = true
    }

    private func finish() {
        link?.invalidate()
        link = nil
        isPlaying = false
        removeFromSuperview()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil, link != nil { finish() }
    }

    // MARK: - 绘制

    private struct Axis {
        /// 扫描方向上 u = 0 和 u = 1 的两点。
        let from, to: CGPoint
        /// 垂直于扫描方向、横跨整个小窗的两点，彩虹沿这条线排开。
        let across: (CGPoint, CGPoint)
    }

    private func axis() -> Axis {
        let center = CGPoint(x: bounds.midX, y: bounds.midY)
        // 从光来的那一侧，往对面扫。
        let d = CGPoint(x: -cos(startAngle), y: -sin(startAngle))
        let p = CGPoint(x: -d.y, y: d.x)
        let half = (abs(d.x) * bounds.width + abs(d.y) * bounds.height) / 2
        let halfAcross = (abs(p.x) * bounds.width + abs(p.y) * bounds.height) / 2
        return Axis(from: CGPoint(x: center.x - d.x * half, y: center.y - d.y * half),
                    to: CGPoint(x: center.x + d.x * half, y: center.y + d.y * half),
                    across: (CGPoint(x: center.x - p.x * halfAcross, y: center.y - p.y * halfAcross),
                             CGPoint(x: center.x + p.x * halfAcross, y: center.y + p.y * halfAcross)))
    }

    /// 沿扫描方向的遮罩：在 u 上取样 f(u) 当透明度。
    private static func mask(_ f: (CGFloat) -> CGFloat) -> CGGradient {
        let samples = 64
        var components: [CGFloat] = []
        var locations: [CGFloat] = []
        for index in 0...samples {
            let u = CGFloat(index) / CGFloat(samples)
            locations.append(u)
            components += [0, min(max(f(u), 0), 1)]
        }
        return CGGradient(colorSpace: CGColorSpaceCreateDeviceGray(), colorComponents: components,
                          locations: locations, count: locations.count)!
    }

    /// 横跨小窗的彩虹，随时间沿垂直方向慢慢挪。
    private func rainbow(flow: CGFloat) -> CGGradient {
        let stops = 13
        let shift = flow / (2 * .pi)
        let colors = (0..<stops).map { index -> CGColor in
            let position = (CGFloat(index) / CGFloat(stops - 1) * 0.85 + shift).truncatingRemainder(dividingBy: 1)
            return Self.wheel[min(Int(position * CGFloat(Self.wheel.count)), Self.wheel.count - 1)].cgColor
        }
        let locations = (0..<stops).map { CGFloat($0) / CGFloat(stops - 1) }
        return CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: colors as CFArray, locations: locations)!
    }

    /// 每个像素到边的距离、所在角度和在扫描方向上的位置。只跟尺寸和方向有关，算一次就够。
    private struct Grid {
        let width: Int, height: Int, scale: CGFloat
        var distance: [Float], angle: [Float], along: [Float]
    }

    private var grid: Grid?
    private var gridKey: (NSSize, CGFloat, CGFloat)?

    private func makeGrid(axis: Axis) -> Grid? {
        // 光本身是糊的，用半分辨率就够。
        let scale = max((window?.backingScaleFactor ?? 2) / 2, 1)
        if let grid, let key = gridKey, key.0 == bounds.size, key.1 == startAngle, key.2 == scale { return grid }
        let width = Int((bounds.width * scale).rounded(.up)), height = Int((bounds.height * scale).rounded(.up))
        guard width > 0, height > 0 else { return nil }
        let halfW = bounds.width / 2, halfH = bounds.height / 2
        let radius = min(cornerRadius, halfW, halfH)
        let ax = axis.to.x - axis.from.x, ay = axis.to.y - axis.from.y
        let length2 = max(ax * ax + ay * ay, 1)
        var result = Grid(width: width, height: height, scale: scale,
                          distance: .init(repeating: 0, count: width * height),
                          angle: .init(repeating: 0, count: width * height),
                          along: .init(repeating: 0, count: width * height))
        for row in 0..<height {
            // 位图第 0 行在最上面；换成以小窗中心为原点、向上为正的坐标。
            let py = halfH - (CGFloat(row) + 0.5) / scale
            for column in 0..<width {
                let px = (CGFloat(column) + 0.5) / scale - halfW
                let qx = abs(px) - (halfW - radius), qy = abs(py) - (halfH - radius)
                let outside = hypot(max(qx, 0), max(qy, 0)) + min(max(qx, qy), 0)
                let index = row * width + column
                result.distance[index] = Float(max(radius - outside, 0))
                result.angle[index] = Float(atan2(py, px))
                result.along[index] = Float(((px + bounds.midX - axis.from.x) * ax + (py + bounds.midY - axis.from.y) * ay) / length2)
            }
        }
        grid = result
        gridKey = (bounds.size, startAngle, scale)
        return result
    }

    /// 边缘光整张画成一张图：按角度取色（随 flow 转动），按到圆角矩形边的距离算亮度。
    /// Core Graphics 没有锥形渐变，叠描边又会出现一圈圈的台阶，逐像素算最平滑。
    /// 还在扫的时候，没扫到的部分是透明的。
    private func edgeImage(state: Frame, axis: Axis) -> CGImage? {
        guard let grid = makeGrid(axis: axis),
              let context = CGContext(data: nil, width: grid.width, height: grid.height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let data = context.data else { return nil }
        let pixels = data.bindMemory(to: UInt8.self, capacity: context.bytesPerRow * grid.height)
        let count = Self.wheel.count
        let rgb = Self.rgb
        let revealing = state.front < 1.07
        let flow = Float(state.flow)
        let turn = Float(count) / (2 * .pi)
        for row in 0..<grid.height {
            for column in 0..<grid.width {
                let index = row * grid.width + column
                var alpha = Self.edgeAlpha(distance: CGFloat(grid.distance[index]), width: state.width)
                if revealing { alpha *= Self.reveal(at: CGFloat(grid.along[index]), front: state.front) }
                let offset = row * context.bytesPerRow + column * 4
                guard alpha > 0.002 else { continue }
                var position = (grid.angle[index] - flow) * turn
                position = position.truncatingRemainder(dividingBy: Float(count))
                if position < 0 { position += Float(count) }
                let i = Int(position) % count, next = (i + 1) % count
                let f = CGFloat(position - position.rounded(.down))
                pixels[offset] = UInt8((rgb[i].0 * (1 - f) + rgb[next].0 * f) * alpha * 255)
                pixels[offset + 1] = UInt8((rgb[i].1 * (1 - f) + rgb[next].1 * f) * alpha * 255)
                pixels[offset + 2] = UInt8((rgb[i].2 * (1 - f) + rgb[next].2 * f) * alpha * 255)
                pixels[offset + 3] = UInt8(alpha * 255)
            }
        }
        return context.makeImage()
    }

    private static let rgb: [(CGFloat, CGFloat, CGFloat)] = wheel.map { color in
        let c = color.usingColorSpace(.sRGB) ?? color
        return (c.redComponent, c.greenComponent, c.blueComponent)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard isPlaying, let context = NSGraphicsContext.current?.cgContext else { return }
        let state = Self.frame(at: elapsed, reduceMotion: reduceMotion)
        guard state.intensity > 0.001 else { return }
        let axis = axis()
        let shape = CGPath(roundedRect: bounds, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil)
        let extend: CGGradientDrawingOptions = [.drawsBeforeStartLocation, .drawsAfterEndLocation]
        context.saveGState()
        defer { context.restoreGState() }
        context.addPath(shape)
        context.clip()

        // 1. 斜扫过小窗里面的彩色和前沿高光。
        if state.wash > 0.001 {
            context.saveGState()
            context.setAlpha(state.intensity)
            context.beginTransparencyLayer(auxiliaryInfo: nil)
            context.drawLinearGradient(rainbow(flow: state.flow), start: axis.across.0, end: axis.across.1, options: extend)
            context.setBlendMode(.destinationIn)
            context.drawLinearGradient(Self.mask { Self.washAlpha(at: $0, front: state.front, wash: state.wash) },
                                       start: axis.from, end: axis.to, options: extend)
            context.endTransparencyLayer()
            context.beginTransparencyLayer(auxiliaryInfo: nil)
            context.setFillColor(NSColor.white.cgColor)
            context.fill(bounds)
            context.setBlendMode(.destinationIn)
            context.drawLinearGradient(Self.mask { Self.shine(at: $0, front: state.front) * state.wash },
                                       start: axis.from, end: axis.to, options: extend)
            context.endTransparencyLayer()
            context.restoreGState()
        }

        // 2. 边缘光。
        if let edge = edgeImage(state: state, axis: axis) {
            context.setAlpha(state.intensity)
            context.draw(edge, in: bounds)
        }
    }
}
