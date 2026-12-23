import Foundation
import UIKit
import CoreGraphics
import CoreText

/// 段评图标 SVG 模板渲染器（Phase 9）：离线、零依赖的 SVG 子集光栅化。
///
/// 支持元素：`svg / g / path / circle / ellipse / rect / line / polyline / polygon / text / tspan`；
/// 支持属性：`viewBox / fill / stroke / stroke-width / stroke-linecap / stroke-linejoin / opacity /
/// fill-opacity / stroke-opacity / transform(translate/scale/rotate/matrix) / font-size / font-family /
/// text-anchor / x / y / cx / cy / r / rx / ry / width / height / points / d`；
/// 颜色：`#rgb / #rrggbb / #rrggbbaa / rgb() / rgba() / 常用命名色 / currentColor`（映射到图标着色）。
/// 模板中的 `{{count}}` 会被替换为评论数。
public enum ReviewIconSVGRenderer {
    /// 并发安全的图标位图缓存（NSCache 自身线程安全；上限 128 项）。
    private final class ImageCache: @unchecked Sendable {
        private let cache = NSCache<NSString, UIImage>()

        init() {
            cache.countLimit = 128
        }

        func image(forKey key: NSString) -> UIImage? { cache.object(forKey: key) }
        func insert(_ image: UIImage, forKey key: NSString) { cache.setObject(image, forKey: key) }
        func removeAll() { cache.removeAllObjects() }
    }

    private static let cache = ImageCache()

    /// 清空缓存（测试/内存告警时调用）。
    public static func clearCache() { cache.removeAll() }

    /// 替换 `{{count}}` 占位符。
    public static func expand(template: String, count: Int) -> String {
        template.replacingOccurrences(of: "{{count}}", with: "\(count)")
    }

    /// 将模板渲染为指定尺寸的位图；模板为空/非法/不含 svg 根节点时返回 nil（由调用方回退内置图标）。
    public static func render(template: String, count: Int, color: UIColor, size: CGSize) -> UIImage? {
        let trimmed = template.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, size.width > 0, size.height > 0 else { return nil }
        let key = "\(count)|\(size.width)x\(size.height)|\(color.description)|\(trimmed)" as NSString
        if let cached = cache.image(forKey: key) { return cached }
        let svg = expand(template: trimmed, count: count)
        guard let root = parse(svg), root.name == "svg" else { return nil }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 3
        format.opaque = false
        let renderer = UIGraphicsImageRenderer(size: size, format: format)
        let image = renderer.image { context in
            let cg = context.cgContext
            let viewBox = parseNumbers(root.attrs["viewBox"] ?? "").prefix(4).map { CGFloat($0) }
            let box: CGRect
            if viewBox.count == 4, viewBox[2] > 0, viewBox[3] > 0 {
                box = CGRect(x: viewBox[0], y: viewBox[1], width: viewBox[2], height: viewBox[3])
            } else {
                let w = CGFloat(parseNumbers(root.attrs["width"] ?? "").first ?? 24)
                let h = CGFloat(parseNumbers(root.attrs["height"] ?? "").first ?? 24)
                box = CGRect(x: 0, y: 0, width: max(1, w), height: max(1, h))
            }
            let scale = min(size.width / box.width, size.height / box.height)
            cg.translateBy(x: (size.width - box.width * scale) / 2, y: (size.height - box.height * scale) / 2)
            cg.scaleBy(x: scale, y: scale)
            cg.translateBy(x: -box.minX, y: -box.minY)
            var state = State(color: color)
            state.merge(root.attrs)
            // 根节点自身也可能带 fill 等属性；其坐标不绘制，只作为默认样式
            for child in root.children {
                draw(child, in: cg, state: state)
            }
        }
        cache.insert(image, forKey: key)
        return image
    }

    // MARK: - Style state

    private struct State {
        var color: UIColor
        var fill: UIColor? = UIColor.black
        var stroke: UIColor? = nil
        var strokeWidth: CGFloat = 1
        var opacity: CGFloat = 1
        var fillOpacity: CGFloat = 1
        var strokeOpacity: CGFloat = 1
        var fontSize: CGFloat = 16
        var fontFamily: String?
        var textAnchor: String = "start"
        var transform: CGAffineTransform = .identity

        init(color: UIColor) {
            self.color = color
        }

