// PROTOTYPE, throwaway. Makes the fake cloud's files and the images MEGA would hold for them. Every file's
// content says CONTENT, and every MEGA image carries a band naming what it is (THUMB 200, PREVIEW 1000,
// WEBP THUMB 240...), so a screenshot of Finder shows which one it drew. Run by build.sh, outside the sandbox.
// Usage: mkassets <out dir> (expects <out dir>/clip.frame.png and big-movie.frame.png from ffmpeg).
import CoreGraphics
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers

let out = URL(fileURLWithPath: CommandLine.arguments[1])
let rgb = CGColorSpace(name: CGColorSpace.sRGB)!

func context(_ w: Int, _ h: Int) -> CGContext {
    CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: rgb,
              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
}

func text(_ s: String, in c: CGContext, x: CGFloat, y: CGFloat, size: CGFloat, color: CGColor) {
    let font = CTFontCreateWithName("Helvetica-Bold" as CFString, size, nil)
    let attr = NSAttributedString(string: s, attributes: [
        NSAttributedString.Key(kCTFontAttributeName as String): font,
        NSAttributedString.Key(kCTForegroundColorAttributeName as String): color,
    ])
    let line = CTLineCreateWithAttributedString(attr)
    c.textPosition = CGPoint(x: x, y: y)
    CTLineDraw(line, c)
}

/// A photo-like picture: a diagonal gradient in the given hue, a disc, and the label in large letters.
func photo(_ w: Int, _ h: Int, hue: CGFloat, label: String, alpha: Bool = false) -> CGImage {
    let c = context(w, h)
    let a = CGColor(colorSpace: rgb, components: hsb(hue, 0.7, 0.95) + [1])!
    let b = CGColor(colorSpace: rgb, components: hsb(hue + 0.15, 0.8, 0.45) + [1])!
    if alpha {
        c.clear(CGRect(x: 0, y: 0, width: w, height: h))
    } else {
        let g = CGGradient(colorsSpace: rgb, colors: [a, b] as CFArray, locations: [0, 1])!
        c.drawLinearGradient(g, start: .zero, end: CGPoint(x: w, y: h), options: [])
    }
    let r = CGFloat(min(w, h)) * 0.3
    c.setFillColor(CGColor(colorSpace: rgb, components: hsb(hue + 0.5, 0.6, 0.9) + [alpha ? 0.85 : 1])!)
    c.fillEllipse(in: CGRect(x: CGFloat(w) / 2 - r, y: CGFloat(h) / 2 - r, width: 2 * r, height: 2 * r))
    let size = CGFloat(min(w, h)) / 7
    text("CONTENT", in: c, x: CGFloat(w) * 0.06, y: CGFloat(h) * 0.72, size: size, color: .white)
    text(label, in: c, x: CGFloat(w) * 0.06, y: CGFloat(h) * 0.12, size: size, color: .white)
    return c.makeImage()!
}

func hsb(_ h: CGFloat, _ s: CGFloat, _ v: CGFloat) -> [CGFloat] {
    let h = (h.truncatingRemainder(dividingBy: 1) + 1).truncatingRemainder(dividingBy: 1) * 6
    let i = Int(h), f = h - CGFloat(i), p = v * (1 - s), q = v * (1 - s * f), t = v * (1 - s * (1 - f))
    switch i { case 0: return [v, t, p]; case 1: return [q, v, p]; case 2: return [p, v, t]
    case 3: return [p, q, v]; case 4: return [t, p, v]; default: return [v, p, q] }
}

/// MEGA's square thumbnail: the centre crop, scaled to `side`, with a band naming it.
func thumb(_ img: CGImage, side: Int, band: String, keepAlpha: Bool = false) -> CGImage {
    let s = min(img.width, img.height)
    let crop = img.cropping(to: CGRect(x: (img.width - s) / 2, y: (img.height - s) / 2, width: s, height: s))!
    let c = context(side, side)
    if !keepAlpha { c.setFillColor(.white); c.fill(CGRect(x: 0, y: 0, width: side, height: side)) }
    c.interpolationQuality = .high
    c.draw(crop, in: CGRect(x: 0, y: 0, width: side, height: side))
    labelBand(c, w: side, h: side, band)
    return c.makeImage()!
}

/// MEGA's preview: the whole picture fitted within `fit`, with a band naming it.
func preview(_ img: CGImage, fit: Int, band: String, keepAlpha: Bool = false) -> CGImage {
    let scale = min(1, CGFloat(fit) / CGFloat(max(img.width, img.height)))
    let w = Int(CGFloat(img.width) * scale), h = Int(CGFloat(img.height) * scale)
    let c = context(w, h)
    if !keepAlpha { c.setFillColor(.white); c.fill(CGRect(x: 0, y: 0, width: w, height: h)) }
    c.interpolationQuality = .high
    c.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
    labelBand(c, w: w, h: h, band)
    return c.makeImage()!
}

func labelBand(_ c: CGContext, w: Int, h: Int, _ s: String) {
    let bh = CGFloat(h) * 0.22
    c.setFillColor(CGColor(colorSpace: rgb, components: [0, 0, 0, 0.75])!)
    c.fill(CGRect(x: 0, y: CGFloat(h) / 2 - bh / 2, width: CGFloat(w), height: bh))
    text(s, in: c, x: CGFloat(w) * 0.04, y: CGFloat(h) / 2 - bh * 0.3, size: bh * 0.6, color: CGColor(colorSpace: rgb, components: [1, 0.85, 0, 1])!)
}

