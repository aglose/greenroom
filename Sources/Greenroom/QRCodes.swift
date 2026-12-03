import AppKit
import CoreImage
import Vision

/// The QR codes on a simulator's screen, decoded on this Mac (#215). Some apps show one for a phone to scan, to sign in
/// or activate on a second device; with no phone beside a simulator, the person (Device > Open QR Code Link) or an agent
/// (the `qr` tool) reads it here and the link goes to the Mac's default browser. Greenroom itself connects to nothing:
/// the browser does, as with a pull request's link. It runs when asked, never on a frame.
enum QRCodes {
    struct Code: Equatable {
        let payload: String
        /// Where it is on the screen, in device pixels from the top left.
        let rect: CGRect
    }

    /// The QR codes in a picture, top to bottom and then left to right, each once. Vision reads them; where it finds
    /// none or cannot run (its model can fail to start in a virtual machine, as CI's are), Core Image's older detector
    /// has a go. Both run on this Mac.
    static func decode(_ image: CGImage) -> [Code] {
        var found = vision(image)
        if found.isEmpty { found = coreImage(image) }
        // Vision can report one code twice (once per revision of its reader): one payload at one place is one code.
        var unique: [Code] = []
        for c in found where !unique.contains(where: { $0.payload == c.payload && $0.rect.intersects(c.rect) }) { unique.append(c) }
        // Rows 32 px apart: codes side by side, whose tops differ by a pixel or two, read left to right.
        func row(_ c: Code) -> Int { Int(c.rect.minY / 32) }
        return unique.sorted { row($0) != row($1) ? row($0) < row($1) : $0.rect.minX < $1.rect.minX }
    }

    static func vision(_ image: CGImage) -> [Code] {
        let size = CGSize(width: image.width, height: image.height)
        let request = VNDetectBarcodesRequest()
        request.symbologies = [.qr]
        guard (try? VNImageRequestHandler(cgImage: image, options: [:]).perform([request])) != nil else { return [] }
        return (request.results ?? []).compactMap { o in
            guard let payload = o.payloadStringValue else { return nil }
            // Vision's box is a share of the picture with its origin at the bottom left.
            let b = o.boundingBox
            return Code(payload: payload, rect: CGRect(x: b.minX * size.width, y: (1 - b.maxY) * size.height,
                                                       width: b.width * size.width, height: b.height * size.height).integral)
        }
    }

    static func coreImage(_ image: CGImage) -> [Code] {
        let detector = CIDetector(ofType: CIDetectorTypeQRCode, context: nil, options: [CIDetectorAccuracy: CIDetectorAccuracyHigh])
        return (detector?.features(in: CIImage(cgImage: image)) ?? []).compactMap { f in
            guard let q = f as? CIQRCodeFeature, let payload = q.messageString else { return nil }
            let b = q.bounds   // pixels, origin at the bottom left
            return Code(payload: payload, rect: CGRect(x: b.minX, y: CGFloat(image.height) - b.maxY, width: b.width, height: b.height).integral)
        }
    }

    /// The link a code holds that may go to the browser: http or https with a host. Anything else (an app's own scheme,
    /// file:, javascript:, a Wi-Fi network's details) is answered, never opened.
    static func link(_ payload: String) -> URL? {
        let trimmed = payload.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed), let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = url.host, !host.isEmpty else { return nil }
        return url
    }

    /// The lines the `qr` tool answers with, after its head line.
    static func lines(_ codes: [Code]) -> [String] {
        codes.enumerated().map { i, c in
            "\(i + 1). \(ScreenNode.quote(c.payload)) at \(Int(c.rect.minX)),\(Int(c.rect.minY)) \(Int(c.rect.width))x\(Int(c.rect.height))"
                + (link(c.payload) == nil ? "" : " (link)")
        }
    }

    /// Reads a PNG the engine wrote.
    static func picture(_ file: URL) -> CGImage? { NSBitmapImageRep(data: (try? Data(contentsOf: file)) ?? Data())?.cgImage }

    /// A QR code for `text`, `scale` pixels a module, with a quiet zone: for the check.
    static func make(_ text: String, scale: CGFloat = 8) -> CIImage? {
        guard let f = CIFilter(name: "CIQRCodeGenerator") else { return nil }
        f.setValue(Data(text.utf8), forKey: "inputMessage")
        f.setValue("M", forKey: "inputCorrectionLevel")
        return f.outputImage?.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
    }
}

extension AgentTools {
    static let qrTool: Tool = ("qr", "Decode the QR codes on the screen, such as an app's \"scan to sign in\" or \"scan to activate\" code meant for a "
        + "phone: answers each code's text and where it is (device pixels), top to bottom. open: true also opens the first http(s) link in "
        + "the Mac's default browser (the person's own, signed in to their sites), as the person scanning it with a phone would; other kinds of code are only answered.",
        schema(["open": ["type": "boolean", "description": "open the first http(s) link among them in the Mac's default browser"]]))

    func qr(_ args: [String: Any]) throws -> String {
        let s = try sim(args)
        let image = try capture(s)
        let codes = QRCodes.decode(image)
        var out = ["\(id(s)): \(codes.isEmpty ? "no QR code" : codes.count == 1 ? "1 QR code" : "\(codes.count) QR codes") on screen | \(activity(s))"]
        out += QRCodes.lines(codes)
        if args["open"] as? Bool == true {
            let links = codes.compactMap { QRCodes.link($0.payload) }
            if let url = links.first {
                DispatchQueue.main.async { NSWorkspace.shared.open(url) }
                out.append("opened \(url.absoluteString) in the default browser" + (links.count > 1 ? " (the first of \(links.count) links)" : ""))
            } else {
                out.append(codes.isEmpty ? "nothing to open" : "nothing opened: no code holds an http(s) link")
            }
        }
        return out.joined(separator: "\n")
    }
}
