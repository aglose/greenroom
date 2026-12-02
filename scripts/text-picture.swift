// What a command printed, as a PNG, for a pull request whose change has no window to show (.claude/skills/pr-screenshots).
// It takes the output from a pipe and draws all of it: nothing on the person's screen is in the picture.
//   set -o pipefail; COMMAND 2>&1 | swift scripts/text-picture.swift OUT.png "COMMAND"
// The home folder and this Mac's name and user are replaced: the picture will be public.
import AppKit

let args = CommandLine.arguments
guard args.count == 3 else { FileHandle.standardError.write(Data("usage: COMMAND | swift text-picture.swift OUT.png TITLE\n".utf8)); exit(2) }
var text = String(decoding: FileHandle.standardInput.readDataToEndOfFile(), as: UTF8.self)
// An empty picture would pass for one of a command that worked.
guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
    FileHandle.standardError.write(Data("nothing was printed\n".utf8)); exit(1)
}
text = "$ " + args[2] + "\n" + text
text = text.replacingOccurrences(of: "\u{1B}\\[[0-9;?]*[A-Za-z]", with: "", options: .regularExpression)
text = text.replacingOccurrences(of: NSHomeDirectory(), with: "~")
for name in [ProcessInfo.processInfo.hostName, Host.current().localizedName ?? "", NSUserName()] where name.count > 2 {
    text = text.replacingOccurrences(of: name, with: "…")
}
let lines = text.components(separatedBy: "\n")
guard lines.count <= 200 else { FileHandle.standardError.write(Data("\(lines.count) lines: pipe the part that shows it (200 at most)\n".utf8)); exit(1) }

let style = NSMutableParagraphStyle()
style.lineBreakMode = .byWordWrapping
let drawn = NSAttributedString(string: text, attributes: [
    .font: NSFont.monospacedSystemFont(ofSize: 12, weight: .regular),
    .foregroundColor: NSColor(white: 0.9, alpha: 1), .paragraphStyle: style])
// 120 columns of text, what this repository wraps at, with room to spare.
let width: CGFloat = 960, pad: CGFloat = 16
let options: NSString.DrawingOptions = [.usesLineFragmentOrigin, .usesFontLeading]
let height = ceil(drawn.boundingRect(with: NSSize(width: width - 2 * pad, height: .greatestFiniteMagnitude), options: options).height) + 2 * pad
guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(width * 2), pixelsHigh: Int(height * 2), bitsPerSample: 8,
                                 samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                 bytesPerRow: 0, bitsPerPixel: 0) else { exit(1) }
rep.size = NSSize(width: width, height: height)
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
NSColor(white: 0.11, alpha: 1).setFill()
NSRect(x: 0, y: 0, width: width, height: height).fill()
drawn.draw(with: NSRect(x: pad, y: pad, width: width - 2 * pad, height: height - 2 * pad), options: options)
guard let png = rep.representation(using: .png, properties: [:]) else { exit(1) }
do { try png.write(to: URL(fileURLWithPath: args[1])) } catch {
    FileHandle.standardError.write(Data("\(error.localizedDescription)\n".utf8)); exit(1)
}
