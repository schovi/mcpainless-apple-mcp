import Foundation
import AMCPCore

/// The two side effects of `messages_send`. Tests replace both, so verification never sends a real message.
public struct MessageSender: Sendable {
    /// Shows the recipient and full text to the person at the Mac. True only after an explicit Send.
    public var confirm: @Sendable (SendPreview) throws -> Bool
    /// Asks Messages to send. Throws `denied` when macOS blocks control of Messages and `unavailable` when Messages rejects the request.
    public var send: @Sendable (_ mode: String, _ target: String, _ service: String, _ text: String) throws -> Void
    /// How long to wait for Messages to record the outgoing message.
    public var receiptDeadline: TimeInterval
    public init(receiptDeadline: TimeInterval = 8, confirm: @escaping @Sendable (SendPreview) throws -> Bool,
                send: @escaping @Sendable (_ mode: String, _ target: String, _ service: String, _ text: String) throws -> Void) {
        self.receiptDeadline = receiptDeadline; self.confirm = confirm; self.send = send
    }

    static let osascript = URL(fileURLWithPath: "/usr/bin/osascript")
    /// Fixed template. Recipient and text arrive as arguments and never become script source.
    public static let script = """
        on run argv
            set theText to item 1 of argv
            set theMode to item 2 of argv
            set theTarget to item 3 of argv
            set theService to item 4 of argv
            tell application "Messages"
                if theMode is "chat" then
                    send theText to chat id theTarget
                else
                    if theService is "SMS" then
                        set theAccount to 1st account whose service type = SMS
                    else
                        set theAccount to 1st account whose service type = iMessage
                    end if
                    send theText to participant theTarget of theAccount
                end if
            end tell
        end run
        """

    /// `confirmExecutable` is the bundled amcpd, which shows the dialog in its `--confirm-send` mode.
    public static func system(confirmExecutable: URL, confirmSeconds: TimeInterval = 45) -> MessageSender {
        MessageSender(confirm: { preview in
            // A dialog that nobody answers is killed at the deadline and counts as declined.
            let result = try runProcess(confirmExecutable, ["--confirm-send"], input: JSONEncoder().encode(preview), deadline: confirmSeconds)
            return result.status == 0 && String(decoding: result.output, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) == "send"
        }, send: { mode, target, service, text in
            // The script comes from stdin so that no argument can be parsed as an osascript option.
            let result = try runProcess(osascript, ["-l", "AppleScript", "-", text, mode, target, service], input: Data(script.utf8), deadline: 15)
            // A timeout says nothing about delivery; the receipt check decides.
            guard result.status != 0, !result.timedOut else { return }
            throw rejection(result.errors)
        })
    }

    static func rejection(_ diagnostics: String) -> AMCPError {
        if diagnostics.contains("(-1743)") || diagnostics.contains("(-1744)") {
            return .denied("macOS does not allow AMCP to control Messages. Allow it in System Settings > Privacy & Security > Automation > AMCP, then send again. Nothing was sent.")
        }
        // Only the numeric code is passed on; the full diagnostic can quote the message.
        let code = diagnostics.range(of: #"\(-?\d+\)"#, options: .regularExpression).map { " " + diagnostics[$0] } ?? ""
        return .unavailable(diagnostics.contains("(-1728)") ? "Messages cannot address this conversation\(code)." : "Messages rejected the send request\(code).")
    }

    /// Sends one harmless read event so macOS shows its consent prompt for controlling Messages. True when allowed.
    public static func requestAutomation() throws -> Bool {
        try runProcess(osascript, ["-e", "tell application \"Messages\" to count accounts"], input: Data(), deadline: 120).status == 0
    }
}
