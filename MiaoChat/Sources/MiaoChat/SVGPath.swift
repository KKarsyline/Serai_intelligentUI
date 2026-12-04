import SwiftUI

/// 把 SVG path 的 `d` 字符串解析成 SwiftUI `Path`，按 viewBox 等比缩放到目标 frame。
/// 用于把 Pencil 图纸里的矢量图标 path 直接搬进来（避免找不到对应 SF Symbol）。
/// 支持命令：M/m L/l H/h V/v C/c S/s Q/q T/t Z/z（绝对/相对），含命令省略时的隐式重复。
struct SVGPath: Shape {
    let d: String
    var viewBox: CGFloat = 24

    func path(in rect: CGRect) -> Path {
        let raw = SVGPathParser(d).parse()
        let scale = min(rect.width, rect.height) / viewBox
        let transform = CGAffineTransform(scaleX: scale, y: scale)
            .concatenating(CGAffineTransform(translationX: rect.minX, y: rect.minY))
        return raw.applying(transform)
    }
}

private enum SVGToken {
    case cmd(Character)
    case num(CGFloat)
}

// SVG 椭圆弧（endpoint → center 转换，W3C F.6.5），用三次贝塞尔分段逼近，方向由角度采样保证、无 clockwise 歧义。
private func svgArc(_ path: inout Path, from p0: CGPoint, to p1: CGPoint, rx rxIn: CGFloat, ry ryIn: CGFloat, xRotDeg: CGFloat, largeArc: Bool, sweep: Bool) {
    var rx = abs(rxIn), ry = abs(ryIn)
    if rx == 0 || ry == 0 { path.addLine(to: p1); return }
    let phi = xRotDeg * .pi / 180
    let cosP = cos(phi), sinP = sin(phi)
    let dx = (p0.x - p1.x) / 2, dy = (p0.y - p1.y) / 2
    let x1p = cosP * dx + sinP * dy
    let y1p = -sinP * dx + cosP * dy
    let lambda = (x1p * x1p) / (rx * rx) + (y1p * y1p) / (ry * ry)
    if lambda > 1 { let s = lambda.squareRoot(); rx *= s; ry *= s }
    var num = rx * rx * ry * ry - rx * rx * y1p * y1p - ry * ry * x1p * x1p
    if num < 0 { num = 0 }
    let den = rx * rx * y1p * y1p + ry * ry * x1p * x1p
    var co = den == 0 ? 0 : (num / den).squareRoot()
    if largeArc == sweep { co = -co }
    let cxp = co * (rx * y1p / ry)
    let cyp = co * (-ry * x1p / rx)
    let cx = cosP * cxp - sinP * cyp + (p0.x + p1.x) / 2
    let cy = sinP * cxp + cosP * cyp + (p0.y + p1.y) / 2

    func angle(_ ux: CGFloat, _ uy: CGFloat, _ vx: CGFloat, _ vy: CGFloat) -> CGFloat {
        let dot = ux * vx + uy * vy
        let len = (ux * ux + uy * uy).squareRoot() * (vx * vx + vy * vy).squareRoot()
        var a = len == 0 ? 0 : acos(min(1, max(-1, dot / len)))
        if ux * vy - uy * vx < 0 { a = -a }
        return a
    }
    let uX = (x1p - cxp) / rx, uY = (y1p - cyp) / ry
    let vX = (-x1p - cxp) / rx, vY = (-y1p - cyp) / ry
    let theta1 = angle(1, 0, uX, uY)
    var dTheta = angle(uX, uY, vX, vY)
    if !sweep && dTheta > 0 { dTheta -= 2 * .pi }
    if sweep && dTheta < 0 { dTheta += 2 * .pi }

    let segs = max(1, Int(ceil(abs(dTheta) / (.pi / 2))))
    let delta = dTheta / CGFloat(segs)
    let t = 4.0 / 3.0 * tan(delta / 4)
    var ang = theta1
    func onArc(_ a: CGFloat) -> CGPoint {
        let ex = rx * cos(a), ey = ry * sin(a)
        return CGPoint(x: cosP * ex - sinP * ey + cx, y: sinP * ex + cosP * ey + cy)
    }
    func deriv(_ a: CGFloat) -> CGVector {
        let ex = -rx * sin(a), ey = ry * cos(a)
        return CGVector(dx: cosP * ex - sinP * ey, dy: sinP * ex + cosP * ey)
    }
    for _ in 0..<segs {
        let a2 = ang + delta
        let e1 = onArc(ang), e2 = onArc(a2)
        let d1 = deriv(ang), d2 = deriv(a2)
        let c1 = CGPoint(x: e1.x + t * d1.dx, y: e1.y + t * d1.dy)
        let c2 = CGPoint(x: e2.x - t * d2.dx, y: e2.y - t * d2.dy)
        path.addCurve(to: e2, control1: c1, control2: c2)
        ang = a2
    }
}

private struct SVGPathParser {
    private let tokens: [SVGToken]

    init(_ d: String) {
        tokens = SVGPathParser.tokenize(Array(d))
    }

