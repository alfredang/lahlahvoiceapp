import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

// Renders the LahLah Voice icon in the LahLah family style (same paper, white disc and ember ring
// as LahLah Video, Drama, Plan and PDF): a microphone in the ring, centred.
// Usage: swift scripts/make_icon.swift <output.png> [--rounded]
// App Store icons must be opaque and square. The macOS icon gets its own rounded shape.

let arguments = CommandLine.arguments
let output = URL(fileURLWithPath: arguments[1])
let rounded = arguments.contains("--rounded")
let size = 1024
let side = CGFloat(size)

let space = CGColorSpace(name: CGColorSpace.sRGB)!
let alpha: CGImageAlphaInfo = rounded ? .premultipliedLast : .noneSkipLast
let context = CGContext(
    data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0, space: space,
    bitmapInfo: alpha.rawValue)!

func color(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor {
    CGColor(colorSpace: space, components: [r, g, b, a])!
}

let ink = color(0.11, 0.106, 0.098)
let ember = color(0.91, 0.455, 0.231)

if rounded {
    // macOS icon grid: 824pt shape centred in the 1024pt canvas.
    let inset: CGFloat = 100
    let rect = CGRect(x: inset, y: inset, width: side - 2 * inset, height: side - 2 * inset)
    context.addPath(CGPath(roundedRect: rect, cornerWidth: 185, cornerHeight: 185, transform: nil))
    context.clip()
}

// Background: warm paper.
let background = CGGradient(
    colorsSpace: space,
    colors: [color(0.985, 0.978, 0.958), color(0.925, 0.912, 0.878)] as CFArray,
    locations: [0, 1])!
context.drawLinearGradient(
    background, start: CGPoint(x: 0, y: side), end: CGPoint(x: side, y: 0), options: [])

// Everything below is drawn on a 1024 grid, scaled down to fit the macOS shape.
if rounded {
    context.translateBy(x: side / 2, y: side / 2)
    context.scaleBy(x: 0.8, y: 0.8)
    context.translateBy(x: -side / 2, y: -side / 2)
}

let ringCentre = CGPoint(x: 512, y: 512)
let ringRadius: CGFloat = 390

// The white disc, with a soft shadow.
context.saveGState()
context.setShadow(offset: CGSize(width: 0, height: -20), blur: 56, color: color(0, 0, 0, 0.2))
context.setFillColor(color(1, 1, 1))
context.addArc(center: ringCentre, radius: ringRadius, startAngle: 0, endAngle: .pi * 2, clockwise: false)
context.fillPath()
context.restoreGState()

// The ember ring.
context.setStrokeColor(ember)
context.setLineWidth(52)
context.addArc(center: ringCentre, radius: ringRadius - 26, startAngle: 0, endAngle: .pi * 2, clockwise: false)
context.strokePath()

// The microphone, centred: an ember capsule in an ink cradle, on a stem and a foot. The ember and ink
// pairing is the one LahLah Plan and PDF use.
context.setFillColor(ember)
let capsule = CGRect(x: ringCentre.x - 84, y: ringCentre.y - 66, width: 168, height: 300)
context.addPath(CGPath(roundedRect: capsule, cornerWidth: 84, cornerHeight: 84, transform: nil))
context.fillPath()
context.setStrokeColor(ink)
context.setLineWidth(44)
context.setLineCap(.round)
let cradleCentre = CGPoint(x: ringCentre.x, y: ringCentre.y + 14)
context.addArc(center: cradleCentre, radius: 152, startAngle: 0, endAngle: .pi, clockwise: true)
context.strokePath()
context.move(to: CGPoint(x: ringCentre.x, y: cradleCentre.y - 152))
context.addLine(to: CGPoint(x: ringCentre.x, y: ringCentre.y - 212))
context.move(to: CGPoint(x: ringCentre.x - 86, y: ringCentre.y - 212))
context.addLine(to: CGPoint(x: ringCentre.x + 86, y: ringCentre.y - 212))
context.strokePath()

let image = context.makeImage()!
let destination = CGImageDestinationCreateWithURL(output as CFURL, UTType.png.identifier as CFString, 1, nil)!
CGImageDestinationAddImage(destination, image, nil)
CGImageDestinationFinalize(destination)
print("Wrote \(output.path)")
