import CoreGraphics
import Foundation

/// `Greenroom --device-shape-check`: which body a screen is drawn in (DeviceShape): fixed landscape displays are flat,
/// with square corners that hide none of their pixels, and a turned phone stays a phone. No window, no engine.
enum DeviceShapeCheck {
    static func run() -> Never {
        var ok = true
        func expect(_ good: Bool, _ what: String) { if !good { ok = false }; print("[greenroom] device-shape: \(good ? "ok  " : "FAIL") \(what)") }
        func size(_ w: CGFloat, _ h: CGFloat) -> CGSize { CGSize(width: w, height: h) }
        func shape(_ device: String, _ w: CGFloat = 0, _ h: CGFloat = 0) -> DeviceShape { DeviceShape(device: device, pictured: size(w, h)) }
        func square(_ s: DeviceShape) -> Bool { s.body == .flat && s.screenRadius(short: 400) == 0 }

        // Fixed landscape displays: flat and square, before the first picture and after it, turned or not.
        for (device, px) in [("1280x720@1.5", size(1920, 1080)), ("1280x720@1", size(1280, 720)), ("1280x720", size(2560, 1440)),
                             ("1920x1080px@240dpi", size(1920, 1080)), ("1920x1080px@160dpi", size(1920, 1080)), ("2560x1600px@320dpi", size(2560, 1600)),
                             ("1280x1024@1", size(1280, 1024)), ("853x481@1.5", size(1280, 722)),
                             ("tablet", size(2560, 1600)), ("desktop", size(2880, 1800)), ("tv", size(1920, 1080))] {
            expect(DeviceShape.usualSize(device) == px, "\(device) is \(Int(px.width))x\(Int(px.height)): \(DeviceShape.usualSize(device))")
            expect(square(shape(device)) && square(shape(device, px.width, px.height)), "\(device) is flat with square corners")
            expect(square(shape(device, px.height, px.width)), "\(device) turned is still flat")
        }
        // A turned phone is still a phone, and not a display of the same pixels.
        for (device, px) in [("phone", size(822, 1782)), ("411x914@2", size(822, 1828)), ("360x640@3", size(1080, 1920)), ("1080x1920px@420dpi", size(1080, 1920))] {
            expect(shape(device, px.width, px.height).body == .phone, "\(device) is a phone")
            expect(shape(device, px.height, px.width).body == .phone, "\(device) turned is a phone")
        }
        expect(shape("galaxy-a56", 1078, 2338).body == .phone, "a phone whose name is not known here is a phone")

        // The device of a launch is the last --device (the launch's own, after the repository's), as the engine has it.
        expect(DeviceShape.launched(["--device", "1280x720@1.5", "--appearance", "dark", "--device", "phone"]) == "phone", "the last --device counts")
        expect(DeviceShape.launched(["--fresh"]) == "phone" && DeviceShape.launched(["--device"]) == "phone", "no --device is a phone")
        // Then what the engine answers, whatever its launch or its turn since.
        expect(DeviceShape.running("1280x720@1.5 720x1280 dp @1.5 (1080x1920 px); presets: phone, foldable") == "1280x720@1.5", "the device a turned display runs as")
        expect(DeviceShape.running("tv 960x540 dp (1920x1080 px); presets: phone, foldable") == "tv", "the device a TV runs as")
        expect(["", "ok", "error: the simulator is still starting", "unknown command: device"].allSatisfy { DeviceShape.running($0) == nil }, "other answers name no device")

        // The rest as they were.
        expect(shape("foldable", 1682, 1402).body == .fold, "the foldable folds")
        expect(shape("foldable", 1402, 1682).body == .fold, "the foldable turned folds")
        expect(shape("pixel-10-pro-fold", 2076, 2152).body == .fold, "the Pixel fold folds")
        expect(shape("pixel-10-pro-fold", 1079, 2364).body == .phone, "... and closed is a phone")
        expect(["watch", "watch-small", "watch-large", "227x227@2"].allSatisfy { shape($0).body == .watch }, "watches are watches")
        expect(square(shape("800x1280@2", 2560, 1600)), "a portrait tablet turned is flat")
        expect(["nonsense", "x720", "1280x720@", "0x0", "1280x720@0", "1280x720@240", "100x100", "99999999999x720", "1280x720px@9dpi"].allSatisfy { DeviceShape.usualSize($0) == size(822, 1782) }, "a device the engine refuses counts as the phone")
        print(ok ? "[greenroom] device-shape: all ok" : "[greenroom] device-shape: FAILED")
        exit(ok ? 0 : 1)
    }
}