    private static func tokenize(_ s: [Character]) -> [SVGToken] {
        var tokens: [SVGToken] = []
        var i = 0
        let n = s.count
        while i < n {
            let c = s[i]
            if c == " " || c == "," || c == "\n" || c == "\t" || c == "\r" {
                i += 1; continue
            }
            if c.isLetter {
                tokens.append(.cmd(c)); i += 1; continue
            }
            // 解析一个数字（含正负号、小数、科学计数）
            var str = ""
            if c == "-" || c == "+" { str.append(c); i += 1 }
            var seenDot = false
            while i < n {
                let d = s[i]
                if d.isNumber {
                    str.append(d); i += 1
                } else if d == "." {
                    if seenDot { break }
                    seenDot = true; str.append(d); i += 1
                } else if d == "e" || d == "E" {
                    str.append(d); i += 1
                    if i < n && (s[i] == "-" || s[i] == "+") { str.append(s[i]); i += 1 }
                } else {
                    break
                }
            }
            if let v = Double(str) { tokens.append(.num(CGFloat(v))) }
        }
        return tokens
    }

    func parse() -> Path {
        var path = Path()
        var cur = CGPoint.zero
        var startP = CGPoint.zero
        var prevCtrl: CGPoint? = nil
        var lastCmd: Character = " "
        var idx = 0

        func num() -> CGFloat {
            guard idx < tokens.count, case .num(let v) = tokens[idx] else { return 0 }
            idx += 1
            return v
        }
        func hasNum() -> Bool {
            guard idx < tokens.count, case .num = tokens[idx] else { return false }
            return true
        }
        func reflect() -> CGPoint {
            guard let p = prevCtrl else { return cur }
            return CGPoint(x: 2 * cur.x - p.x, y: 2 * cur.y - p.y)
        }

        while idx < tokens.count {
            var cmd: Character
            if case .cmd(let c) = tokens[idx] {
                cmd = c; idx += 1
            } else {
                // 省略命令字母 → 隐式重复（M/m 后续点视为 L/l）
                cmd = lastCmd == "M" ? "L" : (lastCmd == "m" ? "l" : lastCmd)
            }

            switch cmd {
            case "M":
                cur = CGPoint(x: num(), y: num()); startP = cur; path.move(to: cur); prevCtrl = nil
            case "m":
                cur = CGPoint(x: cur.x + num(), y: cur.y + num()); startP = cur; path.move(to: cur); prevCtrl = nil
            case "L":
                cur = CGPoint(x: num(), y: num()); path.addLine(to: cur); prevCtrl = nil
            case "l":
                cur = CGPoint(x: cur.x + num(), y: cur.y + num()); path.addLine(to: cur); prevCtrl = nil
            case "H":
                cur.x = num(); path.addLine(to: cur); prevCtrl = nil
            case "h":
                cur.x += num(); path.addLine(to: cur); prevCtrl = nil
            case "V":
                cur.y = num(); path.addLine(to: cur); prevCtrl = nil
            case "v":
                cur.y += num(); path.addLine(to: cur); prevCtrl = nil
            case "Q":
                let ctrl = CGPoint(x: num(), y: num())
                cur = CGPoint(x: num(), y: num())
                path.addQuadCurve(to: cur, control: ctrl); prevCtrl = ctrl
            case "q":
                let ctrl = CGPoint(x: cur.x + num(), y: cur.y + num())
                cur = CGPoint(x: cur.x + num(), y: cur.y + num())
                path.addQuadCurve(to: cur, control: ctrl); prevCtrl = ctrl
            case "T":
                let ctrl = reflect()
                cur = CGPoint(x: num(), y: num())
                path.addQuadCurve(to: cur, control: ctrl); prevCtrl = ctrl
            case "t":
                let ctrl = reflect()
                cur = CGPoint(x: cur.x + num(), y: cur.y + num())
                path.addQuadCurve(to: cur, control: ctrl); prevCtrl = ctrl
            case "C":
                let c1 = CGPoint(x: num(), y: num())
                let c2 = CGPoint(x: num(), y: num())
                cur = CGPoint(x: num(), y: num())
                path.addCurve(to: cur, control1: c1, control2: c2); prevCtrl = c2
            case "c":
                let c1 = CGPoint(x: cur.x + num(), y: cur.y + num())
                let c2 = CGPoint(x: cur.x + num(), y: cur.y + num())
                cur = CGPoint(x: cur.x + num(), y: cur.y + num())
                path.addCurve(to: cur, control1: c1, control2: c2); prevCtrl = c2
            case "S":
                let c1 = reflect()
                let c2 = CGPoint(x: num(), y: num())
                cur = CGPoint(x: num(), y: num())
                path.addCurve(to: cur, control1: c1, control2: c2); prevCtrl = c2
            case "s":
                let c1 = reflect()
                let c2 = CGPoint(x: cur.x + num(), y: cur.y + num())
                cur = CGPoint(x: cur.x + num(), y: cur.y + num())
                path.addCurve(to: cur, control1: c1, control2: c2); prevCtrl = c2
            case "A":
                let rx = num(), ry = num(), rot = num(), large = num() != 0, sweep = num() != 0
                let end = CGPoint(x: num(), y: num())
                svgArc(&path, from: cur, to: end, rx: rx, ry: ry, xRotDeg: rot, largeArc: large, sweep: sweep)
                cur = end; prevCtrl = nil
            case "a":
                let rx = num(), ry = num(), rot = num(), large = num() != 0, sweep = num() != 0
                let end = CGPoint(x: cur.x + num(), y: cur.y + num())
                svgArc(&path, from: cur, to: end, rx: rx, ry: ry, xRotDeg: rot, largeArc: large, sweep: sweep)
                cur = end; prevCtrl = nil
            case "Z", "z":
                path.closeSubpath(); cur = startP; prevCtrl = nil
            default:
                // 未知命令：吞掉一个数字防死循环
                if hasNum() { _ = num() }
            }
            lastCmd = cmd
        }
        return path
    }
}
