import Foundation
import AMCPCore

/// Formatting of one stretch of note text. `length` counts UTF-16 units.
struct AttributeRun: Equatable {
    struct Attachment: Equatable { let identifier: String?, type: String }
    enum Paragraph: Equatable { case body, title, heading, subheading, code, bullet, numbered, check(Bool) }
    var length = 0
    var paragraph = Paragraph.body
    var indent = 0
    var quote = false
    var bold = false, italic = false, strikethrough = false
    var link: String?
    var attachment: Attachment?

    init() {}
    init(_ data: Data) throws {
        let run = try ProtoFields(data)
        length = max(0, run.integer(1) ?? 0)
        if let style = try run.message(2) {
            paragraph = switch style.integer(1) ?? -1 {
            case 0: .title
            case 1: .heading
            case 2: .subheading
            case 4: .code
            case 100, 101: .bullet
            case 102: .numbered
            case 103: .check(try style.message(5)?.integer(2) == 1)
            default: .body
            }
            // Bounded, because the indent decides how many spaces are written.
            indent = min(max(0, style.integer(4) ?? 0), 16)
            quote = style.integer(8) == 1
        }
        let weight = run.integer(5) ?? 0
        bold = weight == 1 || weight == 3
        italic = weight == 2 || weight == 3
        strikethrough = run.integer(7) == 1
        // Both are written once per line or mark, so a long one in a short note could fill the memory.
        link = run.string(9).flatMap { $0.isEmpty || $0.utf8.count > 4_096 ? nil : $0 }
        if let info = try run.message(12) { attachment = Attachment(identifier: info.string(1), type: String((info.string(2) ?? "").prefix(100))) }
    }
    /// Notes splits text into runs at places that show no change. Joined, they get one pair of markers.
    static func merged(_ runs: [AttributeRun]) -> [AttributeRun] {
        var result: [AttributeRun] = []
        for run in runs {
            if var last = result.last, last.attachment == nil {
                let length = last.length
                last.length = run.length
                if last == run { result[result.count - 1].length = length + run.length; continue }
            }
            result.append(run)
        }
        return result
    }
}

enum MarkdownRenderer {
    static let maximumBytes = 4 * 1024 * 1024
    static func render(_ text: String, runs: [AttributeRun], attachment: (String?, String) -> String?) throws -> String {
        var written = 0
        let units = Array(text.utf16)
        var lines: [String] = []
        // Counters of the open numbered lists, by indent.
        var numbers: [Int: Int] = [:]
        var inCode = false
        var line = "", first: AttributeRun?

        func count(_ text: String) throws {
            written += text.utf8.count
            guard written <= maximumBytes else { throw AMCPError.unavailable("This note is too large to read") }
        }
        func finishLine() throws {
            let style = first ?? AttributeRun()
            let code = style.paragraph == .code
            if code != inCode { lines.append("```"); inCode = code }
            if style.paragraph == .numbered { numbers = numbers.filter { $0.key <= style.indent }; numbers[style.indent, default: 0] += 1 }
            else if case .bullet = style.paragraph { numbers = numbers.filter { $0.key < style.indent } }
            else { numbers = [:] }
            let indent = String(repeating: "    ", count: style.indent), quote = style.quote ? "> " : ""
            // An empty heading or list row has no text to mark.
            if line.trimmingCharacters(in: .whitespaces).isEmpty, !code { lines.append(quote) }
            else {
                let marker = switch style.paragraph {
                case .title: "# "
                case .heading: "## "
                case .subheading: "### "
                case .bullet: indent + "- "
                case .numbered: indent + "\(numbers[style.indent, default: 1]). "
                case .check(let done): indent + (done ? "- [x] " : "- [ ] ")
                case .body, .code: ""
                }
                try count(marker)
                lines.append((code ? "" : quote) + marker + line)
            }
            line = ""; first = nil
        }
        func append(_ slice: ArraySlice<UInt16>, _ run: AttributeRun) throws {
            // U+2028 is a line break inside one paragraph.
            let pieces = String(decoding: slice, as: UTF16.self).replacingOccurrences(of: "\u{2028}", with: "\n").components(separatedBy: "\n")
            for (index, piece) in pieces.enumerated() {
                if index > 0 { if first == nil { first = run }; try finishLine() }
                guard !piece.isEmpty else { continue }
                if first == nil { first = run }
                let styled = try inline(piece, run, attachment, budget: maximumBytes - written)
                try count(styled)
                line += styled
            }
        }
        var offset = 0
        for run in AttributeRun.merged(runs) {
            let end = min(units.count, offset + min(run.length, units.count))
            try append(units[offset..<end], run)
            offset = end
        }
        // Text that no run covers still belongs to the note.
        if offset < units.count { try append(units[offset...], AttributeRun()) }
        try finishLine()
        if inCode { lines.append("```") }
        return lines.joined(separator: "\n")
    }

    private static func inline(_ text: String, _ run: AttributeRun, _ attachment: (String?, String) -> String?, budget: Int) throws -> String {
        let marks = text.unicodeScalars.count { $0 == "\u{FFFC}" }
        if marks > 0 {
            let name = String((run.attachment.flatMap { attachment($0.identifier, $0.type) } ?? placeholder(run.attachment?.type ?? "")).prefix(2_000))
            // Checked before the replacement: one run can cover a million marks.
            guard marks * name.utf8.count <= budget else { throw AMCPError.unavailable("This note is too large to read") }
            return text.replacingOccurrences(of: "\u{FFFC}", with: name)
        }
        guard run.paragraph != .code else { return text }
        // Markdown does not close a marker after a space, so spaces stay outside.
        let core = text.trimmingCharacters(in: .whitespaces)
        guard !core.isEmpty, let range = text.range(of: core) else { return text }
        var styled = core
        if let link = run.link, link != core { styled = "[\(core)](\(link.replacingOccurrences(of: " ", with: "%20").replacingOccurrences(of: ")", with: "%29")))" }
        if run.strikethrough { styled = "~~\(styled)~~" }
        if run.italic { styled = "*\(styled)*" }
        let heading = [.title, .heading, .subheading].contains(run.paragraph)
        if run.bold, !heading { styled = "**\(styled)**" }
        return text[..<range.lowerBound] + styled + text[range.upperBound...]
    }
    private static func placeholder(_ type: String) -> String {
        switch type {
        case "": "[attachment]"
        case "com.apple.notes.table": "[table]"
        case let drawing where drawing.contains("drawing") || drawing.contains("com.apple.paper"): "[drawing]"
        default: "[attachment: \(type)]"
        }
    }
}
