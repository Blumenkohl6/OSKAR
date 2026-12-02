import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

// Rendert OSKARs App-Icon: eine Kugel aus blau glühenden Punkten (wie der Schwarm in der App).
// Aufruf: swift render.swift <ausgabeordner>

let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "."

struct RNG { var s: UInt64; mutating func next() -> Double { s = s &* 6364136223846793005 &+ 1442695040888963407; return Double(s >> 11) / Double(1 << 53) } }

func render(size: Int, macStyle: Bool) -> CGImage {
    let S = CGFloat(size)
    let cs = CGColorSpace(name: CGColorSpace.displayP3)!
    let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                        bitmapInfo: (macStyle ? CGImageAlphaInfo.premultipliedLast : CGImageAlphaInfo.noneSkipLast).rawValue)!
    ctx.interpolationQuality = .high

    // Mac: abgerundetes Quadrat mit Rand (Big-Sur-Raster: 824/1024 Fläche), iOS: volle Fläche (System rundet ab)
    let inset: CGFloat = macStyle ? S * 100 / 1024 : 0
    let rect = CGRect(x: inset, y: inset, width: S - 2 * inset, height: S - 2 * inset)
    let W = rect.width
    if macStyle {
        let path = CGPath(roundedRect: rect, cornerWidth: W * 0.2237, cornerHeight: W * 0.2237, transform: nil)
        // dezenter Schatten
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -S * 0.012), blur: S * 0.03, color: CGColor(gray: 0, alpha: 0.45))
        ctx.addPath(path); ctx.setFillColor(CGColor(gray: 0, alpha: 1)); ctx.fillPath()
        ctx.restoreGState()
        ctx.addPath(path); ctx.clip()
    }

    // Hintergrund: tiefes Nachtblau, zur Mitte hin leicht aufgehellt
    let bg = CGGradient(colorsSpace: cs, colors: [
        CGColor(colorSpace: cs, components: [0.035, 0.075, 0.19, 1])!,
        CGColor(colorSpace: cs, components: [0.012, 0.02, 0.06, 1])!,
    ] as CFArray, locations: [0, 1])!
    let c = CGPoint(x: rect.midX, y: rect.midY)
    ctx.drawRadialGradient(bg, startCenter: c, startRadius: 0, endCenter: c, endRadius: W * 0.75, options: [.drawsAfterEndLocation])

    // Lichtkern
    let core = CGGradient(colorsSpace: cs, colors: [
        CGColor(colorSpace: cs, components: [0.25, 0.55, 1, 0.55])!,
        CGColor(colorSpace: cs, components: [0.15, 0.35, 0.9, 0.18])!,
        CGColor(colorSpace: cs, components: [0.1, 0.25, 0.8, 0])!,
    ] as CFArray, locations: [0, 0.45, 1])!
    ctx.drawRadialGradient(core, startCenter: c, startRadius: 0, endCenter: c, endRadius: W * 0.45, options: [])

    // Punkte auf einer leicht organisch verformten Kugel
    let n = 300
    let golden = Double.pi * (3 - sqrt(5))
    var rng = RNG(s: 42)
    let tiltX = 0.42, tiltY = -0.55
    var dots: [(x: Double, y: Double, z: Double, b: Double)] = []
    for i in 0..<n {
        let y = 1 - Double(i) / Double(n - 1) * 2
        let r = sqrt(max(0, 1 - y * y))
        let th = golden * Double(i)
        var p = (x: cos(th) * r, y: y, z: sin(th) * r)
        // sanfte Verformung + individuelle Schale
        let deform = 1 + 0.06 * sin(p.x * 2.1 + 0.7) * cos(p.y * 1.7 - 0.3)
        let shell = 0.86 + rng.next() * 0.26
        let k = deform * shell
        p = (p.x * k, p.y * k, p.z * k)
        // Neigung, damit die Kugel räumlich wirkt
        let y1 = p.y * cos(tiltX) - p.z * sin(tiltX), z1 = p.y * sin(tiltX) + p.z * cos(tiltX)
        let x2 = p.x * cos(tiltY) + z1 * sin(tiltY), z2 = -p.x * sin(tiltY) + z1 * cos(tiltY)
        dots.append((x2, y1, z2, 0.55 + 0.45 * rng.next()))
    }
    dots.sort { $0.z < $1.z }

    let radius = W * 0.30
    let focal = 3.2
    ctx.setBlendMode(.plusLighter)
    let glow = CGGradient(colorsSpace: cs, colors: [
        CGColor(colorSpace: cs, components: [0.45, 0.75, 1, 0.85])!,
        CGColor(colorSpace: cs, components: [0.12, 0.42, 1, 0.3])!,
        CGColor(colorSpace: cs, components: [0.08, 0.3, 1, 0])!,
    ] as CFArray, locations: [0, 0.35, 1])!
    for d in dots {
        let persp = focal / (focal - d.z)
        let px = c.x + CGFloat(d.x * persp) * radius
        let py = c.y + CGFloat(d.y * persp) * radius
        let depth = (d.z + 1.2) / 2.4
        let bright = d.b * (0.3 + 0.7 * depth)

        let g = W * 0.03 * CGFloat(persp * (0.7 + bright * 0.5))
        ctx.saveGState()
        ctx.setAlpha(CGFloat(bright))
        ctx.drawRadialGradient(glow, startCenter: CGPoint(x: px, y: py), startRadius: 0,
                               endCenter: CGPoint(x: px, y: py), endRadius: g, options: [])
        ctx.restoreGState()

        let dot = W * 0.0058 * CGFloat(persp * (0.75 + bright * 0.45))
        ctx.setFillColor(CGColor(colorSpace: cs, components: [0.82, 0.93, 1, CGFloat(min(1, bright * 1.1))])!)
        ctx.fillEllipse(in: CGRect(x: px - dot, y: py - dot, width: dot * 2, height: dot * 2))
    }
    return ctx.makeImage()!
}

func save(_ img: CGImage, _ name: String) {
    let url = URL(fileURLWithPath: out).appendingPathComponent(name)
    let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, img, nil)
    CGImageDestinationFinalize(dest)
    print("geschrieben:", url.path)
}

save(render(size: 1024, macStyle: false), "AppIcon-iOS-1024.png")
save(render(size: 1024, macStyle: true), "AppIcon-Mac-1024.png")
save(render(size: 512, macStyle: true), "AppIcon-Mac-512.png")
