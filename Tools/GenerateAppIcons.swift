import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

@main
private struct GenerateAppIcons {
    static func main() throws {
        guard CommandLine.arguments.count == 2 else {
            throw NSError(domain: "Mactools.Icon", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "Usage: GenerateAppIcons <Resources directory>"
            ])
        }
        let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let source = root.appendingPathComponent("IconSource", isDirectory: true)
        let assets = root.appendingPathComponent("Assets.xcassets/AppIcon.appiconset", isDirectory: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        let canvas = IconCanvas()
        canvas.roundedRect(CGRect(x: 64, y: 64, width: 896, height: 896), radius: 196,
                           fill: "#F2F5FA", shadow: true)
        canvas.roundedRect(CGRect(x: 72, y: 72, width: 880, height: 880), radius: 189,
                           fill: nil, stroke: "#FFFFFF", width: 3)
        canvas.roundedRect(CGRect(x: 218, y: 272, width: 588, height: 512), radius: 88,
                           fill: "#1867ED")
        canvas.polyline([
            CGPoint(x: 322, y: 670), CGPoint(x: 322, y: 390), CGPoint(x: 512, y: 558),
            CGPoint(x: 702, y: 390), CGPoint(x: 702, y: 670)
        ], color: "#FFFFFF", width: 78)
        canvas.roundedRect(CGRect(x: 428, y: 226, width: 168, height: 88), radius: 27,
                           fill: "#35CDB0", stroke: "#F2F5FA", width: 14)
        let master = canvas.context.makeImage()!
        try save(master, to: source.appendingPathComponent("MactoolsIcon.png"))
        let document = XMLDocument(rootElement: canvas.svg)
        document.characterEncoding = "UTF-8"
        try document.xmlData(options: [.nodePrettyPrint]).write(
            to: source.appendingPathComponent("MactoolsIcon.svg"), options: .atomic
        )
        let contents = try JSONSerialization.jsonObject(
            with: Data(contentsOf: assets.appendingPathComponent("Contents.json"))
        ) as! [String: Any]
        for slot in contents["images"] as! [[String: String]] {
            let points = Int(slot["size"]!.split(separator: "x")[0])!
            let scale = Int(slot["scale"]!.dropLast())!
            let size = points * scale
            let resized = bitmap(size: size)
            resized.interpolationQuality = .high
            resized.draw(master, in: CGRect(x: 0, y: 0, width: size, height: size))
            try save(resized.makeImage()!, to: assets.appendingPathComponent(slot["filename"]!))
        }
        print("Generated Mactools master SVG/PNG and all 10 macOS icon slots.")
    }

    private static func bitmap(size: Int) -> CGContext {
        CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: size * 4,
                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    }

    private static func save(_ image: CGImage, to url: URL) throws {
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
    }

    private final class IconCanvas {
        let context = bitmap(size: 1_024)
        let svg = XMLElement(name: "svg")

        init() {
            attributes(["xmlns": "http://www.w3.org/2000/svg", "width": "1024", "height": "1024",
                        "viewBox": "0 0 1024 1024"], on: svg)
            let title = XMLElement(name: "title", stringValue: "Mactools")
            svg.addChild(title)
            let definitions = XMLElement(name: "defs")
            let filter = XMLElement(name: "filter")
            attributes(["id": "shadow", "x": "-20%", "y": "-20%", "width": "140%", "height": "140%"], on: filter)
            let shadow = XMLElement(name: "feDropShadow")
            attributes(["dx": "0", "dy": "10", "stdDeviation": "14",
                        "flood-color": "#16304D", "flood-opacity": "0.18"], on: shadow)
            filter.addChild(shadow)
            definitions.addChild(filter)
            svg.addChild(definitions)
            context.translateBy(x: 0, y: 1_024)
            context.scaleBy(x: 1, y: -1)
        }

        func roundedRect(_ rect: CGRect, radius: CGFloat, fill: String?, stroke: String? = nil,
                         width: CGFloat = 0, shadow: Bool = false) {
            let path = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
            context.saveGState()
            if shadow { context.setShadow(offset: CGSize(width: 0, height: 10), blur: 28,
                                          color: CGColor(srgbRed: 0.086, green: 0.188, blue: 0.302, alpha: 0.18)) }
            if let fill { context.setFillColor(color(fill)); context.addPath(path); context.fillPath() }
            context.restoreGState()
            if let stroke {
                context.setStrokeColor(color(stroke))
                context.setLineWidth(width)
                context.addPath(path)
                context.strokePath()
            }
            let element = XMLElement(name: "rect")
            attributes(["x": number(rect.minX), "y": number(rect.minY), "width": number(rect.width),
                        "height": number(rect.height), "rx": number(radius), "fill": fill ?? "none"], on: element)
            if let stroke { attributes(["stroke": stroke, "stroke-width": number(width)], on: element) }
            if shadow { attributes(["filter": "url(#shadow)"], on: element) }
            svg.addChild(element)
        }

        func polyline(_ points: [CGPoint], color hex: String, width: CGFloat) {
            context.setStrokeColor(color(hex))
            context.setLineWidth(width)
            context.setLineCap(.round)
            context.setLineJoin(.round)
            context.beginPath()
            context.move(to: points[0])
            for point in points.dropFirst() { context.addLine(to: point) }
            context.strokePath()
            let element = XMLElement(name: "polyline")
            attributes(["points": points.map { "\(number($0.x)),\(number($0.y))" }.joined(separator: " "),
                        "fill": "none", "stroke": hex, "stroke-width": number(width),
                        "stroke-linecap": "round", "stroke-linejoin": "round"], on: element)
            svg.addChild(element)
        }

        private func number(_ value: CGFloat) -> String { String(format: "%.0f", Double(value)) }
        private func attributes(_ values: [String: String], on element: XMLElement) {
            for key in values.keys.sorted() {
                element.addAttribute(XMLNode.attribute(withName: key, stringValue: values[key]!) as! XMLNode)
            }
        }
        private func color(_ hex: String) -> CGColor {
            let value = UInt32(hex.dropFirst(), radix: 16)!
            return CGColor(srgbRed: CGFloat((value >> 16) & 255) / 255,
                           green: CGFloat((value >> 8) & 255) / 255,
                           blue: CGFloat(value & 255) / 255, alpha: 1)
        }
    }
}
