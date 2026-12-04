import AppKit

/// Device > Checkpoints: save a running simulator's app data under a name, launch from a saved checkpoint on a
/// throwaway clone, copy a checkpoint's name for an agent, or delete one (docs/SDLC-PLAN.md, S4).
final class CheckpointsMenu: NSObject, NSMenuDelegate {
    private let workbench: () -> Workbench?
    init(workbench: @escaping () -> Workbench?) { self.workbench = workbench }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        guard let wb = workbench() else { return }
        let sim = wb.selected.flatMap { $0.isAlive ? $0 : nil }
        let save = menu.addItem(withTitle: "Save Checkpoint…", action: sim == nil ? nil : #selector(Workbench.saveCheckpoint(_:)), keyEquivalent: "")
        save.target = wb
        save.isEnabled = sim != nil
        save.toolTip = sim == nil ? "Open an APK first: a checkpoint saves the chosen simulator's app data" : "Save \(sim!.name)'s app data under a name"
        menu.addItem(.separator())

        let all = Checkpoints.list()
        if all.isEmpty {
            let none = menu.addItem(withTitle: "No Checkpoints Saved", action: nil, keyEquivalent: "")
            none.isEnabled = false
            return
        }
        let targetAPK = wb.checkpointTargetAPK()
        for r in all {
            let sub = NSMenu(title: r.name)
            let launch = sub.addItem(withTitle: "Launch on Throwaway Copy", action: targetAPK == nil ? nil : #selector(Workbench.launchFromCheckpoint(_:)), keyEquivalent: "")
            launch.target = wb
            launch.representedObject = r.name
            launch.isEnabled = targetAPK != nil
            launch.toolTip = targetAPK == nil ? "Select a simulator or session with a build first" : "Start \(targetAPK!.lastPathComponent) on a copy of checkpoint \(r.name)"

            let copy = sub.addItem(withTitle: "Copy Name for Agent", action: #selector(Workbench.copyCheckpointName(_:)), keyEquivalent: "")
            copy.target = wb
            copy.representedObject = r.name

            sub.addItem(.separator())
            let del = sub.addItem(withTitle: "Delete Checkpoint", action: #selector(Workbench.deleteCheckpoint(_:)), keyEquivalent: "")
            del.target = wb
            del.representedObject = [r.name, r.package]

            let size = ByteCountFormatter.string(fromByteCount: Int64(Checkpoints.bytes(r)), countStyle: .file)
            let item = NSMenuItem(title: "\(r.name)  (\(r.package) · \(size))", action: nil, keyEquivalent: "")
            item.submenu = sub
            menu.addItem(item)
        }
    }
}

extension Workbench {
    /// The APK to launch when starting from a checkpoint: the chosen simulator's APK, else the focused session's build.
    func checkpointTargetAPK() -> URL? {
        if let sim = selected { return sim.apk }
        if let s = review.session, let b = sessions.currentBuild(of: s) { return b.apk }
        return nil
    }

    @objc func saveCheckpoint(_ sender: Any?) {
        guard let sim = selected, sim.isAlive else { toast.show("No simulator is running", problem: true); return }
        let alert = NSAlert()
        alert.messageText = "Save Checkpoint"
        alert.informativeText = "Saves \(sim.name)'s app data (sign-ins, databases, settings) under a name so you or an agent can launch any build of this app from it. The app restarts briefly while saving."
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        field.placeholderString = "signed-in"
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard Checkpoints.valid(name) else {
            toast.show(Checkpoints.nameRule, problem: true)
            return
        }
        saveCheckpoint(named: name, from: sim, overwrite: false)
    }

    func saveCheckpoint(named name: String, from sim: Simulator, overwrite: Bool) {
        let apk = sim.apk
        // Opened again, it is on no device: the apps one it shared named to it are left out.
        let options = SharedDevice.withoutPeers(sim.options)
        let slot = DevHooks.value("--data-slots", in: options) ?? ""
        let givenName = sim.givenName
        let label = sim.labelling
        toast.show("Saving checkpoint \"\(name)\"…")
        DeviceData.hold(slot)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            defer { DeviceData.drop(slot) }
            do {
                let plan = try Checkpoints.plan(name, of: sim, overwrite: overwrite)
                DispatchQueue.main.sync { Engine.shared.close(sim) }
                Checkpoints.waitUntilReleased(by: sim)
                _ = try Checkpoints.save(plan, overwrite: overwrite)
                DispatchQueue.main.async {
                    guard let self else { return }
                    let relaunched = self.open(apk, remember: true, options: options, fromAgent: false)
                    if let relaunched {
                        relaunched.givenName = givenName
                        relaunched.labelled(as: label)
                        self.refreshCaptions()
                    }
                    self.toast.show("Saved checkpoint \"\(name)\" (launch with data: \(name))")
                }
            } catch let p as Checkpoints.Problem {
                DispatchQueue.main.async { self?.toast.show(p.message, problem: true) }
            } catch {
                DispatchQueue.main.async { self?.toast.show(error.localizedDescription, problem: true) }
            }
        }
    }

    @objc func launchFromCheckpoint(_ sender: NSMenuItem) {
        guard let name = sender.representedObject as? String else { return }
        launchFromCheckpoint(named: name)
    }

    func launchFromCheckpoint(named name: String) {
        guard let apk = checkpointTargetAPK() else {
            toast.show("Select a simulator or session with a build first", problem: true)
            return
        }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            do {
                let made = try Checkpoints.restore(name, for: apk)
                let opts = Checkpoints.options(made.record, slot: made.slot, own: [])
                DispatchQueue.main.async {
                    guard let self else { Checkpoints.discard(made.slot); return }
                    let sim = self.open(apk, remember: true, options: opts, fromAgent: false)
                    if sim == nil { Checkpoints.discard(made.slot) } else { DeviceData.drop(made.slot) }
                    self.toast.show("Launched \(apk.lastPathComponent) on checkpoint \"\(name)\"")
                }
            } catch let p as Checkpoints.Problem {
                DispatchQueue.main.async { self?.toast.show(p.message, problem: true) }
            } catch {
                DispatchQueue.main.async { self?.toast.show(error.localizedDescription, problem: true) }
            }
        }
    }

    @objc func copyCheckpointName(_ sender: NSMenuItem) {
        guard let name = sender.representedObject as? String else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(name, forType: .string)
        toast.show("Copied checkpoint \"\(name)\" — tell your agent: launch with data \"\(name)\"")
    }

    @objc func deleteCheckpoint(_ sender: NSMenuItem) {
        guard let pair = sender.representedObject as? [String], pair.count == 2 else { return }
        do {
            let deleted = try Checkpoints.delete(pair[0], package: pair[1])
            toast.show("Deleted checkpoint \"\(deleted.name)\"")
        } catch let p as Checkpoints.Problem {
            toast.show(p.message, problem: true)
        } catch {
            toast.show(error.localizedDescription, problem: true)
        }
    }

    /// Command Palette entries for Checkpoints.
    func checkpointPaletteItems() -> [PaletteItem] {
        var out: [PaletteItem] = []
        if selected?.isAlive == true {
            out.append(PaletteItem(id: "checkpoint.save", title: "Save checkpoint…", group: "Checkpoints", symbol: "bookmark.fill",
                                   keywords: "checkpoint data snapshot state save repro") { [weak self] in self?.saveCheckpoint(nil) })
        }
        let hasTarget = checkpointTargetAPK() != nil
        for r in Checkpoints.list() {
            if hasTarget {
                out.append(PaletteItem(id: "checkpoint.launch.\(r.package).\(r.name)", title: "Launch from checkpoint: \(r.name)", group: "Checkpoints",
                                       symbol: "play.square.stack", keywords: "checkpoint data \(r.package) \(r.name)") { [weak self] in
                    self?.launchFromCheckpoint(named: r.name)
                })
            }
            out.append(PaletteItem(id: "checkpoint.copy.\(r.package).\(r.name)", title: "Copy checkpoint name: \(r.name)", group: "Checkpoints",
                                   symbol: "doc.on.doc", keywords: "checkpoint agent \(r.package) \(r.name)") { [weak self] in
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(r.name, forType: .string)
                self?.toast.show("Copied checkpoint \"\(r.name)\"")
            })
        }
        return out
    }
}
