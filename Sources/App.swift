import AppKit
import UniformTypeIdentifiers

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var queue: [URL] = []
    private var busy = false
    private var launched = false

    func application(_ application: NSApplication, open urls: [URL]) {
        // Opening all the parts of one archive at once must unpack it once.
        for url in urls.map(Extractor.firstVolume) where !queue.contains(url) { queue.append(url) }
        if launched { next() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        launched = true
        if queue.isEmpty { showWelcome() } else { next() }
    }

    private func next() {
        guard !busy else { return }
        guard !queue.isEmpty else { return NSApp.terminate(nil) }
        busy = true
        run(queue.removeFirst()) {
            self.busy = false
            self.next()
        }
    }

    private func run(_ url: URL, into parent: URL? = nil, password: String? = nil, done: @escaping () -> Void) {
        let progress = ProgressPanel(name: url.lastPathComponent)
        var extractor = Extractor(opening: url)
        extractor.onProgress = { progress.update($0) }

        DispatchQueue.global(qos: .userInitiated).async { [extractor] in
            let result = Result { try extractor.extract(into: parent, password: password) }
            DispatchQueue.main.async {
                progress.close()
                switch result {
                case .success, .failure(ExtractError.cancelled):
                    done()
                case .failure(ExtractError.needPassword), .failure(ExtractError.wrongPassword):
                    guard let entered = self.askPassword(for: url, wrong: password != nil) else { return done() }
                    self.run(url, into: parent, password: entered, done: done)
                case .failure(ExtractError.destinationNotWritable):
                    guard let folder = self.askFolder(for: url) else { return done() }
                    self.run(url, into: folder, password: password, done: done)
                case .failure(ExtractError.failed(let message)):
                    self.showError(message, for: url)
                    done()
                case .failure(let error):
                    self.showError(error.localizedDescription, for: url)
                    done()
                }
            }
        }
    }

    // MARK: - Dialogs

    private func askPassword(for url: URL, wrong: Bool) -> String? {
        let alert = NSAlert()
        alert.messageText = L(wrong ? "password.wrong" : "password.title")
        alert.informativeText = L("password.text", url.lastPathComponent)
        alert.addButton(withTitle: L("password.ok"))
        alert.addButton(withTitle: L("cancel"))
        let field = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 230, height: 24))
        field.placeholderString = L("password.placeholder")
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        let submit = SubmitOnReturn(alert.buttons[0])
        field.delegate = submit
        defer { withExtendedLifetime(submit) {} }
        guard present(alert) == .alertFirstButtonReturn else { return nil }
        return field.stringValue
    }

    private func askFolder(for url: URL) -> URL? {
        let panel = NSOpenPanel()
        panel.message = L("folder.text", url.lastPathComponent)
        panel.prompt = L("folder.ok")
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        NSApp.activate(ignoringOtherApps: true)
        return panel.runModal() == .OK ? panel.url : nil
    }

    private func showError(_ message: String, for url: URL) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = L("error.title", url.lastPathComponent)
        alert.informativeText = message
        _ = present(alert)
    }

    private func showWelcome() {
        let alert = NSAlert()
        alert.messageText = "RarOpener"
        let ours = Bundle.main.bundleIdentifier
        let current = NSWorkspace.shared.urlForApplication(toOpen: .rar)
        if let current, Bundle(url: current)?.bundleIdentifier != ours {
            alert.informativeText = L("welcome.other", current.deletingPathExtension().lastPathComponent)
            alert.addButton(withTitle: L("welcome.make_default"))
            alert.addButton(withTitle: L("cancel"))
            guard present(alert) == .alertFirstButtonReturn else { return next() }
            NSWorkspace.shared.setDefaultApplication(at: Bundle.main.bundleURL, toOpen: .rar) { _ in
                DispatchQueue.main.async { self.next() }
            }
        } else {
            LSRegisterURL(Bundle.main.bundleURL as CFURL, true)
            alert.informativeText = L("welcome.ready")
            _ = present(alert)
            next()
        }
    }

    private func present(_ alert: NSAlert) -> NSApplication.ModalResponse {
        NSApp.activate(ignoringOtherApps: true)
        return alert.runModal()
    }
}

/// Return in a text field inside an alert does not reach the default button by itself.
final class SubmitOnReturn: NSObject, NSTextFieldDelegate {
    private let button: NSButton
    init(_ button: NSButton) { self.button = button }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard selector == #selector(NSResponder.insertNewline) else { return false }
        button.performClick(nil)
        return true
    }
}

/// Small window with a progress bar. Shows up only when unpacking takes a noticeable time.
final class ProgressPanel: NSObject {
    private let panel: NSPanel
    private let bar = NSProgressIndicator()
    private let lock = NSLock()
    private var cancelled = false
    private var closed = false
    private var lastValue = -1.0

    init(name: String) {
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 380, height: 84),
                        styleMask: [.titled], backing: .buffered, defer: true)
        super.init()
        panel.title = "RarOpener"
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false

        let label = NSTextField(labelWithString: L("progress", name))
        label.lineBreakMode = .byTruncatingMiddle
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        bar.isIndeterminate = false
        bar.maxValue = 1
        let cancel = NSButton(title: L("cancel"), target: self, action: #selector(cancelPressed))
        cancel.keyEquivalent = "\u{1b}"
        cancel.setContentHuggingPriority(.required, for: .horizontal)

        let row = NSStackView(views: [bar, cancel])
        let stack = NSStackView(views: [label, row])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.edgeInsets = NSEdgeInsets(top: 14, left: 18, bottom: 14, right: 18)
        panel.contentView = stack
        NSLayoutConstraint.activate([
            stack.widthAnchor.constraint(equalToConstant: 380),
            row.widthAnchor.constraint(equalToConstant: 344),
        ])

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            guard let self, !self.closed else { return }
            self.panel.center()
            NSApp.activate(ignoringOtherApps: true)
            self.panel.makeKeyAndOrderFront(nil)
        }
    }

    /// Called on the extracting thread.
    func update(_ value: Double) -> Bool {
        if value - lastValue >= 0.005 {
            lastValue = value
            DispatchQueue.main.async { self.bar.doubleValue = value }
        }
        lock.lock()
        defer { lock.unlock() }
        return !cancelled
    }

    func close() {
        closed = true
        panel.orderOut(nil)
    }

    @objc private func cancelPressed() {
        lock.lock()
        cancelled = true
        lock.unlock()
    }
}

extension UTType {
    static let rar = UTType(filenameExtension: "rar") ?? UTType(importedAs: "com.rarlab.rar-archive")
}

/// The menu is never visible, but ⌘V and ⌘A in the password field work only through it.
func makeMenu() -> NSMenu {
    let edit = NSMenu(title: "Edit")
    edit.addItem(withTitle: "Cut", action: #selector(NSText.cut), keyEquivalent: "x")
    edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
    edit.addItem(withTitle: "Paste", action: #selector(NSText.paste), keyEquivalent: "v")
    edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll), keyEquivalent: "a")
    let main = NSMenu()
    main.addItem(NSMenuItem())
    let item = NSMenuItem()
    item.submenu = edit
    main.addItem(item)
    return main
}
