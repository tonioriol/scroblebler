import AppKit

/// Lets the user save the log to attach it to a GitHub issue. The app never sends it.
@MainActor
enum ProblemReport {
    static func show() {
        let alert = NSAlert()
        alert.messageText = "Report a problem"
        alert.informativeText = """
            Scroblebler keeps a log of what it does and what goes wrong. It stays on this Mac unless you share it. \
            To report a problem, save the log and attach it to a new issue at github.com/tonioriol/scroblebler/issues.

            It shows what you played, in which apps, and your usernames. It leaves out passwords and login keys. \
            Issues are public, so check the saved file first.
            """
        alert.addButton(withTitle: "Save Log…")
        alert.addButton(withTitle: "Cancel")
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Scroblebler log.txt"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            Logger.info("Log saved by the user", log: Logger.ui)
            try LogFile.shared.contents().write(to: url)
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } catch {
            Logger.error("Failed to save the log: \(error)", log: Logger.ui)
            NSAlert(error: error).runModal()
        }
    }
}
