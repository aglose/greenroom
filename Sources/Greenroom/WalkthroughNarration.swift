import AppKit
import ImageIO

/// What an agent says at a stop of a walkthrough (`highlight` steps with a `body`), read in the Session panel beside
/// the simulator (#238): its Markdown as blocks SwiftUI can draw, and the step's before picture made small.
enum Narration {
    /// One block of a body: a paragraph, a heading, a list item (with its bullet or number), a quote or code.
    struct Block: Equatable {
        enum Kind: Equatable { case paragraph, heading, item(String), quote, code }
        var kind: Kind
        var text: AttributedString
    }

    /// The last body read and its blocks (main thread): the panel is made again whenever a mark moves (a scroll), and
    /// the body of the step shown is the same each time.
    private static var last: (source: String, blocks: [Block])?

    static func blocks(_ markdown: String) -> [Block] {
        if let last, last.source == markdown { return last.blocks }
        let made = parse(markdown)
        last = (markdown, made)
        return made
    }

    /// Markdown's blocks by their lines, and the inline Markdown of each by Foundation. SwiftUI's `Text` draws the
    /// inline part (bold, italics, code, links) of an `AttributedString` but runs block elements together, so the
    /// blocks are found here and drawn one by one.
    static func parse(_ markdown: String) -> [Block] {
        var out: [Block] = []
        var paragraph: [String] = []
        var code: [String]?
        // Whether the line before was a quote's: lines of one quote stay one block, a blank line ends it.
        var quoting = false
        func flush() {
            guard !paragraph.isEmpty else { return }
            out.append(Block(kind: .paragraph, text: inline(paragraph.joined(separator: " "))))
            paragraph = []
        }
        for raw in markdown.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n", omittingEmptySubsequences: false).map(String.init) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            let wasQuoting = quoting
            quoting = false
            if var lines = code {
                if line.hasPrefix("```") {
                    out.append(Block(kind: .code, text: AttributedString(lines.joined(separator: "\n"))))
                    code = nil
                } else {
                    lines.append(raw)
                    code = lines
                }
                continue
            }
            if line.hasPrefix("```") { flush(); code = []; continue }
            if line.isEmpty { flush(); continue }
            if let hashes = line.firstIndex(where: { $0 != "#" }), line.hasPrefix("#"), line.distance(from: line.startIndex, to: hashes) <= 6, line[hashes] == " " {
                flush()
                out.append(Block(kind: .heading, text: inline(String(line[hashes...]).trimmingCharacters(in: .whitespaces))))
                continue
            }
            if let (marker, rest) = item(line) {
                flush()
                out.append(Block(kind: .item(marker), text: inline(rest)))
                continue
            }
            if line.hasPrefix(">") {
                flush()
                let words = inline(String(line.dropFirst()).trimmingCharacters(in: .whitespaces))
                quoting = true
                if wasQuoting, let previous = out.last, previous.kind == .quote {
                    out[out.count - 1].text = previous.text + AttributedString(" ") + words
                } else {
                    out.append(Block(kind: .quote, text: words))
                }
                continue
            }
            paragraph.append(line)
        }
        if let lines = code { out.append(Block(kind: .code, text: AttributedString(lines.joined(separator: "\n")))) }
        flush()
        return out
    }

    /// A list item's bullet (`•`, or its number) and its words, or nil for a line that is none.
    private static func item(_ line: String) -> (String, String)? {
        for bullet in ["- ", "* ", "+ "] where line.hasPrefix(bullet) {
            return ("•", String(line.dropFirst(2)).trimmingCharacters(in: .whitespaces))
        }
        let digits = line.prefix { $0.isASCII && $0.isNumber }
        guard (1...3).contains(digits.count) else { return nil }
        let after = line.dropFirst(digits.count)
        guard after.hasPrefix(". ") || after.hasPrefix(") ") else { return nil }
        return ("\(digits).", String(after.dropFirst(2)).trimmingCharacters(in: .whitespaces))
    }

    /// Inline Markdown. A link opens in the browser only when it is a web address: the body is the agent's words,
    /// and a click on a `file:` or an app's own scheme would open what the person did not see.
    static func inline(_ text: String) -> AttributedString {
        var a = (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(text)
        let unsafe = a.runs.compactMap { run -> Range<AttributedString.Index>? in
            guard let link = run.link else { return nil }
            return ["http", "https"].contains(link.scheme?.lowercased() ?? "") ? nil : run.range
        }
        for range in unsafe { a[range].link = nil }
        return a
    }

    // MARK: The before picture

    /// The picture made no larger than `longest` pixels along its longer side, read straight to that size: a phone's
    /// screenshot is drawn about 300 points wide in the panel, and its full size would be ten megabytes kept for it.
    static func thumbnail(_ file: URL, longest: Int) -> NSImage? {
        guard let source = CGImageSourceCreateWithURL(file as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                        kCGImageSourceThumbnailMaxPixelSize: longest, kCGImageSourceShouldCacheImmediately: true]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
    }

    /// A picture's width and height in pixels, from its header (not the whole of it); nil for a file that is none.
    static func pictureSize(_ file: URL) -> (width: Int, height: Int)? {
        guard let source = CGImageSourceCreateWithURL(file as CFURL, nil), CGImageSourceGetCount(source) > 0,
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else { return nil }
        let w = props[kCGImagePropertyPixelWidth] as? Int ?? 0, h = props[kCGImagePropertyPixelHeight] as? Int ?? 0
        return w > 0 && h > 0 ? (w, h) : nil
    }

    /// The most pixels along a side a before picture may have: a PNG is decoded whole before it is made small, and a
    /// compressed one of a single colour can be a few megabytes on disk and gigabytes once read. A phone's
    /// screenshot is under 4000.
    static let largestSide = 8000
}