        mutating func merge(_ attrs: [String: String]) {
            if let raw = attrs["fill"] {
                if raw.lowercased() == "none" { fill = nil } else if let c = parseColor(raw, current: color) { fill = c }
            }
            if let raw = attrs["stroke"] {
                if raw.lowercased() == "none" { stroke = nil } else if let c = parseColor(raw, current: color) { stroke = c }
            }
            if let v = attrs["stroke-width"].flatMap({ Double($0.trimmingCharacters(in: .whitespaces)) }) { strokeWidth = CGFloat(v) }
            if let v = attrs["opacity"].flatMap({ Double($0) }) { opacity *= CGFloat(v) }
            if let v = attrs["fill-opacity"].flatMap({ Double($0) }) { fillOpacity *= CGFloat(v) }
            if let v = attrs["stroke-opacity"].flatMap({ Double($0) }) { strokeOpacity *= CGFloat(v) }
            if let v = attrs["font-size"].flatMap({ parseLength($0) }) { fontSize = v }
            if let v = attrs["font-family"] { fontFamily = v }
            if let v = attrs["text-anchor"] { textAnchor = v }
            if let v = attrs["transform"] { transform = parseTransform(v).concatenating(transform) }
        }
    }

    // MARK: - Drawing

    private static func draw(_ node: SVGNode, in cg: CGContext, state parent: State) {
        var state = parent
        state.merge(node.attrs)
        switch node.name {
        case "g", "svg":
            for child in node.children { draw(child, in: cg, state: state) }
        case "path":
            guard let d = node.attrs["d"], let path = parsePath(d) else { return }
            paint(path, in: cg, state: state)
        case "circle":
            let cx = num(node.attrs["cx"]), cy = num(node.attrs["cy"]), r = num(node.attrs["r"])
            guard r > 0 else { return }
            let rect = CGRect(x: cx - r, y: cy - r, width: r * 2, height: r * 2)
            paint(CGPath(ellipseIn: rect, transform: nil), in: cg, state: state)
        case "ellipse":
            let cx = num(node.attrs["cx"]), cy = num(node.attrs["cy"]), rx = num(node.attrs["rx"]), ry = num(node.attrs["ry"])
            guard rx > 0, ry > 0 else { return }
            let rect = CGRect(x: cx - rx, y: cy - ry, width: rx * 2, height: ry * 2)
            paint(CGPath(ellipseIn: rect, transform: nil), in: cg, state: state)
        case "rect":
            let x = num(node.attrs["x"]), y = num(node.attrs["y"])
            let w = num(node.attrs["width"]), h = num(node.attrs["height"])
            guard w > 0, h > 0 else { return }
            let rx = num(node.attrs["rx"]), ry = num(node.attrs["ry"])
            let rect = CGRect(x: x, y: y, width: w, height: h)
            let radius = min(rx > 0 ? rx : ry, min(w, h) / 2)
            let path = radius > 0
                ? CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
                : CGPath(rect: rect, transform: nil)
            paint(path, in: cg, state: state)
        case "line":
            let path = CGMutablePath()
            path.move(to: CGPoint(x: num(node.attrs["x1"]), y: num(node.attrs["y1"])))
            path.addLine(to: CGPoint(x: num(node.attrs["x2"]), y: num(node.attrs["y2"])))
            paint(path, in: cg, state: state)
        case "polyline", "polygon":
            let values = parseNumbers(node.attrs["points"] ?? "")
            guard values.count >= 4 else { return }
            let path = CGMutablePath()
            path.move(to: CGPoint(x: values[0], y: values[1]))
            var index = 2
            while index + 1 < values.count {
                path.addLine(to: CGPoint(x: values[index], y: values[index + 1]))
                index += 2
            }
            if node.name == "polygon" { path.closeSubpath() }
            paint(path, in: cg, state: state)
        case "text":
            drawText(node, in: cg, state: state)
        default:
            for child in node.children { draw(child, in: cg, state: state) }
        }
    }