func write(_ img: CGImage, _ name: String, _ type: UTType, quality: Double = 0.85) {
    let dest = CGImageDestinationCreateWithURL(out.appendingPathComponent(name) as CFURL, type.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, img, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
    precondition(CGImageDestinationFinalize(dest), "could not write \(name)")
}

func load(_ name: String) -> CGImage {
    let src = CGImageSourceCreateWithURL(out.appendingPathComponent(name) as CFURL, nil)!
    return CGImageSourceCreateImageAtIndex(src, 0, nil)!
}

/// The SDK's images: a 200 px JPEG thumbnail and a JPEG preview that fits in 1000 px.
func megaImages(_ img: CGImage, _ base: String) {
    write(thumb(img, side: 200, band: "THUMB 200"), "\(base).thumb.jpg", .jpeg, quality: 0.8)
    write(preview(img, fit: 1000, band: "PREVIEW 1000"), "\(base).preview.jpg", .jpeg, quality: 0.8)
}

// Photos/ and Many/ draw on 24 landscape photos.
for i in 1...24 {
    let base = String(format: "photo-%02d", i)
    let img = photo(4032, 3024, hue: CGFloat(i) / 24, label: String(format: "%02d", i))
    write(img, "\(base).jpg", .jpeg)
    megaImages(img, base)
}
let portrait = photo(3024, 4032, hue: 0.6, label: "PORTRAIT")
write(portrait, "portrait.jpg", .jpeg)
megaImages(portrait, "portrait")

// A PNG with transparency; FreeImage writes a PNG thumbnail when the picture has alpha.
let alpha = photo(2000, 2000, hue: 0.3, label: "ALPHA", alpha: true)
write(alpha, "alpha.png", .png)
write(thumb(alpha, side: 200, band: "PNG THUMB", keepAlpha: true), "alpha.thumb.png", .png)
write(preview(alpha, fit: 1000, band: "PNG PREVIEW", keepAlpha: true), "alpha.preview.png", .png)

// The webclient's images: 240 px and 1024 px WebP. build.sh converts these PNGs with cwebp.
let web = photo(4032, 3024, hue: 0.9, label: "WEB")
write(web, "webclient.jpg", .jpeg)
write(thumb(web, side: 240, band: "WEBP THUMB 240"), "webclient.thumb.png", .png)
write(preview(web, fit: 1024, band: "WEBP PREVIEW 1024"), "webclient.preview.png", .png)

// Files MEGA holds one image for, or none.
for (name, hue) in [("thumb-only", 0.1), ("preview-only", 0.45), ("neither", 0.75)] {
    let img = photo(4032, 3024, hue: CGFloat(hue), label: name.uppercased())
    write(img, "\(name).jpg", .jpeg)
    megaImages(img, name)
}
write(photo(4032, 3024, hue: 0.55, label: "HEIC"), "photo.heic", .heic)

// A three-page PDF; MEGA's images come from page 1.
do {
    var box = CGRect(x: 0, y: 0, width: 612, height: 792)
    let pdf = CGContext(out.appendingPathComponent("paper.pdf") as CFURL, mediaBox: &box, nil)!
    for p in 1...3 {
        pdf.beginPDFPage(nil)
        pdf.setFillColor(CGColor(colorSpace: rgb, components: hsb(CGFloat(p) / 5, 0.3, 1) + [1])!)
        pdf.fill(box)
        text("CONTENT", in: pdf, x: 60, y: 600, size: 72, color: .black)
        text("PDF PAGE \(p)", in: pdf, x: 60, y: 480, size: 56, color: .black)
        pdf.endPDFPage()
    }
    pdf.closePDF()
    let page = context(1224, 1584)
    page.scaleBy(x: 2, y: 2)
    let doc = CGPDFDocument(out.appendingPathComponent("paper.pdf") as CFURL)!
    page.drawPDFPage(doc.page(at: 1)!)
    megaImages(page.makeImage()!, "paper")
}

// Videos: build.sh made the files and a frame of each with ffmpeg.
for base in ["clip", "big-movie"] { megaImages(load("\(base).frame.png"), base) }

// A large photo for Quick Look: noise compresses badly, so the JPEG is tens of MB.
do {
    let w = 8000, h = 6000
    let c = context(w, h)
    let p = c.data!.bindMemory(to: UInt32.self, capacity: w * h)
    var x: UInt32 = 2463534242
    for i in 0..<(w * h) { x ^= x << 13; x ^= x >> 17; x ^= x << 5; p[i] = x | 0xFF00_0000 }
    text("CONTENT", in: c, x: 400, y: 4000, size: 900, color: .white)
    text("BIG PHOTO", in: c, x: 400, y: 1500, size: 900, color: .white)
    let img = c.makeImage()!
    write(img, "big-photo.jpg", .jpeg, quality: 0.95)
    megaImages(img, "big-photo")
}

try "Plain text, which MEGA keeps no images for.\n".write(to: out.appendingPathComponent("notes.txt"), atomically: true, encoding: .utf8)
// Not a real Word file: only its type matters here.
try Data("PK\u{3}\u{4} not really a docx\n".utf8).write(to: out.appendingPathComponent("report.docx"))
print("assets written to \(out.path)")
