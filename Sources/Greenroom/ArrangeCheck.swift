import AppKit

extension AppDelegate {
    /// `Greenroom --arrange-check DIR APK`: a device alone, which has its close button under the pointer; then three
    /// devices side by side, arranged by hand through the views' own mouse handling: one moved by its body, one shrunk past its minimum and grown past the stage, one snapped beside
    /// another, one grown from the stage's bottom corner, all of them made smaller and fitted as one, kept apart on a
    /// smaller window, named and given a status, spread apart with the Spread button, one closed with its button, and
    /// Tidy Up. Prints one `[greenroom] arrange:` line per step, with `FAIL`
    /// where a rule does not hold, and captures the window at each stage. The memory label is shown whatever the
    /// reading (`GREENROOM_MEMORY_LABEL_MB`, which the check sets to 1 unless it is set).
    func arrangeCheckIfAsked() {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: "--arrange-check"), i + 2 < args.count else { return }
        let dir = URL(fileURLWithPath: args[i + 1])
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let apk = URL(fileURLWithPath: args[i + 2])
        let wb = workbench!
        // Four of the test app take less than the label waits for (2 GB, or a fifth of the Mac's memory), so started
        // without this the "memory label shown" step failed on any Mac. Not replaced when the caller set one.
        setenv("GREENROOM_MEMORY_LABEL_MB", "1", 0)
        UserDefaults.standard.removeObject(forKey: "stageArrangement")   // start tiled, whatever an earlier run saved
        wb.window.setContentSize(NSSize(width: 1500, height: 1000))
        wb.window.center()
        guard let first = wb.open(apk, remember: false) else { return }
        let grid = wb.stage
        var failures = 0
        func check(_ ok: Bool, _ what: String) {
            if !ok { failures += 1 }
            print("[greenroom] arrange: \(ok ? "ok" : "FAIL") \(what)")
        }
        func after(_ t: Double, _ f: @escaping () -> Void) { DispatchQueue.main.asyncAfter(deadline: .now() + t, execute: f) }
        func r(_ rect: CGRect) -> String { "\(Int(rect.minX)),\(Int(rect.minY)) \(Int(rect.width))x\(Int(rect.height))" }
        /// A press, a drag in steps and a release, sent to the view as the window would send them.
        func drag(_ v: SimulatorView, from p: CGPoint, by d: CGSize) {
            func event(_ type: NSEvent.EventType, _ at: CGPoint) -> NSEvent {
                NSEvent.mouseEvent(with: type, location: v.convert(at, to: nil), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                   windowNumber: wb.window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
            }
            v.mouseDown(with: event(.leftMouseDown, p))
            for k in 1...8 { v.mouseDragged(with: event(.leftMouseDragged, CGPoint(x: p.x + d.width * CGFloat(k) / 8, y: p.y + d.height * CGFloat(k) / 8))) }
            v.mouseUp(with: event(.leftMouseUp, CGPoint(x: p.x + d.width, y: p.y + d.height)))
            grid.layoutSubtreeIfNeeded()
        }
        /// A point on the device's body, away from the picture: the middle of the caption.
        func body(_ v: SimulatorView) -> CGPoint { CGPoint(x: v.bounds.midX, y: v.pictureFrame.maxY + 28) }
        func grip(_ v: SimulatorView) -> CGPoint {
            let g = v.subviews.first { $0 is ChipImage }!.frame
            return CGPoint(x: g.midX, y: g.midY)
        }
        var waited = 0.0
        var alone: SimulatorView?
        Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { timer in
            waited += 0.5
            guard first.framesShown > 0 || waited > 90 else { return }
            // A device alone on the stage, the pointer over it: it has its close button, which it had only beside
            // another, and no grip, as there is nothing to arrange. The picture is taken a tick later, the button
            // faded in.
            guard let alone else {
                grid.layoutSubtreeIfNeeded()
                alone = grid.views.first
                alone?.hovering = true
                let shown = alone?.cornerButtons
                check(grid.views.count == 1 && shown?.close == true && shown?.grip == false, "a device alone shows its close button under the pointer, and no grip")
                return
            }
            self.captureWindow(to: dir.appendingPathComponent("0-alone.png"))
            alone.hovering = false
            timer.invalidate()
            wb.openBeside(apk: apk, device: "phone")
            wb.openBeside(apk: apk, device: "tablet")
            after(10) {
                grid.layoutSubtreeIfNeeded()
                let views = grid.views
                check(views.count == 3, "three devices side by side (\(views.count))")
                print("[greenroom] arrange: tiled " + views.map { r($0.frame) }.joined(separator: " | "))
                check(!grid.isArranged, "tiled before anything is moved")
                check(!grid.hasOverlap && grid.spreadButton.isHidden, "no Spread button over tiles")
                self.captureWindow(to: dir.appendingPathComponent("1-tiled.png"))
                guard views.count == 3 else { NSApp.terminate(nil); return }
                let (a, b, c) = (views[0], views[1], views[2])
                // The caption says what the simulator runs and the kind of device, not its size in pixels.
                check(views.allSatisfy { !$0.captionText.contains("×") && !$0.captionText.isEmpty } && a.captionText.hasPrefix(first.name),
                      "captions name the simulators without a resolution: " + views.map { "\"\($0.captionText)\"" }.joined(separator: ", "))
                let room = { grid.room }
                /// The devices' pictures on the stage, and how much any two of them overlap.
                func pictures() -> [CGRect] { grid.views.map { $0.convert($0.pictureFrame, to: grid) } }
                func overlap(_ rects: [CGRect]) -> CGFloat {
                    var most: CGFloat = 0
                    for i in rects.indices { for j in rects.indices where j > i { let x = rects[i].intersection(rects[j]); if !x.isNull { most = max(most, x.width * x.height) } } }
                    return most
                }

                // A click on a device's caption only chooses it; a drag from the screen's corner is a touch, not a resize.
                drag(a, from: body(a), by: .zero)
                check(!grid.isArranged && a.frame == views[0].frame, "a click on the caption leaves the stage tiled")
                let long0 = b.pictureLongSide
                drag(b, from: CGPoint(x: b.pictureFrame.maxX - 3, y: b.pictureFrame.maxY - 3), by: CGSize(width: -40, height: -40))
                check(!grid.isArranged && b.pictureLongSide == long0, "a drag from the screen's corner stays the app's")

                // Move: the picture follows the pointer; the rest stay where their pictures were.
                let bPicture = b.convert(b.pictureFrame, to: grid)
                let before = a.frame
                drag(a, from: body(a), by: CGSize(width: 120, height: 60))
                check(grid.isArranged, "arranged once a device is moved")
                check(abs(a.frame.minY - before.minY) > 1 || abs(a.frame.minX - before.minX) > 1, "moved: \(r(before)) -> \(r(a.frame))")
                let bAfter = b.convert(b.pictureFrame, to: grid)
                check(abs(bAfter.minX - bPicture.minX) <= 1.5 && abs(bAfter.minY - bPicture.minY) <= 1.5 && abs(bAfter.width - bPicture.width) <= 2,
                      "the others' pictures stay put: \(r(bPicture)) -> \(r(bAfter))")
                check(room().contains(a.frame), "the moved device stays on the stage")

                // Shrink far past the minimum: it stops there, its shape kept.
                drag(b, from: grip(b), by: CGSize(width: -3000, height: -3000))
                check(abs(b.pictureLongSide - b.minimumLongSide) <= 2, "shrunk to the minimum: long side \(Int(b.pictureLongSide)), minimum \(Int(b.minimumLongSide))")
                let s = b.simulator?.deviceSize ?? .zero
                let shape = b.pictureFrame.width / b.pictureFrame.height, want = s.width / max(s.height, 1)
                check(abs(shape - want) < 0.02, String(format: "shape kept: %.3f against the device's %.3f", shape, want))
                // Grow far past the stage: it stops at the stage's edge.
                drag(b, from: grip(b), by: CGSize(width: 4000, height: 4000))
                check(room().insetBy(dx: -1, dy: -1).contains(b.frame), "grown to the stage's edge: \(r(b.frame)) in \(r(room()))")
                drag(b, from: grip(b), by: CGSize(width: -260, height: -260))
                self.captureWindow(to: dir.appendingPathComponent("2-arranged.png"))

                // Snap: dropped a few points off the tablet's left edge, the phone lines up with it.
                drag(c, from: body(c), by: CGSize(width: -3000, height: -3000))
                check(c.frame.minX == room().minX && c.frame.minY == room().minY, "pushed into the corner stops at it, its body near the stage's edge: \(r(c.frame))")
                let target = CGPoint(x: c.frame.maxX + 6, y: 40)
                drag(a, from: body(a), by: CGSize(width: target.x - a.frame.minX, height: target.y - a.frame.minY))
                check(a.frame.minX == c.frame.maxX, "snapped beside the other device: \(Int(a.frame.minX)) against \(Int(c.frame.maxX))")

                // A click on a device behind another brings it to the front.
                let behind = grid.subviews.firstIndex(of: b)! < grid.subviews.firstIndex(of: c)!
                drag(b, from: CGPoint(x: b.pictureFrame.midX, y: b.pictureFrame.midY), by: .zero)
                check(grid.subviews.firstIndex(of: b)! > grid.subviews.firstIndex(of: c)!, "a click brings a device to the front (it was \(behind ? "behind" : "in front"))")

                // VoiceOver's actions do what a drag does.
                let actions = b.accessibilityCustomActions() ?? []
                check(b.accessibilityLabel()?.isEmpty == false && actions.count == 8, "VoiceOver: \"\(b.accessibilityLabel() ?? "")\", actions \(actions.map(\.name).joined(separator: ", "))")
                let longBefore = b.pictureLongSide, xBefore = b.frame.minX
                _ = actions.first { $0.name == "Make smaller" }?.handler?()
                _ = actions.first { $0.name == "Move right" }?.handler?()
                grid.layoutSubtreeIfNeeded()
                check(b.pictureLongSide < longBefore && b.frame.minX > xBefore, "smaller and moved right by its actions: \(Int(longBefore)) -> \(Int(b.pictureLongSide)), x \(Int(xBefore)) -> \(Int(b.frame.minX))")

                // From the stage's bottom right corner a device still grows: it is moved up and left as it does.
                drag(a, from: body(a), by: CGSize(width: 3000, height: 3000))
                check(abs(a.frame.maxX - room().maxX) <= 1 && abs(a.frame.maxY - room().maxY) <= 1, "pushed into the bottom right corner: \(r(a.frame)) in \(r(room()))")
                let cornered = a.pictureLongSide
                drag(a, from: grip(a), by: CGSize(width: 200, height: 200))
                check(a.pictureLongSide > cornered + 100 && room().insetBy(dx: -1, dy: -1).contains(a.frame),
                      "grown from the bottom right corner, moved up and left: long side \(Int(cornered)) -> \(Int(a.pictureLongSide)), \(r(a.frame))")
                drag(a, from: grip(a), by: CGSize(width: -200, height: -200))

                // The arrangement as one: smaller about the stage's middle, every picture by the same factor and its
                // centre that much nearer the middle; then as large as the stage holds.
                let middle = CGPoint(x: grid.bounds.midX, y: grid.bounds.midY)
                let was = pictures()
                let zoomed = grid.zoom(by: 0.8, about: middle)
                grid.layoutSubtreeIfNeeded()
                let smaller = pictures()
                let factors = zip(was, smaller).map { $1.width / $0.width }
                let moved = zip(was, smaller).map { hypot($1.midX - middle.x - 0.8 * ($0.midX - middle.x), $1.midY - middle.y - 0.8 * ($0.midY - middle.y)) }
                check(zoomed && factors.allSatisfy { abs($0 - 0.8) < 0.02 } && moved.allSatisfy { $0 < 3 },
                      "zoomed out as one: factors " + factors.map { String(format: "%.2f", $0) }.joined(separator: " ") + ", off by " + moved.map { String(format: "%.1f", $0) }.joined(separator: " "))
                check(overlap(smaller) <= overlap(was) + 1, "... and no picture went over another (\(Int(overlap(was))) -> \(Int(overlap(smaller))) points²)")
                for _ in 0..<30 { grid.zoom(by: 0.8, about: middle) }
                grid.layoutSubtreeIfNeeded()
                check(grid.views.allSatisfy { abs($0.pictureLongSide - $0.minimumLongSide) <= 2 } && !grid.zoom(by: 0.8),
                      "zooming out stops with every device at its minimum: " + grid.views.map { "\(Int($0.pictureLongSide))" }.joined(separator: " "))
                grid.zoomToFit()
                grid.layoutSubtreeIfNeeded()
                let all = grid.views.map(\.frame).reduce(CGRect.null) { $0.union($1) }
                check(room().insetBy(dx: -1, dy: -1).contains(all) && (room().width - all.width < 3 || room().height - all.height < 3),
                      "zoomed to fit: the arrangement \(r(all)) fills the stage \(r(room())) one way")
                check(!grid.zoom(by: 1.2), "... and zooming in stops there")

                // A smaller window makes the whole arrangement smaller rather than pushing the devices over each other,
                // and the window as it was shows them where they were put.
                let fitted = grid.views.map(\.frame), apart = overlap(pictures())
                wb.window.setContentSize(NSSize(width: 1100, height: 720))
                wb.window.contentView?.layoutSubtreeIfNeeded()
                grid.layoutSubtreeIfNeeded()
                let squeezed = pictures()
                let ratios = zip(fitted, grid.views.map(\.frame)).map { $1.height / $0.height }
                check(grid.views.allSatisfy { room().insetBy(dx: -1, dy: -1).contains($0.frame) } && overlap(squeezed) <= apart + 1 && ratios.allSatisfy { $0 < 0.95 },
                      "a smaller window shrinks the arrangement as one, nothing over anything: " + grid.views.map { r($0.frame) }.joined(separator: " | "))
                wb.window.setContentSize(NSSize(width: 1500, height: 1000))
                wb.window.contentView?.layoutSubtreeIfNeeded()
                grid.layoutSubtreeIfNeeded()
                check(grid.views.map(\.frame) == fitted, "... and the window as it was puts them back")

                // A name and a status, as an agent's label gives them: the name first in the caption, the status under it.
                a.simulator?.givenName = "Checkout flow"
                a.simulator?.status = "ready for review on the Pages screen"
                wb.refreshCaptions()
                grid.layoutSubtreeIfNeeded()
                let pill = a.subviews.compactMap { $0 as? NSTextField }.first { $0.stringValue == a.statusText }?.frame ?? .zero
                check(a.captionText.hasPrefix("Checkout flow") && a.captionText.contains(first.name) && a.statusText == "ready for review on the Pages screen"
                      && a.bounds.contains(pill) && pill.width > 40,
                      "named and given a status: \"\(a.captionText)\", \"\(a.statusText)\" at \(r(pill)) in \(r(a.bounds))")
                check(a.accessibilityLabel()?.contains("Checkout flow") == true && a.accessibilityLabel()?.contains("ready for review") == true, "VoiceOver reads both: \(a.accessibilityLabel() ?? "")")

                // Kept across a relaunch: forgotten in memory, read back from what was saved.
                let framesBefore = grid.views.map(\.frame)
                let saved = UserDefaults.standard.dictionary(forKey: "stageArrangement")?.count ?? 0
                grid.reloadSavedForCheck()
                check(saved == 3 && grid.isArranged && grid.views.map(\.frame) == framesBefore, "saved (\(saved) places) and put back: " + grid.views.map { r($0.frame) }.joined(separator: " | "))

                // A device opened now gets a free spot rather than the tiles: on this stage, which the others fill,
                // they are made smaller as one until there is room for it.
                let sizesBefore = grid.views.map(\.pictureLongSide)
                wb.openBeside(apk: apk, device: "phone")
                after(4) {
                    grid.layoutSubtreeIfNeeded()
                    let fresh = grid.views.last!
                    let overlaps = grid.views.dropLast().filter { $0.frame.insetBy(dx: 8, dy: 8).intersects(fresh.frame) }.count
                    check(grid.views.count == 4 && grid.isArranged, "a fourth device joins the arrangement")
                    check(overlaps == 0 && room().insetBy(dx: -1, dy: -1).contains(fresh.frame), "... in free room, over no other: \(r(fresh.frame)), overlapping \(overlaps)")
                    let sizesAfter = grid.views.dropLast().map(\.pictureLongSide)
                    check(zip(sizesBefore, sizesAfter).allSatisfy { $1 < $0 - 1 }, "... the others made smaller for it where the stage was full: "
                          + zip(sizesBefore, sizesAfter).map { "\(Int($0)) -> \(Int($1))" }.joined(separator: ", "))
                    // Devices over each other bring the Spread button. (The window is drawn between the steps that
                    // wait, not within one: the next step's picture shows this.)
                    let c = grid.views[2]
                    drag(c, from: body(c), by: CGSize(width: 60, height: 40))
                    let b = grid.views[1]
                    drag(b, from: body(b), by: CGSize(width: c.frame.midX - b.frame.midX + 30, height: c.frame.midY - b.frame.midY))
                    let over = overlap(pictures())
                    check(over > 1000 && grid.hasOverlap && !grid.spreadButton.isHidden && grid.spreadButton.title == "Spread",
                          "a device over another brings the Spread button (\(Int(over)) points² of pictures covered)")
                    // The memory label.
                    after(4) {
                        check(!grid.memoryLabel.isHidden, "memory label shown: \"\(grid.memoryLabel.stringValue)\" (\(grid.memoryLabel.toolTip ?? "")) at \(r(grid.memoryLabel.frame))")
                        check(grid.views.filter(\.hovering).count <= 1, "at most one device shows its close button and grip (\(grid.views.filter(\.hovering).count))")
                        self.captureWindow(to: dir.appendingPathComponent("3-fourth.png"))
                        // Pressed, Spread moves them apart, each near where it was, and makes the four as large as the
                        // stage holds.
                        let centres = grid.views.map { CGPoint(x: $0.frame.midX, y: $0.frame.midY) }
                        grid.spreadButton.performClick(nil)
                        grid.layoutSubtreeIfNeeded()
                        let spread = grid.views.map(\.frame).reduce(CGRect.null) { $0.union($1) }
                        check(overlap(pictures()) == 0 && !grid.hasOverlap, "Spread leaves no device over another: " + grid.views.map { r($0.frame) }.joined(separator: " | "))
                        check(room().insetBy(dx: -1, dy: -1).contains(spread) && (room().width - spread.width < 3 || room().height - spread.height < 3),
                              "... as large as the stage holds: \(r(spread)) in \(r(room()))")
                        // Near where it was: left of what was on its right, above what was under it, for devices that were clear apart.
                        var kept = 0, pairs = 0
                        for i in centres.indices { for j in centres.indices where j > i {
                            let was = CGPoint(x: centres[j].x - centres[i].x, y: centres[j].y - centres[i].y)
                            let now = CGPoint(x: grid.views[j].frame.midX - grid.views[i].frame.midX, y: grid.views[j].frame.midY - grid.views[i].frame.midY)
                            if abs(was.x) > 150 { pairs += 1; if was.x * now.x > 0 { kept += 1 } }
                            if abs(was.y) > 150 { pairs += 1; if was.y * now.y > 0 { kept += 1 } }
                        } }
                        check(kept == pairs && pairs > 0, "... each on the side of the others it was on (\(kept) of \(pairs))")
                        after(2) {
                            check(grid.spreadButton.isHidden, "the Spread button went with the overlap")
                            self.captureWindow(to: dir.appendingPathComponent("3b-spread.png"))
                            // Close with the button on its corner.
                            let closing = fresh.simulator
                            (fresh.subviews.first { $0 is NSButton } as? NSButton)?.performClick(nil)
                            after(1.5) {
                                check(!Engine.shared.simulators.contains { $0 === closing }, "closed with its button")
                                check(grid.views.count == 3 && grid.isArranged, "the rest keep their places (\(grid.views.count))")
                                wb.tidyUp(nil)
                                after(1) {
                                    check(UserDefaults.standard.object(forKey: "stageArrangement") == nil, "Tidy Up forgets the saved places")
                                    check(!grid.isArranged, "Tidy Up tiles them again: " + grid.views.map { r($0.frame) }.joined(separator: " | "))
                                    self.captureWindow(to: dir.appendingPathComponent("4-tidy.png"))
                                    print("[greenroom] arrange: \(failures == 0 ? "passed" : "\(failures) failed")")
                                    NSApp.terminate(nil)
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}
