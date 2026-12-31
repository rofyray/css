import AppKit
import CoreImage.CIFilterBuiltins

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var engine: Engine!
    private var server: ControlServer!
    private var item: NSStatusItem!
    private var window: NSWindow?

    func applicationDidFinishLaunching(_ notification: Notification) {
        engine = Engine()
        server = ControlServer(engine: engine) { [weak self] reason in self?.reportServerFailure(reason) }

        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        // A template image, so macOS draws it dark or light to suit the menu bar.
        let mark = Bundle.main.url(forResource: "mark", withExtension: "svg").flatMap(NSImage.init(contentsOf:))
            ?? NSImage(systemSymbolName: "hifispeaker.2.fill", accessibilityDescription: nil)
        mark?.isTemplate = true
        mark?.size = NSSize(width: 18, height: 18)
        mark?.accessibilityDescription = "CSS"
        item.button?.image = mark
        let menu = NSMenu()
        menu.addItem(withTitle: "Open controls", action: #selector(openControls), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Control from iPhone", action: #selector(showPhoneCode), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Stop all sound", action: #selector(stopSound), keyEquivalent: "").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit CSS", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        item.menu = menu
    }

    func applicationWillTerminate(_ notification: Notification) { engine.shutDown() }

    private func reportServerFailure(_ reason: String) {
        let alert = NSAlert()
        alert.messageText = "CSS can't show its controls"
        alert.informativeText = "Another app may be using port \(ControlServer.port). Quit that app, then open CSS again.\n\n\(reason)"
        alert.addButton(withTitle: "Quit CSS")
        NSApp.activate()
        alert.runModal()
        NSApp.terminate(nil)
    }

    @objc private func stopSound() { engine.choose(nil) }

    @objc private func openControls() {
        NSWorkspace.shared.open(URL(string: server.link(host: "127.0.0.1"))!)
    }

    @objc private func showPhoneCode() {
        let link = server.link(host: ProcessInfo.processInfo.hostName)
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(link.utf8)
        guard let code = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 8, y: 8)) else { return }
        let rep = NSCIImageRep(ciImage: code)
        let image = NSImage(size: rep.size)
        image.addRepresentation(rep)

        let text = NSTextField(wrappingLabelWithString:
            "Scan this with your iPhone's camera. The phone must be on the same Wi-Fi as this Mac. Anyone with this code can control your speakers.")
        text.alignment = .center
        text.preferredMaxLayoutWidth = 300
        let stack = NSStackView(views: [NSImageView(image: image), text])
        stack.orientation = .vertical
        stack.spacing = 16
        stack.edgeInsets = NSEdgeInsets(top: 24, left: 24, bottom: 24, right: 24)

        let window = self.window ?? NSWindow(contentRect: .zero, styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = "Control from iPhone"
        window.isReleasedWhenClosed = false
        window.contentView = stack
        window.setContentSize(stack.fittingSize)
        window.center()
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        self.window = window
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()

// A plain "kill" should quit the same way as the menu does, so the AirPlay receiver stops too.
signal(SIGTERM, SIG_IGN)
// A sender for a network speaker can go away while CSS is handing it sound. That must not end CSS.
signal(SIGPIPE, SIG_IGN)
let quitSignal = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
quitSignal.setEventHandler { NSApp.terminate(nil) }
quitSignal.resume()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
