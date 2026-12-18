import CoreGraphics
import CoreText
import Foundation

/// A text layer as it will be drawn: its look's defaults with the edit's
/// `style` over them, in canvas pixels.
public struct VideoTextSpec: Sendable, Hashable {
    public static let looks: Set<String> = ["lower-third", "title", "caption", "tag", "ticker"]

    public var text: String
    public var sub: String?
    public var look: String?
    public var font: String?
    public var size: Double
    public var weight: Double
    public var italic: Bool
    public var color: VideoColor
    public var background: VideoColor?
    public var padX: Double
    public var padY: Double
    public var radius: Double
    /// 0 left, 0.5 centre, 1 right.
    public var align: Double
    public var shadow: Double
    public var uppercase: Bool
    public var width: Double
    public var subSize: Double
    public var subColor: VideoColor
    public var accent: VideoColor?
    /// Where the box goes when the layer has no frame: a point on the canvas
    /// (from the top left) and which point of the box sits there (0…1).
    public var spot: CGPoint
    public var anchor: CGPoint

    public var isTicker: Bool { look == "ticker" }

    public init(text: String, sub: String?, look: String?, style: VideoTextStyle?, canvas: CGSize) {
        let W = canvas.width, H = canvas.height
        self.text = text
        self.sub = sub
        self.look = look
        // The defaults of each look, for a 16:9-ish canvas; sizes follow its height.
        var size = H * 0.045, weight = "semibold", color = VideoColor.white, background: VideoColor?
        var pad = (H * 0.02, H * 0.012), radius = H * 0.008, align = 0.0, shadow = 0.0, uppercase = false
        var spot = CGPoint(x: W * 0.05, y: H * 0.05), anchor = CGPoint.zero, accent: VideoColor?
        let subColor = VideoColor(r: 0.85, g: 0.87, b: 0.9, a: 1)
        switch look {
        case "lower-third":
            size = H * 0.04; weight = "bold"; background = VideoColor("#0F172AEB"); accent = VideoColor("#E11D48")
            pad = (H * 0.026, H * 0.016); radius = H * 0.006
            spot = CGPoint(x: W * 0.05, y: H * 0.86); anchor = CGPoint(x: 0, y: 1)
        case "title":
            size = H * 0.08; weight = "heavy"; align = 0.5; shadow = H * 0.012; pad = (0, 0); radius = 0
            spot = CGPoint(x: W / 2, y: H / 2); anchor = CGPoint(x: 0.5, y: 0.5)
        case "caption":
            size = H * 0.036; weight = "medium"; background = VideoColor("#000000B3"); align = 0.5
            pad = (H * 0.022, H * 0.012)
            spot = CGPoint(x: W / 2, y: H * 0.9); anchor = CGPoint(x: 0.5, y: 1)
        case "tag":
            size = H * 0.026; weight = "bold"; uppercase = true; background = VideoColor("#E11D48")
            pad = (H * 0.016, H * 0.008); radius = H * 0.005
        case "ticker":
            size = H * 0.03; weight = "semibold"; background = VideoColor("#0F172AF2"); pad = (0, 0); radius = 0
        default:
            break
        }
        let s = style
        self.font = s?.font
        self.size = s?.size ?? size
        self.weight = Self.weights[s?.weight ?? weight] ?? 0.3
        self.italic = s?.italic ?? false
        self.color = VideoColor(s?.color) ?? color
        if let given = s?.background { self.background = VideoColor(given) } else { self.background = background }
        self.padX = s?.padding?.at(0) ?? pad.0
        self.padY = s?.padding?.at(1) ?? pad.1
        self.radius = s?.radius ?? radius
        self.align = ["left": 0, "center": 0.5, "centre": 0.5, "right": 1][s?.align ?? ""] ?? align
        self.shadow = s?.shadow ?? shadow
        self.uppercase = s?.uppercase ?? uppercase
        self.width = s?.width ?? W * 0.86
        self.subSize = s?.subSize ?? self.size * 0.62
        self.subColor = VideoColor(s?.subColor) ?? subColor
        if let given = s?.accent { self.accent = VideoColor(given) } else { self.accent = accent }
        self.spot = spot
        self.anchor = anchor
    }

    static let weights: [String: Double] = ["thin": -0.6, "light": -0.4, "regular": 0, "medium": 0.23, "semibold": 0.3,
                                            "bold": 0.4, "heavy": 0.56, "black": 0.62]

