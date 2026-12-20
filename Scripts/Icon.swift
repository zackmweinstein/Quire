import AppKit
import CoreText

// Draw in a 1024 pt coordinate system with the standard macOS icon inset.
let output = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
let space = CGColorSpace(name: CGColorSpace.sRGB)!
func rgb(_ code: Int, _ alpha: CGFloat = 1) -> CGColor {
    let colors = [16, 8, 0].map { CGFloat((code >> $0) & 255) / 255 }
    return CGColor(colorSpace: space, components: colors + [alpha])!
}

func tile() -> CGPath {
    let path = CGMutablePath()
    path.move(to: CGPoint(x: 512, y: 100))
    for i in 0..<4 {
        let t = CGAffineTransform(translationX: 512, y: 512)
            .rotated(by: CGFloat(i) * .pi / 2)
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: x, y: y).applying(t)
        }
        path.addLine(to: p(129, -412))
        path.addCurve(to: p(350, -350), control1: p(255, -412), control2: p(303, -397))
        path.addCurve(to: p(412, -129), control1: p(397, -303), control2: p(412, -255))
        path.addLine(to: p(412, 0))
    }
    path.closeSubpath()
    return path
}

func draw(_ c: CGContext, pixels: Int) {
    let scale = CGFloat(pixels) / 1024
    c.scaleBy(x: scale, y: scale)
    let plate = tile()
    c.saveGState()
    c.setShadow(offset: CGSize(width: 0, height: -13 * scale),
                blur: 21 * scale, color: rgb(0x180D07, 0.32))
    c.setFillColor(rgb(0x262320))
    c.addPath(plate)
    c.fillPath()
    c.restoreGState()
    c.addPath(plate)
    c.clip()
    func gradient(_ a: Int, _ b: Int, from: CGFloat, to: CGFloat) {
        let ramp = CGGradient(colorsSpace: space, colors: [rgb(a), rgb(b)] as CFArray,
                              locations: [0, 1])!
        c.drawLinearGradient(ramp, start: CGPoint(x: 512, y: from),
                             end: CGPoint(x: 512, y: to),
                             options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    }
    gradient(0x4A423D, 0x211F1E, from: 924, to: 100)
    c.setLineWidth(6)
    c.setStrokeColor(rgb(0xFFF6E9, 0.22))
    c.addPath(plate)
    c.strokePath()

    let font = CTFontCreateWithName("Baskerville-SemiBoldItalic" as CFString, 680, nil)
    var character: UniChar = 81
    var glyph: CGGlyph = 0
    CTFontGetGlyphsForCharacters(font, &character, &glyph, 1)
    let q = CTFontCreatePathForGlyph(font, glyph, nil)!
    let box = q.boundingBoxOfPath
    let factor: CGFloat = (pixels <= 32 ? 650 : 593) / box.height
    var transform = CGAffineTransform(translationX: 513, y: 493)
        .scaledBy(x: factor, y: factor)
        .translatedBy(x: -box.midX, y: -box.midY)
    let mark = q.copy(using: &transform)!
    c.saveGState()
    c.setShadow(offset: CGSize(width: 0, height: -6 * scale),
                blur: 7 * scale, color: rgb(0x1B0D06, 0.30))
    c.addPath(mark)
    c.setFillColor(rgb(0xF1D6B6))
    c.fillPath()
    c.restoreGState()
    c.addPath(mark)
    c.clip()
    gradient(0xFFF9E9, 0xF3DDC2, from: 800, to: 345)
    c.clip(to:CGRect(x:0,y:0,width:1024,height:342))
    gradient(0xF9AD78, 0xD86A3D, from: 344, to: 190)
}

for points in [16, 32, 128, 256, 512] {
    for resolution in [1, 2] {
        let pixels = points * resolution
        let canvas = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8,
            bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        draw(canvas, pixels: pixels)
        let bitmap = NSBitmapImageRep(cgImage: canvas.makeImage()!)
        let name = "icon_\(points)x\(points)" + (resolution == 2 ? "@2x" : "") + ".png"
        try bitmap.representation(using: .png, properties: [:])!.write(to: output.appendingPathComponent(name))
    }
}

// Package the native PNG icon elements without relying on a WindowServer.
func element(_ signature:String,_ contents:Data) -> Data {
    var block = Data(signature.utf8)
    var length = UInt32(contents.count + 8).bigEndian
    withUnsafeBytes(of:&length) { block.append(contentsOf:$0) }
    block.append(contents)
    return block
}
var body = Data()
for (id,name) in [("icp4","16x16"),("icp5","32x32"),("icp6","32x32@2x"),
                  ("ic07","128x128"),("ic08","256x256"),("ic09","512x512"),
                  ("ic10","512x512@2x"),("ic11","16x16@2x"),("ic12","32x32@2x"),
                  ("ic13","128x128@2x"),("ic14","256x256@2x")] {
    body.append(element(id,try Data(contentsOf:output.appendingPathComponent("icon_\(name).png"))))
}
try element("icns",body).write(to:URL(fileURLWithPath:CommandLine.arguments[2]))
