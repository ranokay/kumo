import Foundation
import CoreGraphics
import CoreText
import ImageIO

// Writes a five-page A4 PDF. Page 1 carries a JPEG so the first page has pixels and text.
let out = CommandLine.arguments[1]
let imageURL = URL(fileURLWithPath: CommandLine.arguments[2])
var box = CGRect(x: 0, y: 0, width: 595, height: 842)
let ctx = CGContext(URL(fileURLWithPath: out) as CFURL, mediaBox: &box, nil)!
let image = CGImageSourceCreateImageAtIndex(CGImageSourceCreateWithURL(imageURL as CFURL, nil)!, 0, nil)!
for page in 1...5 {
    ctx.beginPage(mediaBox: &box)
    ctx.setFillColor(CGColor(gray: 1, alpha: 1))
    ctx.fill(box)
    let text = "Kumo research page \(page) of 5. Lorem ipsum dolor sit amet, consectetur adipiscing elit."
    let font = CTFontCreateWithName("Helvetica" as CFString, 22, nil)
    let attrs = [kCTFontAttributeName: font] as [CFString: Any]
    let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attrs as [NSAttributedString.Key: Any]))
    ctx.textPosition = CGPoint(x: 40, y: 780)
    CTLineDraw(line, ctx)
    if page == 1 {
        ctx.draw(image, in: CGRect(x: 40, y: 120, width: 515, height: 340))
    }
    ctx.endPage()
}
ctx.closePDF()
print("wrote \(out)")
