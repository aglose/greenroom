import AppKit

/// The before and after of each criterion, as PNG files and a Markdown table that shows them, for an agent to put in
/// a pull request's description (issue 196). Before is the still frame `check` with `phase: repro` kept of the bug
/// (`Criterion.Repro.picture`), after the one its last `check` with `criterion` kept (`Criterion.picture`). Those are
/// stored downscaled and maybe as JPEG or WebP (`EvidenceImageFormat`); they are written out as PNG, which every
/// place a pull request is read in shows. Nothing is uploaded: the agent does that, and pastes the table.
enum EvidenceExport {
    struct Result {
        /// The Markdown table, its pictures named relative to the folder they are in.
        var table: String
        /// The files written, by name, in the order of the table.
        var files: [String]
        /// What a reader of the table should know and the agent should hear: a frame that is missing, one of a
        /// check that failed, on an older build or beside the session.
        var notes: [String]
    }

    /// The table's file, written beside the pictures.
    static let tableName = "before-after.md"

    static func name(_ index: Int, _ side: String) -> String { "criterion-\(index + 1)-\(side).png" }

    /// Writes the pictures of `criteria` (indices into the spec's) into `folder`, and the table. `build`: the
    /// session's build now, against which an after on an older one is said to be. `crop`: to the nodes the checks
    /// matched, the same part of the screen before and after, with room around it, each outlined.
    static func export(_ spec: Work.Spec, build: String?, criteria: [Int], to folder: URL, crop: Bool) throws -> Result {
        let fm = FileManager.default
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        var rows: [String] = ["| Criterion | Before | After |", "| --- | --- | --- |"]
        var files: [String] = [], notes: [String] = []
        // A picture of an earlier export that this one has nothing for would be taken for this one's: the folder holds
        // what the table shows, and nothing else of that name.
        for f in (try? fm.contentsOfDirectory(atPath: folder.path)) ?? [] where f.range(of: #"^criterion-\d+-(before|after)\.png$"#, options: .regularExpression) != nil {
            try? fm.removeItem(at: folder.appendingPathComponent(f))
        }
        for i in criteria where spec.criteria.indices.contains(i) {
            let c = spec.criteria[i], n = i + 1
            // The after picture is of the last check only when that check looked at the screen: the agent's word or a
            // tool's proof keeps the picture of an earlier one, which is not what the criterion now stands on.
            let after: String? = c.state == .none || !c.seenOnScreen ? nil : c.picture
            let before = c.repro?.picture
            let region: CGRect? = crop ? union([after == nil ? nil : c.region, before == nil ? nil : c.repro?.region]) : nil
            func write(_ picture: String?, _ side: String, own: [Double]?) -> String? {
                guard let picture, let image = load(picture) else { return nil }
                guard let png = render(image, crop: region, outline: crop ? own.flatMap(rect) : nil) else { return nil }
                let file = name(i, side)
                guard (try? png.write(to: folder.appendingPathComponent(file), options: .atomic)) != nil else { return nil }
                files.append(file)
                return file
            }
            let beforeFile = write(before, "before", own: c.repro?.region)
            let afterFile = write(after, "after", own: c.region)

            func lost(_ picture: String) -> String { fm.fileExists(atPath: picture) ? "could not be read or written" : "is gone (pruned with its build)" }
            if let before, beforeFile == nil { notes.append("criterion \(n): its before picture \(lost(before))") }
            else if c.repro == nil { notes.append("criterion \(n): no before: check it with phase repro on the base build to record one") }
            else if beforeFile == nil { notes.append("criterion \(n): its repro kept no picture (it ran beside the session or on no screen)") }
            if let after, afterFile == nil { notes.append("criterion \(n): its after picture \(lost(after))") }
            else if c.state == .none { notes.append("criterion \(n): not checked yet, so no after") }
            else if afterFile == nil {
                notes.append("criterion \(n): no after: " + (c.said != nil ? "its last check was your word, with no picture of its own"
                    : !c.seenOnScreen ? "its last check was via \(c.proof ?? "a tool"), with no picture of its own"
                                      : "its last check kept no picture (it ran beside the session, or the capture failed)"))
            }
            if afterFile != nil, c.state == .failed { notes.append("criterion \(n): its last check FAILED, so its after shows the failure") }
            if afterFile != nil, let on = c.on(build) { notes.append("criterion \(n): its after was checked \(on)") }
            if beforeFile != nil, let b = c.repro?.build, b == build, c.build == build { notes.append("criterion \(n): its before is of the same build as its after") }

            var status = c.state == .failed ? " (**failed**)" : c.state == .none ? " (not checked)" : ""
            if afterFile != nil, let on = c.on(build) { status += " (after \(on))" }
            func cell(_ file: String?, _ side: String, missing: String) -> String { file.map { "![Criterion \(n) \(side)](\($0))" } ?? missing }
            rows.append("| \(n). \(PullVerdict.plain(c.text, cell: true))\(status) | "
                + cell(beforeFile, "before", missing: c.repro == nil ? "not reproduced" : "no picture") + " | "
                + cell(afterFile, "after", missing: c.state == .none ? "not checked" : "no picture") + " |")
        }
        let table = rows.joined(separator: "\n")
        try (table + "\n").write(to: folder.appendingPathComponent(tableName), atomically: true, encoding: .utf8)
        return Result(table: table, files: files, notes: notes)
    }

