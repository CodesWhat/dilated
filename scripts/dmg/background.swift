import AppKit

func fail(_ message: String, status: Int32 = 1) -> Never {
  FileHandle.standardError.write(Data("background: \(message)\n".utf8))
  exit(status)
}

let arguments = CommandLine.arguments
guard arguments.count == 6, let appX = Double(arguments[3]), let appsX = Double(arguments[4]),
  let iconY = Double(arguments[5])
else { fail("usage: background OUTPUT FONT APP_X APPS_X ICON_Y", status: 2) }
let output = URL(fileURLWithPath: arguments[1])
let fontURL = URL(fileURLWithPath: arguments[2])
guard
  let descriptors = CTFontManagerCreateFontDescriptorsFromURL(fontURL as CFURL)
    as? [CTFontDescriptor], let descriptor = descriptors.first
else { fail("can't load the headline font at \(fontURL.path)") }
let font = CTFontCreateWithFontDescriptor(descriptor, 44, nil)

let width = 660
let height = 400
func color(_ hex: Int, alpha: CGFloat = 1) -> NSColor {
  NSColor(
    srgbRed: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255,
    blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
}
let paper = color(0xF1ECDC)
let ink = color(0x29251C)
let yellow = color(0xFFDF24)

for scale in [1, 2] {
  guard
    let context = CGContext(
      data: nil, width: width * scale, height: height * scale, bitsPerComponent: 8, bytesPerRow: 0,
      space: CGColorSpace(name: CGColorSpace.sRGB)!,
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
  else { fail("can't create the bitmap") }
  context.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
  NSGraphicsContext.saveGraphicsState()
  NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
  paper.setFill()
  NSBezierPath(rect: NSRect(x: 0, y: 0, width: width, height: height)).fill()

  let panel = NSRect(x: 0, y: 0, width: width, height: height).insetBy(dx: 11, dy: 11)
  NSColor.white.setFill()
  NSBezierPath(roundedRect: panel, xRadius: 14, yRadius: 14).fill()
  let edge = NSBezierPath(
    roundedRect: panel.insetBy(dx: -0.5, dy: -0.5), xRadius: 14.5, yRadius: 14.5)
  color(0x29251C, alpha: 0.10).setStroke()
  edge.stroke()

  let headline = CTLineCreateWithAttributedString(
    NSAttributedString(
      string: "Drag Dilated to Applications",
      attributes: [.font: font, .foregroundColor: ink]))
  let headlineWidth = CTLineGetTypographicBounds(headline, nil, nil, nil)
  context.textPosition = CGPoint(
    x: (Double(width) - headlineWidth) / 2, y: Double(height) - 86)
  CTLineDraw(headline, context)

  // Icon centres are in Finder coordinates, measured from the top.
  let centre = NSPoint(x: (appX + appsX) / 2, y: Double(height) - iconY)
  let capsule = NSRect(x: centre.x - 48, y: centre.y - 22, width: 96, height: 44)
  yellow.setFill()
  NSBezierPath(roundedRect: capsule, xRadius: 22, yRadius: 22).fill()
  let outline = NSBezierPath(
    roundedRect: capsule.insetBy(dx: 0.75, dy: 0.75), xRadius: 21.25, yRadius: 21.25)
  outline.lineWidth = 1.5
  ink.setStroke()
  outline.stroke()

  func point(_ x: CGFloat, _ y: CGFloat) -> NSPoint {
    NSPoint(x: centre.x + (x - 12) * 1.25, y: centre.y - (y - 12) * 1.25)
  }
  let arrow = NSBezierPath()
  arrow.lineWidth = 3.25
  arrow.lineCapStyle = .round
  arrow.lineJoinStyle = .round
  arrow.move(to: point(3, 12))
  arrow.line(to: point(20, 12))
  arrow.move(to: point(14, 6))
  arrow.line(to: point(20, 12))
  arrow.line(to: point(14, 18))
  arrow.stroke()

  NSGraphicsContext.restoreGraphicsState()
  guard let image = context.makeImage() else { fail("can't create the image") }
  let bitmap = NSBitmapImageRep(cgImage: image)
  bitmap.size = NSSize(width: width, height: height)
  let name = scale == 1 ? "background.png" : "background@2x.png"
  try bitmap.representation(using: .png, properties: [:])!.write(
    to: output.appendingPathComponent(name))
}
