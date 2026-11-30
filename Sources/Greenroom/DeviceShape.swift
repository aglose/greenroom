import CoreGraphics
import Foundation

/// The shape of a device's screen: the device it runs as and its size now, and from those the body it is drawn in. The
/// size alone does not say whether a landscape screen is a fixed display or a phone turned on its side; the device does.
struct DeviceShape {
    /// What kind of body the device is drawn in.
    enum Body { case phone, fold, watch, flat }

    /// A `--device` value.
    let device: String
    /// The screen's size in pixels: before the first picture (`pictured` is zero), what the device usually has.
    let size: CGSize

    init(device: String, pictured: CGSize = .zero) {
        self.device = device
        size = pictured.width > 0 ? pictured : Self.usualSize(device)
    }

    /// Whether the device stands landscape when it is not turned: a display, a tablet, a TV.
    private var standsLandscape: Bool {
        let s = Self.usualSize(device)
        return s.width >= s.height * 1.25
    }

    var body: Body {
        let s = size
        guard s.width > 0, s.height > 0 else { return .phone }
        let a = s.width / s.height
        if abs(s.width - s.height) < 2, max(s.width, s.height) < 700 { return .watch }
        if a > 0.8, a < 1.25 { return .fold }
        if standsLandscape { return .flat }                             // turned or not
        if a > 1.25 && max(s.width, s.height) > 2000 { return .flat }   // a portrait tablet turned
        return .phone
    }

    /// The corner radius the picture is drawn with at this short side. A flat screen has square corners: its app may
    /// draw right into them, and the body stays outside its pixels.
    func screenRadius(short: CGFloat) -> CGFloat {
        switch body {
        case .watch: return short / 2
        case .phone: return short * 0.125
        case .fold: return short * 0.04
        case .flat: return 0
        }
    }

    /// The device a launch with these options runs as, as the engine reads them: the last `--device`, as a launch's
    /// own options come after the repository's.
    static func launched(_ options: [String]) -> String {
        guard let i = options.lastIndex(of: "--device"), i + 1 < options.count else { return "phone" }
        return options[i + 1]
    }

    /// The device named by the engine's answer to `device` ("tv 960x540 dp (1920x1080 px); presets: ..."): its own
    /// name, however it is turned since. Nil for any other answer.
    static func running(_ answer: String) -> String? {
        let words = answer.split(separator: " ", maxSplits: 3)
        guard words.count > 2, words[2] == "dp" else { return nil }
        return String(words[0])
    }

    /// The size in pixels of a `--device` value, not turned: a preset, WxH[@density] in dp (density 2 when left out)
    /// or WxHpx@Ndpi. A name not known here (a phone's) and a size the engine refuses count as the phone.
    static func usualSize(_ device: String) -> CGSize {
        switch device {
        case "watch": return CGSize(width: 454, height: 454)
        case "watch-small": return CGSize(width: 384, height: 384)
        case "watch-large": return CGSize(width: 480, height: 480)
        case "foldable": return CGSize(width: 1682, height: 1402)
        case "pixel-10-pro-fold": return CGSize(width: 2076, height: 2152)
        case "tablet": return CGSize(width: 2560, height: 1600)
        case "desktop": return CGSize(width: 2880, height: 1800)
        case "tv": return CGSize(width: 1920, height: 1080)
        default: return custom(device) ?? CGSize(width: 822, height: 1782)
        }
    }

    private static func custom(_ device: String) -> CGSize? {
        let w, h, density, dp: Double   // dp: a dp in the size's own unit
        if let m = device.wholeMatch(of: #/(\d+)x(\d+)px@([\d.]+)dpi/#) {
            (w, h, density) = (Double(m.1) ?? 0, Double(m.2) ?? 0, (Double(m.3) ?? 0) / 160)
            dp = density
        } else if let m = device.wholeMatch(of: #/(\d+)x(\d+)(?:@([\d.]+))?/#) {
            (w, h, density) = (Double(m.1) ?? 0, Double(m.2) ?? 0, m.3.map { Double($0) ?? 0 } ?? 2)
            dp = 1
        } else {
            return nil
        }
        // The engine's limits, and no more than any screen has.
        guard density >= 0.75, density <= 4, min(w, h) >= 160 * dp, max(w, h) <= 20_000 else { return nil }
        let scale = density / dp
        return CGSize(width: (w * scale).rounded(), height: (h * scale).rounded())
    }
}
