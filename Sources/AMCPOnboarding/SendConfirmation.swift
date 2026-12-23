import AppKit
import AMCPCore

@MainActor
public enum SendConfirmation {
    public static let seconds = 45
    /// Reads a `SendPreview` from stdin. Prints "send" only after a click on Send; every other outcome prints "decline".
    public static func run() -> Never {
        guard let preview = try? JSONDecoder().decode(SendPreview.self, from: FileHandle.standardInput.readDataToEndOfFile()) else { exit(2) }
        let application = NSApplication.shared
        application.setActivationPolicy(.accessory)
        let alert = alert(for: preview)
        application.activate()
        print(alert.runModal() == .alertFirstButtonReturn ? "send" : "decline")
        exit(0)
    }
    static func alert(for preview: SendPreview) -> NSAlert {
        let font = NSFont.systemFont(ofSize: NSFont.systemFontSize)
        let needed = NSAttributedString(string: preview.text, attributes: [.font: font])
            .boundingRect(with: NSSize(width: 390, height: CGFloat.greatestFiniteMagnitude), options: [.usesLineFragmentOrigin, .usesFontLeading]).height + 20
        let height = min(max(needed, 80), 320)
        let alert = NSAlert()
        alert.messageText = "Send this message?"
        alert.informativeText = "To: \(preview.title)\n\(preview.detail)\n\nAn AI client asked AMCP to send the text below from your Messages account. This request expires after \(seconds) seconds."
        // Hidden text is the easiest way to make a person approve something they did not see.
        if needed > height { alert.informativeText += "\n\n⚠️ This message is longer than the box: \(preview.text.count) characters. Scroll to the end before you send it." }
        let send = alert.addButton(withTitle: "Send")
        let decline = alert.addButton(withTitle: "Don’t Send")
        // Return must not send: the dialog can take focus while the person types somewhere else.
        send.keyEquivalent = ""
        decline.keyEquivalent = "\u{1b}"
        let scroll = NSTextView.scrollableTextView()
        scroll.frame = NSRect(x: 0, y: 0, width: 420, height: height)
        scroll.scrollerStyle = .legacy
        scroll.autohidesScrollers = false
        scroll.borderType = .bezelBorder
        if let text = scroll.documentView as? NSTextView {
            text.string = preview.text
            text.isEditable = false
            text.font = font
            text.textContainerInset = NSSize(width: 6, height: 6)
            text.setAccessibilityLabel("Message text")
        }
        alert.accessoryView = scroll
        alert.window.level = .floating
        return alert
    }
}
