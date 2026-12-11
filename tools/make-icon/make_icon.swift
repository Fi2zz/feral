// 生成 AppIcon：浅色底 + 一只圆润的蓝鲸。
//
//   swift tools/make-icon/make_icon.swift [输出路径]
//
// 默认写到资源目录里的 1024×1024 PNG，sRGB、无 alpha 通道（App Store 的硬要求）。
//
// 鲸鱼的四条路径照着参考图（用户提供的 SVG，viewBox 0 0 1146 1024）录入，
// 只重排了配色和投影；改大小颜色都在下面几个常量里。

import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let side = 1024
let defaultOut = "Feral/Resources/Assets.xcassets/AppIcon.appiconset/AppIcon-1024.png"
let outPath = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : defaultOut

func rgb(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(
        srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
        green: CGFloat((hex >> 8) & 0xFF) / 255,
        blue: CGFloat(hex & 0xFF) / 255,
        alpha: alpha
    )
}

// noneSkipLast：字节是 RGBX，导出的 PNG 不带 alpha。
let space = CGColorSpace(name: CGColorSpace.sRGB)!
let ctx = CGContext(
    data: nil,
    width: side,
    height: side,
    bitsPerComponent: 8,
    bytesPerRow: 0,
    space: space,
    bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
)!
ctx.setAllowsAntialiasing(true)
ctx.setShouldAntialias(true)

// MARK: - SVG 路径

/// 只认 M/L/C/Z 这几种绝对或相对命令——参考图的路径数据里只有这些。
func svgPath(_ d: String) -> CGPath {
    let path = CGMutablePath()
    var cursor = CGPoint.zero
    var subpathStart = CGPoint.zero

    var command: Character = " "
    var numbers: [CGFloat] = []
    var buffer = ""

    func flushNumber() {
        if !buffer.isEmpty, let value = Double(buffer) {
            numbers.append(CGFloat(value))
        }
        buffer = ""
    }

    func apply(_ command: Character, _ values: [CGFloat]) {
        var i = 0
        func next() -> CGFloat {
            defer { i += 1 }
            return i < values.count ? values[i] : 0
        }

        switch command {
        case "M", "m":
            while i + 1 < values.count {
                var p = CGPoint(x: next(), y: next())
                if command == "m" { p.x += cursor.x; p.y += cursor.y }
                if i == 2 || path.isEmpty {
                    path.move(to: p)
                    subpathStart = p
                } else {
                    path.addLine(to: p)
                }
                cursor = p
            }
        case "L", "l":
            while i + 1 < values.count {
                var p = CGPoint(x: next(), y: next())
                if command == "l" { p.x += cursor.x; p.y += cursor.y }
                path.addLine(to: p)
                cursor = p
            }
        case "C", "c":
            while i + 5 < values.count {
                var c1 = CGPoint(x: next(), y: next())
                var c2 = CGPoint(x: next(), y: next())
                var p = CGPoint(x: next(), y: next())
                if command == "c" {
                    c1.x += cursor.x; c1.y += cursor.y
                    c2.x += cursor.x; c2.y += cursor.y
                    p.x += cursor.x; p.y += cursor.y
                }
                path.addCurve(to: p, control1: c1, control2: c2)
                cursor = p
            }
        case "Z", "z":
            path.closeSubpath()
            cursor = subpathStart
        default:
            break
        }
    }

    for ch in d {
        if ch.isLetter {
            flushNumber()
            if !numbers.isEmpty || command == "Z" || command == "z" {
                apply(command, numbers)
            }
            numbers = []
            command = ch
        } else if ch == "-" || ch == "+" {
            flushNumber()
            buffer.append(ch)
        } else if ch == "." || ch.isNumber || ch == "e" || ch == "E" {
            buffer.append(ch)
        } else {
            flushNumber()
        }
    }
    flushNumber()
    apply(command, numbers)

    return path
}

// MARK: - 底色

// 上白下浅蓝，像透光的水面。
let tile = CGGradient(
    colorsSpace: space,
    colors: [rgb(0xFFFFFF), rgb(0xE6F0FF)] as CFArray,
    locations: [0, 1]
)!
ctx.drawLinearGradient(
    tile,
    start: CGPoint(x: 512, y: 1024),
    end: CGPoint(x: 512, y: 0),
    options: []
)

// 鲸鱼背后的柔光，留住一点水面反光。
let glow = CGGradient(
    colorsSpace: space,
    colors: [rgb(0xCFE4FF, 0.55), rgb(0xCFE4FF, 0)] as CFArray,
    locations: [0, 1]
)!
ctx.drawRadialGradient(
    glow,
    startCenter: CGPoint(x: 560, y: 600),
    startRadius: 0,
    endCenter: CGPoint(x: 560, y: 600),
    endRadius: 560,
    options: []
)

// MARK: - 鲸鱼

