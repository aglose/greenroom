import CoreImage
import Foundation

/// `Greenroom --qr-check`: QR codes drawn on made-up screens with Core Image's generator are decoded where they are
/// (#215): an activation link like the one that asked for it, two codes in reading order (and two side by side), one that is not a link, Core Image's detector where Vision cannot run, none,
/// and which payloads may go to the browser. Also what the `qr` tool counts as and is recorded as. No window, no engine.
enum QRCheck {
    static func run() -> Never {
        var ok = true
        func expect(_ good: Bool, _ what: String, _ got: String = "") {
            if !good { ok = false }
            print("[greenroom] qr: \(good ? "ok  " : "FAIL") \(what)" + (good || got.isEmpty ? "" : " (got: \(got.prefix(300)))"))
        }
        let context = CIContext()
        /// A phone-sized white screen with each code drawn at its place (device pixels from the top left).
        func screen(_ codes: [(text: String, x: CGFloat, y: CGFloat)], width: CGFloat = 1080, height: CGFloat = 2400) -> CGImage? {
            var image = CIImage(color: .white).cropped(to: CGRect(x: 0, y: 0, width: width, height: height))
            for c in codes {
                guard let code = QRCodes.make(c.text) else { return nil }
                let e = code.extent
                // Core Image's origin is at the bottom left.
                image = code.transformed(by: CGAffineTransform(translationX: c.x - e.minX, y: height - c.y - e.height - e.minY)).composited(over: image)
            }
            return context.createCGImage(image, from: CGRect(x: 0, y: 0, width: width, height: height))
        }
        func near(_ r: CGRect?, _ x: CGFloat, _ y: CGFloat, _ side: CGFloat) -> Bool {
            guard let r else { return false }
            return abs(r.minX - x) < 24 && abs(r.minY - y) < 24 && abs(r.width - side) < 48 && abs(r.height - side) < 48
        }

        let link = "https://auth.example.com/activate?code=ABC-DEF-GHI"
        let side = (QRCodes.make(link)?.extent.width ?? 0)
        if let one = screen([(link, 340, 900)]) {
            let codes = QRCodes.decode(one)
            expect(codes.map(\.payload) == [link], "an activation screen's code is read", "\(codes.map(\.payload))")
            expect(near(codes.first?.rect, 340, 900, side), "and found where it is drawn, from the top left", "\(codes.first.map { "\($0.rect)" } ?? "-") vs 340,900 \(side)")
            expect(QRCodes.lines(codes).first?.hasSuffix("(link)") == true, "its line says it is a link", QRCodes.lines(codes).joined())
            // CI's virtual Macs may leave Vision without its model: the older detector reads it too, at the same place.
            let older = QRCodes.coreImage(one)
            expect(older.map(\.payload) == [link], "Core Image's detector reads it too", "\(older.map(\.payload))")
            expect(near(older.first?.rect, 340, 900, side), "at the same place", "\(older.first.map { "\($0.rect)" } ?? "-")")
        } else { expect(false, "the activation screen could not be drawn") }

        let wifi = "WIFI:T:WPA;S:Guest;P:not-a-secret;;"
        if let two = screen([(wifi, 600, 1500), (link, 80, 200)]) {
            let codes = QRCodes.decode(two)
            expect(codes.map(\.payload) == [link, wifi], "two codes, top to bottom", "\(codes.map(\.payload))")
            expect(codes.compactMap { QRCodes.link($0.payload) }.map(\.absoluteString) == [link], "only the web link may be opened")
            expect(QRCodes.lines(codes).last?.hasSuffix("(link)") == false, "a Wi-Fi code's line does not say link", QRCodes.lines(codes).joined(separator: " | "))
        } else { expect(false, "the two-code screen could not be drawn") }

        // Side by side, one a few pixels lower: one row, read left to right.
        if let row = screen([("https://example.com/b", 560, 704), ("https://example.com/a", 80, 700)]) {
            let codes = QRCodes.decode(row)
            expect(codes.map(\.payload) == ["https://example.com/a", "https://example.com/b"], "codes side by side read left to right", "\(codes.map(\.payload))")
        } else { expect(false, "the side-by-side screen could not be drawn") }

        if let none = screen([]) { expect(QRCodes.decode(none).isEmpty, "a screen without one has none") }

        for bad in ["javascript:alert(1)", "file:///etc/passwd", "myapp://activate?code=1", "https://", "ftp://example.com/x", "just text"] {
            expect(QRCodes.link(bad) == nil, "not opened: \(bad)")
        }
        expect(QRCodes.link(" HTTP://Example.com/a \n")?.host == "Example.com", "a link with spaces round it and an upper-case scheme is opened")

        expect(AgentTools.readsOnly("qr", [:]), "qr alone only reads (answered while agents are paused)")
        expect(!AgentTools.readsOnly("qr", ["open": true]), "qr with open is not only reading")
        expect(AgentTools.drives("qr", [:]), "qr reads a simulator's screen, and is recorded")
        expect(AgentTools.tools.contains { $0.name == "qr" }, "qr is one of the agent's tools")
        let shape = AgentRecording.shape(tool: "qr", args: ["open": true])
        expect(shape == "qr: read and open", "recorded without what the code holds", shape)

        print("[greenroom] qr: \(ok ? "passed" : "FAILED")")
        exit(ok ? 0 : 1)
    }
}