    private static func paint(_ path: CGPath, in cg: CGContext, state: State) {
        var transform = state.transform
        let transformed = path.copy(using: &transform) ?? path
        cg.saveGState()
        if let fill = state.fill {
            cg.addPath(transformed)
            cg.setFillColor(fill.withAlphaComponent(state.opacity * state.fillOpacity).cgColor)
            if state.stroke != nil { cg.fillPath(using: .winding) } else { cg.fillPath() }
        }
        if let stroke = state.stroke {
            cg.addPath(transformed)
            cg.setStrokeColor(stroke.withAlphaComponent(state.opacity * state.strokeOpacity).cgColor)
            cg.setLineWidth(state.strokeWidth)
            cg.setLineCap(.round)
            cg.setLineJoin(.round)
            cg.strokePath()
        }
        cg.restoreGState()
    }

    private static func drawText(_ node: SVGNode, in cg: CGContext, state: State) {
        let text = (node.text + node.children.map(\.text).joined()).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, let fill = state.fill else { return }
        let x = num(node.attrs["x"])
        let y = num(node.attrs["y"])
        let font = UIFont.systemFont(ofSize: state.fontSize, weight: .bold)
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: fill.withAlphaComponent(state.opacity * state.fillOpacity)
        ]
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes))
        let width = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
        var anchorX = x
        switch state.textAnchor {
        case "middle": anchorX -= width / 2
        case "end": anchorX -= width
        default: break
        }
        cg.saveGState()
        cg.textMatrix = .identity
        cg.concatenate(state.transform)
        cg.textPosition = CGPoint(x: anchorX, y: y)
        CTLineDraw(line, cg)
        cg.restoreGState()
    }

    // MARK: - Transform

    private static func parseTransform(_ raw: String) -> CGAffineTransform {
        var result = CGAffineTransform.identity
        let pattern = "([a-zA-Z]+)\\s*\\(([^)]*)\\)"
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return result }
        let ns = raw as NSString
        for match in regex.matches(in: raw, range: NSRange(location: 0, length: ns.length)) {
            let name = ns.substring(with: match.range(at: 1)).lowercased()
            let args = parseNumbers(ns.substring(with: match.range(at: 2)))
            let t: CGAffineTransform
            switch name {
            case "translate":
                t = CGAffineTransform(translationX: args.first ?? 0, y: args.count > 1 ? args[1] : 0)
            case "scale":
                let sx = args.first ?? 1
                let sy = args.count > 1 ? args[1] : sx
                t = CGAffineTransform(scaleX: sx, y: sy)
            case "rotate":
                let angle = (args.first ?? 0) * .pi / 180
                if args.count >= 3 {
                    t = CGAffineTransform(translationX: args[1], y: args[2])
                        .rotated(by: angle)
                        .translatedBy(x: -args[1], y: -args[2])
                } else {
                    t = CGAffineTransform(rotationAngle: angle)
                }
            case "matrix":
                if args.count >= 6 {
                    t = CGAffineTransform(a: args[0], b: args[1], c: args[2], d: args[3], tx: args[4], ty: args[5])
                } else {
                    t = .identity
                }
            default:
                t = .identity
            }
            result = t.concatenating(result)
        }
        return result
    }

    // MARK: - Path parsing

    private static func parsePath(_ d: String) -> CGPath? {
        let tokens = tokenize(d)
        guard !tokens.isEmpty else { return nil }
        let path = CGMutablePath()
        var index = 0
        var command: Character = "M"
        var current = CGPoint.zero
        var start = CGPoint.zero
        var lastControl: CGPoint?
        var lastCommand: Character = " "

        func nextNumber() -> CGFloat? {
            guard index < tokens.count, let value = Double(tokens[index]) else { return nil }
            index += 1
            return CGFloat(value)
        }
        func isCommand(_ token: String) -> Bool {
            token.count == 1 && token.first.map { "MmLlHhVvCcSsQqTtAaZz".contains($0) } == true
        }

        while index < tokens.count {
            if isCommand(tokens[index]) {
                command = Character(tokens[index])
                index += 1
                if command == "Z" || command == "z" {
                    path.closeSubpath()
                    current = start
                    lastControl = nil
                    lastCommand = command
                    continue
                }
            }
            switch command {
            case "M", "m":
                guard let x = nextNumber(), let y = nextNumber() else { return path }
                let point = command == "m" ? CGPoint(x: current.x + x, y: current.y + y) : CGPoint(x: x, y: y)
                path.move(to: point)
                current = point
                start = point
                // 后续隐式坐标按 L 处理
                command = command == "m" ? "l" : "L"
                lastControl = nil
            case "L", "l":
                guard let x = nextNumber(), let y = nextNumber() else { return path }
                let point = command == "l" ? CGPoint(x: current.x + x, y: current.y + y) : CGPoint(x: x, y: y)
                path.addLine(to: point)
                current = point
                lastControl = nil
            case "H", "h":
                guard let x = nextNumber() else { return path }
                let point = CGPoint(x: command == "h" ? current.x + x : x, y: current.y)
                path.addLine(to: point)
                current = point
                lastControl = nil
            case "V", "v":
                guard let y = nextNumber() else { return path }
                let point = CGPoint(x: current.x, y: command == "v" ? current.y + y : y)
                path.addLine(to: point)
                current = point
                lastControl = nil
            case "C", "c":
                guard let x1 = nextNumber(), let y1 = nextNumber(), let x2 = nextNumber(), let y2 = nextNumber(),
                      let x = nextNumber(), let y = nextNumber() else { return path }
                let relative = command == "c"
                let c1 = relative ? CGPoint(x: current.x + x1, y: current.y + y1) : CGPoint(x: x1, y: y1)
                let c2 = relative ? CGPoint(x: current.x + x2, y: current.y + y2) : CGPoint(x: x2, y: y2)
                let p = relative ? CGPoint(x: current.x + x, y: current.y + y) : CGPoint(x: x, y: y)
                path.addCurve(to: p, control1: c1, control2: c2)
                lastControl = c2
                current = p
            case "S", "s":
                guard let x2 = nextNumber(), let y2 = nextNumber(), let x = nextNumber(), let y = nextNumber() else { return path }
                let relative = command == "s"
                let reflected = (lastCommand == "C" || lastCommand == "c" || lastCommand == "S" || lastCommand == "s")
                    ? CGPoint(x: 2 * current.x - (lastControl?.x ?? current.x), y: 2 * current.y - (lastControl?.y ?? current.y))
                    : current
                let c2 = relative ? CGPoint(x: current.x + x2, y: current.y + y2) : CGPoint(x: x2, y: y2)
                let p = relative ? CGPoint(x: current.x + x, y: current.y + y) : CGPoint(x: x, y: y)
                path.addCurve(to: p, control1: reflected, control2: c2)
                lastControl = c2
                current = p
            case "Q", "q":
                guard let x1 = nextNumber(), let y1 = nextNumber(), let x = nextNumber(), let y = nextNumber() else { return path }
                let relative = command == "q"
                let control = relative ? CGPoint(x: current.x + x1, y: current.y + y1) : CGPoint(x: x1, y: y1)
                let p = relative ? CGPoint(x: current.x + x, y: current.y + y) : CGPoint(x: x, y: y)
                path.addQuadCurve(to: p, control: control)
                lastControl = control
                current = p
            case "T", "t":
                guard let x = nextNumber(), let y = nextNumber() else { return path }
                let relative = command == "t"
                let control = (lastCommand == "Q" || lastCommand == "q" || lastCommand == "T" || lastCommand == "t")
                    ? CGPoint(x: 2 * current.x - (lastControl?.x ?? current.x), y: 2 * current.y - (lastControl?.y ?? current.y))
                    : current
                let p = relative ? CGPoint(x: current.x + x, y: current.y + y) : CGPoint(x: x, y: y)
                path.addQuadCurve(to: p, control: control)
                lastControl = control
                current = p
            case "A", "a":
                guard let rx = nextNumber(), let ry = nextNumber(), let rotation = nextNumber(),
                      let largeArc = nextNumber(), let sweep = nextNumber(),
                      let x = nextNumber(), let y = nextNumber() else { return path }
                let relative = command == "a"
                let p = relative ? CGPoint(x: current.x + x, y: current.y + y) : CGPoint(x: x, y: y)
                appendArc(to: path, from: current, to: p, rx: rx, ry: ry, rotation: rotation,
                          largeArc: largeArc != 0, sweep: sweep != 0)
                current = p
                lastControl = nil
            default:
                index += 1
                continue
            }
            lastCommand = command
        }
        return path
    }

    /// SVG 椭圆弧（A/a）→ 三次贝塞尔近似。
    private static func appendArc(
        to path: CGMutablePath, from p0: CGPoint, to p1: CGPoint,
        rx rxIn: CGFloat, ry ryIn: CGFloat, rotation: CGFloat, largeArc: Bool, sweep: Bool
    ) {
        let rx = abs(rxIn), ry = abs(ryIn)
        if rx < 1e-6 || ry < 1e-6 || (abs(p0.x - p1.x) < 1e-9 && abs(p0.y - p1.y) < 1e-9) {
            path.addLine(to: p1)
            return
        }
        let phi = rotation * .pi / 180
        let cosPhi = cos(phi), sinPhi = sin(phi)
        let dx = (p0.x - p1.x) / 2, dy = (p0.y - p1.y) / 2
        let x1p = cosPhi * dx + sinPhi * dy
        let y1p = -sinPhi * dx + cosPhi * dy
        let lambda = (x1p * x1p) / (rx * rx) + (y1p * y1p) / (ry * ry)
        var rx2 = rx, ry2 = ry
        if lambda > 1 {
            let s = sqrt(lambda)
            rx2 *= s
            ry2 *= s
        }
        let sign: CGFloat = (largeArc != sweep) ? 1 : -1
        let numerator = max(0, rx2 * rx2 * ry2 * ry2 - rx2 * rx2 * y1p * y1p - ry2 * ry2 * x1p * x1p)
        let denominator = rx2 * rx2 * y1p * y1p + ry2 * ry2 * x1p * x1p
        let coef = sign * sqrt(denominator > 0 ? numerator / denominator : 0)
        let cxp = coef * (rx2 * y1p / ry2)
        let cyp = coef * -(ry2 * x1p / rx2)
        let cx = cosPhi * cxp - sinPhi * cyp + (p0.x + p1.x) / 2
        let cy = sinPhi * cxp + cosPhi * cyp + (p0.y + p1.y) / 2
        func angle(_ ux: CGFloat, _ uy: CGFloat, _ vx: CGFloat, _ vy: CGFloat) -> CGFloat {
            let dot = ux * vx + uy * vy
            let len = sqrt((ux * ux + uy * uy) * (vx * vx + vy * vy))
            guard len > 0 else { return 0 }
            let cosValue = max(-1, min(1, dot / len))
            let signValue: CGFloat = (ux * vy - uy * vx) < 0 ? -1 : 1
            return signValue * acos(cosValue)
        }
        let theta1 = angle(1, 0, (x1p - cxp) / rx2, (y1p - cyp) / ry2)
        var delta = angle((x1p - cxp) / rx2, (y1p - cyp) / ry2, (-x1p - cxp) / rx2, (-y1p - cyp) / ry2)
        if !sweep && delta > 0 { delta -= 2 * .pi }
        if sweep && delta < 0 { delta += 2 * .pi }
        let segments = max(1, Int(ceil(abs(delta) / (.pi / 2))))
        let step = delta / CGFloat(segments)
        let k = 4 / 3 * tan(step / 4)
        var t = theta1
        for _ in 0..<segments {
            let t2 = t + step
            func point(_ angle: CGFloat) -> CGPoint {
                let x = rx2 * cos(angle), y = ry2 * sin(angle)
                return CGPoint(x: cosPhi * x - sinPhi * y + cx, y: sinPhi * x + cosPhi * y + cy)
            }
            func derivative(_ angle: CGFloat) -> CGPoint {
                let x = -rx2 * sin(angle), y = ry2 * cos(angle)
                return CGPoint(x: cosPhi * x - sinPhi * y, y: sinPhi * x + cosPhi * y)
            }
            let pStart = point(t), pEnd = point(t2)
            let dStart = derivative(t), dEnd = derivative(t2)
            let c1 = CGPoint(x: pStart.x + k * dStart.x, y: pStart.y + k * dStart.y)
            let c2 = CGPoint(x: pEnd.x - k * dEnd.x, y: pEnd.y - k * dEnd.y)
            path.addCurve(to: pEnd, control1: c1, control2: c2)
            t = t2
        }
    }

    private static func tokenize(_ d: String) -> [String] {
        let pattern = "[MmLlHhVvCcSsQqTtAaZz]|[-+]?(?:\\d+\\.?\\d*|\\.\\d+)(?:[eE][-+]?\\d+)?"
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let ns = d as NSString
        return regex.matches(in: d, range: NSRange(location: 0, length: ns.length)).map { ns.substring(with: $0.range) }
    }

    // MARK: - Helpers

    private static func num(_ raw: String?) -> CGFloat {
        guard let raw else { return 0 }
        return CGFloat(Double(raw.trimmingCharacters(in: .whitespaces)) ?? 0)
    }

    private static func parseLength(_ raw: String) -> CGFloat? {
        let trimmed = raw.trimmingCharacters(in: .whitespaces).lowercased()
            .replacingOccurrences(of: "px", with: "")
            .replacingOccurrences(of: "pt", with: "")
        return Double(trimmed).map { CGFloat($0) }
    }

    private static func parseNumbers(_ raw: String) -> [CGFloat] {
        let pattern = "[-+]?(?:\\d+\\.?\\d*|\\.\\d+)(?:[eE][-+]?\\d+)?"
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let ns = raw as NSString
        return regex.matches(in: raw, range: NSRange(location: 0, length: ns.length))
            .compactMap { Double(ns.substring(with: $0.range)).map { CGFloat($0) } }
    }

    private static let namedColors: [String: UInt32] = [
        "black": 0x000000, "white": 0xFFFFFF, "red": 0xFF0000, "green": 0x008000, "blue": 0x0000FF,
        "gray": 0x808080, "grey": 0x808080, "orange": 0xFFA500, "yellow": 0xFFFF00, "purple": 0x800080,
        "pink": 0xFFC0CB, "brown": 0xA52A2A, "cyan": 0x00FFFF, "magenta": 0xFF00FF, "transparent": 0x00000000
    ]

    private static func parseColor(_ raw: String, current: UIColor) -> UIColor? {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if value == "currentcolor" { return current }
        if let hex = namedColors[value] {
            if value == "transparent" { return UIColor.clear }
            return UIColor(
                red: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255, alpha: 1
            )
        }
        if value.hasPrefix("#") {
            let digits = String(value.dropFirst())
            var int: UInt64 = 0
            guard Scanner(string: digits).scanHexInt64(&int) else { return nil }
            switch digits.count {
            case 3:
                let r = CGFloat((int >> 8) & 0xF) / 15, g = CGFloat((int >> 4) & 0xF) / 15, b = CGFloat(int & 0xF) / 15
                return UIColor(red: r, green: g, blue: b, alpha: 1)
            case 6:
                return UIColor(
                    red: CGFloat((int >> 16) & 0xFF) / 255, green: CGFloat((int >> 8) & 0xFF) / 255,
                    blue: CGFloat(int & 0xFF) / 255, alpha: 1
                )
            case 8:
                return UIColor(
                    red: CGFloat((int >> 24) & 0xFF) / 255, green: CGFloat((int >> 16) & 0xFF) / 255,
                    blue: CGFloat((int >> 8) & 0xFF) / 255, alpha: CGFloat(int & 0xFF) / 255
                )
            default:
                return nil
            }
        }
        if value.hasPrefix("rgb") {
            let numbers = parseNumbers(value)
            guard numbers.count >= 3 else { return nil }
            return UIColor(
                red: numbers[0] / 255, green: numbers[1] / 255, blue: numbers[2] / 255,
                alpha: numbers.count >= 4 ? numbers[3] : 1
            )
        }
        return nil
    }

    // MARK: - XML parsing

    private final class SVGNode {
        let name: String
        var attrs: [String: String]
        var children: [SVGNode] = []
        var text: String = ""
        init(name: String, attrs: [String: String]) {
            self.name = name
            self.attrs = attrs
        }
    }

    private final class ParserDelegate: NSObject, XMLParserDelegate {
        var root: SVGNode?
        var stack: [SVGNode] = []

        func parser(
            _ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
            qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]
        ) {
            let name = elementName.contains(":") ? String(elementName.split(separator: ":").last ?? "") : elementName
            let node = SVGNode(name: name.lowercased(), attrs: attributeDict)
            if let parent = stack.last {
                parent.children.append(node)
            } else if root == nil {
                root = node
            }
            stack.append(node)
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            stack.last?.text += string
        }

        func parser(
            _ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?
        ) {
            if !stack.isEmpty { stack.removeLast() }
        }
    }

    private static func parse(_ svg: String) -> SVGNode? {
        guard let data = svg.data(using: .utf8) else { return nil }
        let delegate = ParserDelegate()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.shouldProcessNamespaces = false
        parser.shouldResolveExternalEntities = false
        guard parser.parse() else { return nil }
        return delegate.root
    }
}
