// WinBridge at dusk. Rendered directly at Finder and Dock sizes, without a GUI.
import AppKit

func color(_ hex: Int, _ alpha: CGFloat = 1) -> CGColor {
  func channel(_ shift: Int) -> CGFloat { CGFloat((hex >> shift) & 255) / 255 }
  return CGColor(srgbRed: channel(16), green: channel(8), blue: channel(0), alpha: alpha)
}

func render(_ pixels: Int) throws -> Data {
  let image = NSBitmapImageRep(
    bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8,
    samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
    bytesPerRow: 0, bitsPerPixel: 0)!
  let context = NSGraphicsContext(bitmapImageRep: image)!.cgContext
  let scale = CGFloat(pixels) / 1024
  context.translateBy(x: 0, y: CGFloat(pixels))
  context.scaleBy(x: scale, y: -scale)
  context.setLineCap(.round)
  context.setLineJoin(.round)
  let tiny = pixels <= 32

  func gradient(_ colors: [Int], from start: CGPoint, to end: CGPoint) {
    let shades = CGGradient(
      colorsSpace: CGColorSpace(name: CGColorSpace.sRGB)!,
      colors: colors.map { color($0) } as CFArray, locations: nil)!
    context.drawLinearGradient(
      shades, start: start, end: end, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
  }
  func fill(_ path: CGPath, _ colors: [Int], _ y: CGFloat, _ bottom: CGFloat) {
    context.saveGState()
    context.addPath(path)
    context.clip()
    gradient(colors, from: CGPoint(x: 512, y: y), to: CGPoint(x: 512, y: bottom))
    context.restoreGState()
  }
  func stroke(_ path: CGPath, _ width: CGFloat, _ ink: CGColor) {
    context.addPath(path)
    context.setStrokeColor(ink)
    context.setLineWidth(width)
    context.strokePath()
  }

  // Smooth, straight-sided outline in the standard 824-point artwork area.
  let tile = CGMutablePath()
  tile.move(to: CGPoint(x: 396, y: 100))
  for i in 0..<4 {
    let t = CGAffineTransform(translationX: 512, y: 512).rotated(by: CGFloat(i) * .pi / 2)
    tile.addLine(to: CGPoint(x: 116, y: -412), transform: t)
    tile.addCurve(
      to: CGPoint(x: 412, y: -116), control1: CGPoint(x: 361, y: -412),
      control2: CGPoint(x: 412, y: -361), transform: t)
  }
  tile.closeSubpath()
  context.saveGState()
  context.setShadow(
    offset: CGSize(width: 0, height: -12 * scale), blur: 23 * scale,
    color: color(0x081338, 0.32))
  context.addPath(tile)
  context.setFillColor(color(0x2639A4))
  context.fillPath()
  context.restoreGState()
  context.addPath(tile)
  context.clip()
  gradient(
    [0x1246C7, 0x5464FB, 0xA87DFC, 0xFF9C94], from: CGPoint(x: 480, y: 110),
    to: CGPoint(x: 575, y: 630))

  let sun = CGPath(ellipseIn: CGRect(x: 376, y: 313, width: 272, height: 272), transform: nil)
  context.saveGState()
  context.setShadow(offset: .zero, blur: 108 * scale, color: color(0xFFC673, 0.94))
  context.addPath(sun)
  context.setFillColor(color(0xFFECA1))
  context.fillPath()
  context.restoreGState()
  fill(sun, [0xFFFDC8, 0xFFD174, 0xFF9B67], 315, 565)

  // The shaded water and the reflection stay well below the deck.
  let bay = CGPath(rect: CGRect(x: 90, y: 609, width: 850, height: 330), transform: nil)
  fill(bay, [0x7C7CF3, 0x1569E3, 0x0740AE], 610, 924)
  for i in 0..<5 {
    let n = CGFloat(i)
    let line = CGRect(x: 370 + 23 * n, y: 650 + 35 * n, width: 284 - 46 * n, height: 16 - n)
    context.addPath(CGPath(roundedRect: line, cornerWidth: 8, cornerHeight: 8, transform: nil))
    context.setFillColor(color(0x69E8FF, 0.82 - n * 0.12))
    context.fillPath()
  }

  // Draw the two halves of a suspension bridge around the centre line.
  for mirror in [false, true] {
    context.saveGState()
    if mirror {
      context.translateBy(x: 1024, y: 0)
      context.scaleBy(x: -1, y: 1)
    }
    let pier = CGMutablePath()
    pier.move(to: CGPoint(x: 252, y: 727))
    pier.addLine(to: CGPoint(x: 263, y: 280))
    pier.addQuadCurve(to: CGPoint(x: 296, y: 248), control: CGPoint(x: 264, y: 248))
    pier.addLine(to: CGPoint(x: 310, y: 248))
    pier.addQuadCurve(to: CGPoint(x: 343, y: 280), control: CGPoint(x: 342, y: 248))
    pier.addLine(to: CGPoint(x: 354, y: 727))
    pier.addQuadCurve(to: CGPoint(x: 324, y: 757), control: CGPoint(x: 354, y: 757))
    pier.addLine(to: CGPoint(x: 282, y: 757))
    pier.addQuadCurve(to: CGPoint(x: 252, y: 727), control: CGPoint(x: 252, y: 757))
    context.saveGState()
    context.setShadow(
      offset: CGSize(width: 0, height: -15 * scale), blur: 20 * scale,
      color: color(0x13176D, 0.54))
    context.addPath(pier)
    context.setFillColor(color(0x2C52BC))
    context.fillPath()
    context.restoreGState()
    fill(pier, [0xFFFFFF, 0xE0F5FF, 0x94D7FF], 255, 750)

    let cable = CGMutablePath()
    cable.move(to: CGPoint(x: 70, y: 488))
    cable.addQuadCurve(to: CGPoint(x: 303, y: 309), control: CGPoint(x: 211, y: 453))
    cable.addQuadCurve(to: CGPoint(x: 512, y: 480), control: CGPoint(x: 400, y: 480))
    if !tiny {
      for (x, y) in [(163, 450), (222, 403), (395, 423), (457, 467)] {
        let drop = CGMutablePath()
        drop.move(to: CGPoint(x: x, y: y))
        drop.addLine(to: CGPoint(x: x, y: 594))
        stroke(drop, 14, color(0xFAFCFF, 0.90))
      }
    }
    stroke(cable, tiny ? 54 : 40, color(0xFFFFFF))
    context.restoreGState()
  }
  let deck = CGMutablePath()
  deck.move(to: CGPoint(x: 72, y: 615))
  deck.addQuadCurve(to: CGPoint(x: 952, y: 615), control: CGPoint(x: 512, y: 540))
  context.saveGState()
  context.setShadow(
    offset: CGSize(width: 0, height: -15 * scale), blur: 18 * scale,
    color: color(0x1E2771, 0.44))
  stroke(deck, tiny ? 85 : 70, color(0xFFFFFF))
  context.restoreGState()
  stroke(tile, 10, color(0xF9FFFF, 0.18))
  return image.representation(using: .png, properties: [:])!
}

guard CommandLine.arguments.count == 2 else {
  throw CocoaError(.fileWriteInvalidFileName)
}
let destination = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: false)
for base in [16, 32, 128, 256, 512] {
  for multiplier in [1, 2] {
    let suffix = multiplier == 1 ? "" : "@2x"
    let name = "icon_\(base)x\(base)\(suffix).png"
    try render(base * multiplier).write(to: destination.appendingPathComponent(name))
  }
}