    /// The text drawn at `scale` (render pixels per canvas pixel): the box,
    /// and `margin` render pixels of room around it for the shadow. A ticker
    /// is one line with no box (its band is drawn by the painter).
    public func raster(scale: CGFloat) -> (image: CGImage, margin: CGFloat)? {
        let s = scale
        let attributed = NSMutableAttributedString()
        func font(_ size: Double, _ weight: Double) -> CTFont {
            var traits: [CFString: Any] = [kCTFontWeightTrait: weight]
            if italic { traits[kCTFontSymbolicTrait] = CTFontSymbolicTraits.traitItalic.rawValue }
            let base: CTFontDescriptor
            if let family = self.font {
                base = CTFontDescriptorCreateWithAttributes([kCTFontFamilyNameAttribute: family] as CFDictionary)
            } else {
                base = CTFontCopyFontDescriptor(CTFontCreateUIFontForLanguage(.system, 12, nil)!)
            }
            let styled = CTFontDescriptorCreateCopyWithAttributes(base, [kCTFontTraitsAttribute: traits] as CFDictionary)
            return CTFontCreateWithFontDescriptor(styled, CGFloat(size) * s, nil)
        }
        var alignment: CTTextAlignment = align < 0.25 ? .left : align > 0.75 ? .right : .center
        let paragraph = withUnsafeBytes(of: &alignment) { bytes in
            CTParagraphStyleCreate([CTParagraphStyleSetting(spec: .alignment, valueSize: MemoryLayout<CTTextAlignment>.size,
                                                            value: bytes.baseAddress!)], 1)
        }
        let main = uppercase ? text.uppercased() : text
        attributed.append(NSAttributedString(string: main, attributes: [
            kCTFontAttributeName as NSAttributedString.Key: font(size, weight),
            kCTForegroundColorAttributeName as NSAttributedString.Key: color.cgColor,
            kCTParagraphStyleAttributeName as NSAttributedString.Key: paragraph,
        ]))
        if let sub, !sub.isEmpty, !isTicker {
            attributed.append(NSAttributedString(string: "\n" + sub, attributes: [
                kCTFontAttributeName as NSAttributedString.Key: font(subSize, max(0, weight - 0.3)),
                kCTForegroundColorAttributeName as NSAttributedString.Key: subColor.cgColor,
                kCTParagraphStyleAttributeName as NSAttributedString.Key: paragraph,
            ]))
        }
        let setter = CTFramesetterCreateWithAttributedString(attributed)
        let limit = isTicker ? CGFloat.greatestFiniteMagnitude : max(10, CGFloat(width - 2 * padX) * s)
        var fit = CTFramesetterSuggestFrameSizeWithConstraints(setter, CFRange(), nil,
                                                               CGSize(width: limit, height: .greatestFiniteMagnitude), nil)
        fit = CGSize(width: ceil(fit.width), height: ceil(fit.height))
        let bar = accent != nil ? max(3, CGFloat(size) * 0.16 * s) : 0
        let box = CGSize(width: fit.width + 2 * CGFloat(padX) * s + bar, height: fit.height + 2 * CGFloat(padY) * s)
        let margin = ceil(CGFloat(shadow) * s * 2)
        let pixels = CGSize(width: ceil(box.width + 2 * margin), height: ceil(box.height + 2 * margin))
        guard pixels.width >= 1, pixels.height >= 1, pixels.width * pixels.height < 200_000_000,
              let context = CGContext(data: nil, width: Int(pixels.width), height: Int(pixels.height), bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        context.translateBy(x: margin, y: margin)
        let rect = CGRect(origin: .zero, size: box)
        let corner = min(CGFloat(radius) * s, box.height / 2, box.width / 2)
        if let background, !isTicker {
            context.saveGState()
            context.addPath(CGPath(roundedRect: rect, cornerWidth: corner, cornerHeight: corner, transform: nil))
            context.clip()
            context.setFillColor(background.cgColor)
            context.fill(rect)
            if let accent {
                context.setFillColor(accent.cgColor)
                context.fill(CGRect(x: 0, y: 0, width: bar, height: box.height))
            }
            context.restoreGState()
        }
        if shadow > 0 {
            context.setShadow(offset: CGSize(width: 0, height: -CGFloat(shadow) * s * 0.3), blur: CGFloat(shadow) * s,
                              color: CGColor(gray: 0, alpha: 0.7))
        }
        let path = CGPath(rect: CGRect(x: bar + CGFloat(padX) * s, y: CGFloat(padY) * s, width: fit.width, height: fit.height), transform: nil)
        CTFrameDraw(CTFramesetterCreateFrame(setter, CFRange(), path, nil), context)
        guard let image = context.makeImage() else { return nil }
        return (image, margin)
    }
}
