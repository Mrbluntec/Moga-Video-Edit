import AppKit
import SwiftUI
let args = CommandLine.arguments
guard let src = NSImage(contentsOfFile: args[1]), let cg = src.cgImage(forProposedRect: nil, context: nil, hints: nil) else { fatalError("no image") }
let canvas = 1024
let ctx = CGContext(data: nil, width: canvas, height: canvas, bitsPerComponent: 8, bytesPerRow: 0,
                    space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
// Apple's macOS icon grid: an 824pt rounded square centred in a 1024pt canvas, with a soft drop shadow.
let box = CGRect(x: 100, y: 100, width: 824, height: 824)
let shape = Path(roundedRect: box, cornerRadius: 185.4, style: .continuous).cgPath
// "tile": the artwork is ALREADY a macOS tile (rounded square, its own rim and its own shadow), so it
// is only fitted into the grid, keeping its transparency. Otherwise the artwork is clipped to a new tile.
let isTile = args.count > 4 && args[4] == "tile"
// Full-bleed artwork fills the tile exactly; pass a third argument above 1 to enlarge art that sits small in its frame.
let scale: CGFloat = args.count > 3 ? CGFloat(Double(args[3]) ?? 1) : 1

if isTile {
    // The artwork is already a tile, so its transparent margins are cropped away (a centred square) and
    // what is left is fitted into the grid, keeping its own proportions and its transparency.
    let side = min(cg.width, cg.height)
    let cropped = cg.cropping(to: CGRect(x: (cg.width - side) / 2, y: (cg.height - side) / 2, width: side, height: side)) ?? cg
    let k = min(box.width / CGFloat(cropped.width), box.height / CGFloat(cropped.height)) * scale
    let w = CGFloat(cropped.width) * k, h = CGFloat(cropped.height) * k
    ctx.interpolationQuality = .high
    ctx.draw(cropped, in: CGRect(x: box.midX - w / 2, y: box.midY - h / 2, width: w, height: h))
} else {
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 20, color: CGColor(gray: 0, alpha: 0.35))
    ctx.addPath(shape)
    ctx.setFillColor(CGColor(gray: 0.055, alpha: 1))
    ctx.fillPath()
    ctx.restoreGState()
    ctx.addPath(shape)
    ctx.clip()
    ctx.interpolationQuality = .high
    let side = box.width * scale
    ctx.draw(cg, in: CGRect(x: box.midX - side / 2, y: box.midY - side / 2, width: side, height: side))
    // A thin glass highlight on the rim: brightest along the top edge, fading out down the sides,
    // with a faint return along the bottom. Still clipped to the tile, so only the inner half of the stroke shows.
    ctx.addPath(shape)
    ctx.setLineWidth(7)
    ctx.replacePathWithStrokedPath()
    ctx.clip()
    let rim = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB)!,
                         colors: [CGColor(gray: 1, alpha: 0.42), CGColor(gray: 1, alpha: 0.10), CGColor(gray: 1, alpha: 0.03), CGColor(gray: 1, alpha: 0.14)] as CFArray,
                         locations: [0, 0.22, 0.7, 1])!
    ctx.drawLinearGradient(rim, start: CGPoint(x: box.midX, y: box.maxY), end: CGPoint(x: box.midX, y: box.minY), options: [])
}
let out = NSBitmapImageRep(cgImage: ctx.makeImage()!)
try! out.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: args[2]))