    /// A stored picture, whatever it was encoded as (ImageIO reads JPEG, PNG and WebP).
    static func load(_ path: String) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    /// A region kept as fractions of the screen, if it is one.
    static func rect(_ r: [Double]) -> CGRect? {
        guard r.count == 4, r[2] > 0, r[3] > 0 else { return nil }
        return CGRect(x: r[0], y: r[1], width: r[2], height: r[3]).intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
    }

    /// What the before and after crop to: both their regions, so the two show the same part of the screen.
    static func union(_ regions: [[Double]?]) -> CGRect? {
        let rects = regions.compactMap { $0.flatMap(rect) }.filter { !$0.isEmpty }
        guard let first = rects.first else { return nil }
        return rects.dropFirst().reduce(first) { $0.union($1) }
    }

    /// The picture as PNG: cropped to `crop` with room around it (fractions of the picture), `outline` drawn round
    /// what was checked. Nil crop: the whole screen.
    static func render(_ image: CGImage, crop: CGRect?, outline: CGRect?) -> Data? {
        let W = CGFloat(image.width), H = CGFloat(image.height)
        var part = CGRect(x: 0, y: 0, width: W, height: H)
        if let crop {
            let node = CGRect(x: crop.minX * W, y: crop.minY * H, width: crop.width * W, height: crop.height * H)
            // Room around it, so it can be told where on the screen it is: as Review's pinned pictures have.
            let margin = max(W * 0.06, min(node.width, node.height) * 0.5)
            var r = node.insetBy(dx: -margin, dy: -margin)
            if r.width < W * 0.6 { r = r.insetBy(dx: -(W * 0.6 - r.width) / 2, dy: 0) }
            if r.height < H * 0.2 { r = r.insetBy(dx: 0, dy: -(H * 0.2 - r.height) / 2) }
            r = r.intersection(part).integral
            if !r.isEmpty { part = r }
        }
        guard let cut = image.cropping(to: part) else { return nil }
        let w = Int(part.width), h = Int(part.height)
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.draw(cut, in: CGRect(x: 0, y: 0, width: w, height: h))
        if let outline {
            // The image's origin is at the top, the context's at the bottom.
            let box = CGRect(x: outline.minX * W - part.minX, y: CGFloat(h) - (outline.maxY * H - part.minY), width: outline.width * W, height: outline.height * H)
            ctx.setStrokeColor(Design.difference.cgColor)
            ctx.setLineWidth(3)
            ctx.stroke(box.insetBy(dx: -2, dy: -2))
        }
        guard let out = ctx.makeImage() else { return nil }
        return NSBitmapImageRep(cgImage: out).representation(using: .png, properties: [:])
    }
}