let whalePaths: [(String, UInt32)] = [
    (
        "M998.4 141.913043c-26.713043-23.930435-55.652174-44.521739-86.817391-60.660869-36.173913-18.921739-73.46087-32.834783-113.530435-41.182609-34.504348-7.234783-69.565217-11.130435-104.626087-9.460869-42.852174 2.226087-84.034783 10.017391-124.66087 24.486956-35.06087 12.8-68.452174 28.93913-100.173913 49.530435-22.817391 15.026087-45.078261 31.165217-64.556521 50.086956-109.078261 105.73913-220.93913 267.686957-218.156522 428.52174-4.452174 38.956522 7.791304 120.765217 13.913043 144.13913 10.573913 42.852174 25.6 84.034783 48.417392 123.547826 5.008696-15.582609 8.904348-30.052174 14.469565-44.521739 6.678261-18.921739 15.582609-36.730435 25.6-53.982609 25.6-41.73913 61.217391-68.452174 111.860869-72.904348 37.286957-3.33913 72.904348 2.226087 109.078261 8.904348 49.530435 9.46087 98.504348 21.704348 148.591305 27.269566 32.834783 3.895652 65.113043 5.565217 98.504347 3.33913 86.26087-5.565217 161.947826-37.286957 229.843479-88.486957 165.843478-125.773913 161.947826-354.504348 12.243478-488.626087z m-260.452174 421.843479c-27.826087 0-50.086957-23.373913-50.086956-51.756522 0-27.826087 22.817391-51.2 50.643478-50.643478 28.382609 0 51.2 22.817391 51.756522 51.2 0 28.93913-22.817391 51.756522-52.313044 51.2z",
        0x1D6BFF
    ),
    (
        "M370.086957 455.234783c-37.286957-21.147826-79.582609-33.391304-125.773914-33.391305-81.808696 0-154.713043 38.956522-200.904347 99.06087 28.93913 22.817391 65.113043 40.626087 106.295652 46.747826 99.06087 15.582609 182.53913-71.791304 220.382609-112.417391z",
        0x0B57D6
    ),
    (
        "M602.156522 885.982609c-30.052174-30.608696-67.895652-53.982609-111.304348-66.226087-78.469565-22.26087-159.165217-5.008696-220.382609 40.069565 21.704348 29.495652 51.756522 56.765217 89.043478 74.017391 91.269565 42.295652 195.33913-18.921739 242.643479-47.860869z",
        0x5AA6FF
    ),
    (
        "M427.965217 1001.182609c-23.373913-1.669565-55.095652-6.678261-80.695652-21.704348-45.634783-27.269565-67.33913-52.313043-76.8-120.208696 23.373913-2.782609 49.530435-1.113043 74.573913 9.46087 60.104348 24.486957 75.686957 97.391304 82.921739 132.452174z",
        0x0F5FE0
    ),
]

// 参考图的 viewBox 是 1146×1024。这里按实测的图形外框（含翼尖和肚皮那几块）
// 等比缩放，并把外框中心对到画面中心；SVG 是 y 向下的，平移后再翻 y。
let artBox = CGRect(x: 48, y: -27, width: 1097, height: 1087)
let artScale = 800.0 / artBox.width
let originX = 512 - artBox.midX * artScale
let originY = 512 + artBox.midY * artScale

// 先把鲸鱼画到一张带 alpha 的离屏图里，再一次性贴回来：
// 这样投影是整只鲸鱼外轮廓投的一次，不会在每个色块交界处再来一圈。
let whaleCtx = CGContext(
    data: nil,
    width: side,
    height: side,
    bitsPerComponent: 8,
    bytesPerRow: 0,
    space: space,
    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
)!
whaleCtx.setAllowsAntialiasing(true)
whaleCtx.setShouldAntialias(true)
whaleCtx.translateBy(x: originX, y: originY)
whaleCtx.scaleBy(x: artScale, y: -artScale)
for (d, hex) in whalePaths {
    whaleCtx.setFillColor(rgb(hex))
    whaleCtx.addPath(svgPath(d))
    whaleCtx.fillPath()
}

ctx.saveGState()
ctx.setShadow(
    offset: CGSize(width: 0, height: -6),
    blur: 22,
    color: rgb(0x0B3A78, 0.12)
)
ctx.draw(whaleCtx.makeImage()!, in: CGRect(x: 0, y: 0, width: side, height: side))
ctx.restoreGState()

// MARK: - 导出

let image = ctx.makeImage()!
let url = URL(fileURLWithPath: outPath)
try? FileManager.default.createDirectory(
    at: url.deletingLastPathComponent(), withIntermediateDirectories: true
)
guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
    FileHandle.standardError.write("无法创建 PNG 输出：\(outPath)\n".data(using: .utf8)!)
    exit(1)
}
CGImageDestinationAddImage(dest, image, nil)
guard CGImageDestinationFinalize(dest) else {
    FileHandle.standardError.write("写入 PNG 失败：\(outPath)\n".data(using: .utf8)!)
    exit(1)
}
print("wrote \(outPath) (\(side)×\(side), sRGB, no alpha)")
