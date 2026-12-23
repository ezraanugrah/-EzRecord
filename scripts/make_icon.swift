// Turns Resources/icon-source.webp (the icon on a white background) into a macOS .iconset:
// the white around the rounded square becomes transparent, and the artwork is placed on
// Apple's 1024 px icon grid (824 px body, with room for a soft shadow).
//
// Usage: swift scripts/make_icon.swift <source image> <output .iconset folder>
import AppKit
import CoreGraphics
import ImageIO

let args = CommandLine.arguments
guard args.count == 3 else {
    print("usage: make_icon.swift <source> <out.iconset>")
    exit(1)
}
let sourceURL = URL(fileURLWithPath: args[1])
let outDir = URL(fileURLWithPath: args[2], isDirectory: true)

guard let src = CGImageSourceCreateWithURL(sourceURL as CFURL, nil),
      let image = CGImageSourceCreateImageAtIndex(src, 0, nil) else {
    print("cannot read \(sourceURL.path)")
    exit(1)
}

let w = image.width, h = image.height
var pixels = [UInt8](repeating: 0, count: w * h * 4)
let space = CGColorSpace(name: CGColorSpace.sRGB)!
let ctx = CGContext(data: &pixels, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                    space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))

func lum(_ i: Int) -> Double {
    0.299 * Double(pixels[i]) + 0.587 * Double(pixels[i + 1]) + 0.114 * Double(pixels[i + 2])
}
func spread(_ i: Int) -> Int {
    let r = Int(pixels[i]), g = Int(pixels[i + 1]), b = Int(pixels[i + 2])
    return max(r, g, b) - min(r, g, b)
}

// Colour of the dark body, sampled inside the left edge, halfway down.
var bodyR = 0.0, bodyG = 0.0, bodyB = 0.0, n = 0.0
for y in (h / 2 - 20)...(h / 2 + 20) {
    for x in (w / 8)...(w / 8 + 40) {
        let i = (y * w + x) * 4
        bodyR += Double(pixels[i]); bodyG += Double(pixels[i + 1]); bodyB += Double(pixels[i + 2]); n += 1
    }
}
bodyR /= n; bodyG /= n; bodyB /= n
let bodyLum = 0.299 * bodyR + 0.587 * bodyG + 0.114 * bodyB

// Flood fill the light, grey background from the image border.
var outside = [Bool](repeating: false, count: w * h)
var stack: [Int] = []
func consider(_ x: Int, _ y: Int) {
    guard x >= 0, y >= 0, x < w, y < h else { return }
    let p = y * w + x
    if outside[p] { return }
    let i = p * 4
    if lum(i) > bodyLum + 12 && spread(i) < 40 {
        outside[p] = true
        stack.append(p)
    }
}
for x in 0..<w { consider(x, 0); consider(x, h - 1) }
for y in 0..<h { consider(0, y); consider(w - 1, y) }
while let p = stack.popLast() {
    let x = p % w, y = p / w
    consider(x + 1, y); consider(x - 1, y); consider(x, y + 1); consider(x, y - 1)
}

// Background → transparent; anti-aliased edge → body colour with partial alpha.
var minX = w, minY = h, maxX = 0, maxY = 0
for p in 0..<(w * h) {
    let i = p * 4
    var alpha = 1.0
    if outside[p] {
        alpha = max(0, min(1, (255 - lum(i)) / (255 - bodyLum)))
        pixels[i] = UInt8(bodyR * alpha)
        pixels[i + 1] = UInt8(bodyG * alpha)
        pixels[i + 2] = UInt8(bodyB * alpha)
        pixels[i + 3] = UInt8(alpha * 255)
    }
    if alpha > 0.05 {
        let x = p % w, y = p / w
        minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
    }
}

let cleaned = ctx.makeImage()!
let side = max(maxX - minX + 1, maxY - minY + 1)
let cropRect = CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1)
// makeImage() rows start at the top, so the crop uses top-left coordinates.
let cropped = cleaned.cropping(to: cropRect)!
print("body colour: \(Int(bodyR)),\(Int(bodyG)),\(Int(bodyB))  artwork: \(Int(cropRect.width))x\(Int(cropRect.height)) (side \(side))")

func render(size: Int) -> Data {
    let canvas = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                           space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    canvas.interpolationQuality = .high
    let scale = CGFloat(size) / 1024
    let body = 824 * scale
    let rect = CGRect(x: (CGFloat(size) - body) / 2, y: (CGFloat(size) - body) / 2 + 6 * scale, width: body, height: body)
    if size >= 64 {
        canvas.setShadow(offset: CGSize(width: 0, height: -10 * scale), blur: 22 * scale,
                         color: CGColor(gray: 0, alpha: 0.35))
    }
    canvas.draw(cropped, in: rect)
    let out = canvas.makeImage()!
    let rep = NSBitmapImageRep(cgImage: out)
    return rep.representation(using: .png, properties: [:])!
}

try? FileManager.default.removeItem(at: outDir)
try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
let sizes: [(String, Int)] = [
    ("icon_16x16", 16), ("icon_16x16@2x", 32),
    ("icon_32x32", 32), ("icon_32x32@2x", 64),
    ("icon_128x128", 128), ("icon_128x128@2x", 256),
    ("icon_256x256", 256), ("icon_256x256@2x", 512),
    ("icon_512x512", 512), ("icon_512x512@2x", 1024),
]
for (name, size) in sizes {
    try render(size: size).write(to: outDir.appendingPathComponent("\(name).png"))
}
print("wrote \(outDir.path)")
