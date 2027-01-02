import SwiftUI

@main @MainActor final class TernApp: NSObject, NSApplicationDelegate {
  private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
  private static let menuIcon: NSImage = {
    let image = NSImage(size: NSSize(width: 18, height: 18), flipped: true) { _ in
      // Keep the logo’s 96-unit coordinates, cropping the colored tile and shadow.
      guard let context = NSGraphicsContext.current?.cgContext else { return false }
      context.saveGState()
      defer { context.restoreGState() }
      context.scaleBy(x: 0.22, y: 0.22)
      context.translateBy(x: -8, y: -5)
      context.move(to: CGPoint(x: 19, y: 8))
      context.addCurve(
        to: CGPoint(x: 64, y: 38), control1: CGPoint(x: 28, y: 23), control2: CGPoint(x: 51, y: 21))
      context.addCurve(
        to: CGPoint(x: 88, y: 34), control1: CGPoint(x: 71, y: 28), control2: CGPoint(x: 82, y: 28))
      context.addCurve(
        to: CGPoint(x: 43, y: 70), control1: CGPoint(x: 70, y: 38), control2: CGPoint(x: 80, y: 67))
      context.addQuadCurve(to: CGPoint(x: 14, y: 84), control: CGPoint(x: 28, y: 71))
      context.addQuadCurve(to: CGPoint(x: 29, y: 67), control: CGPoint(x: 20, y: 73))
      context.addLine(to: CGPoint(x: 10, y: 73))
      context.addCurve(
        to: CGPoint(x: 55, y: 51), control1: CGPoint(x: 31, y: 64), control2: CGPoint(x: 35, y: 51))
      context.addCurve(
        to: CGPoint(x: 19, y: 8), control1: CGPoint(x: 34, y: 48), control2: CGPoint(x: 21, y: 27))
      context.closePath()
      context.setFillColor(gray: 0, alpha: 1)
      context.fillPath()
      return true
    }
    image.isTemplate = true
    return image
  }()
  private lazy var popup: NSPopover = {
    let popup = NSPopover()
    popup.behavior = .transient
    let host = NSHostingController(rootView: AnyView(Panel(m: model) { [weak popup] in popup?.performClose(nil) }))
    host.sizingOptions = [.preferredContentSize]
    popup.contentViewController = host
    return popup
  }()
  private let model = Model()
  #if DEBUG
  private var livePanel: Task<Void, Never>?
  private func startLivePanel() {
    livePanel = Task { [weak self] in
      await PanelCompiler.watch { factory in
        guard let self else { return }
        while self.model.screen == .edit || !self.model.busy.isEmpty {
          do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
        }
        let popup = self.popup
        guard let host = popup.contentViewController as? NSHostingController<AnyView> else { return }
        host.rootView = factory.make(self.model) { [weak popup] in popup?.performClose(nil) }
      }
    }
  }
  #endif
  private var signals = [DispatchSourceSignal]()
  static func main() throws {
    umask(0o077)
    try FileManager.default.createDirectory(at: storage, withIntermediateDirectories: true)
    let fd = open(storage.appendingPathComponent("lock").path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
    guard fd >= 0, flock(fd, LOCK_EX | LOCK_NB) == 0 else { return }
    defer { close(fd) }
    let app = NSApplication.shared
    let delegate = TernApp()
    app.setActivationPolicy(.accessory)
    app.delegate = delegate
    withExtendedLifetime(delegate) { app.run() }
  }
  func applicationDidFinishLaunching(_ notification: Notification) {
    let menu = NSMenu()
    let application = NSMenu(title: "Tern")
    menu.addItem(withTitle: "Tern", action: nil, keyEquivalent: "").submenu = application
    application.addItem(withTitle: "退出 Tern", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
    let edit = NSMenu(title: "编辑")
    menu.addItem(withTitle: "编辑", action: nil, keyEquivalent: "").submenu = edit
    for (name, key, action) in [
      ("剪切", "x", "cut:"), ("复制", "c", "copy:"), ("粘贴", "v", "paste:"), ("全选", "a", "selectAll:"),
    ] { edit.addItem(withTitle: name, action: NSSelectorFromString(action), keyEquivalent: key) }
    NSApp.mainMenu = menu
    item.button?.image = Self.menuIcon
    item.button?.setAccessibilityLabel("Tern")
    item.button?.target = self
    item.button?.action = #selector(toggle)
    for sig in [SIGTERM, SIGINT] {
      signal(sig, SIG_IGN)
      let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
      source.setEventHandler {
        // AppKit runs a nested loop for terminateLater. Release the main dispatch queue
        // first so the disconnect task can return to the main actor.
        RunLoop.main.perform { NSApp.terminate(nil) }
      }
      source.resume()
      signals.append(source)
    }
    let args = CommandLine.arguments
    #if DEBUG
    if args.contains("--live-ui") { startLivePanel() }
    #endif
    guard bundled else { return }
    let connecting = args.contains("--connect")
    guard connecting else { beginMonitoring(); return }
    monitoring = true
    Task {
      let result = await model.startup(connecting: connecting, waitForPort: args.contains("--wait-for-7890"))
      FileHandle.standardOutput.write(Data((result + "\n").utf8))
      if !model.online { NSApp.terminate(nil); return }
      await model.monitor()
    }
  }
  #if DEBUG
  func applicationWillTerminate(_ notification: Notification) {
    livePanel?.cancel()
    PanelCompiler.cleanUp()
  }
  #endif
  private var monitoring = false
  private func beginMonitoring() {
    model.loadSources()
    guard !monitoring else { return }
    monitoring = true
    Task { await model.monitor() }
  }
  @objc func toggle() {
    guard let button = item.button else { return }
    if popup.isShown {
      popup.performClose(nil)
      return
    }
    beginMonitoring()
    NSApp.activate(ignoringOtherApps: true)
    popup.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
    popup.contentViewController?.view.window?.makeKey()
  }
  func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    if !model.busy.isEmpty { return .terminateCancel }
    guard model.online else { return .terminateNow }
    model.busy = "quit"
    Task {
      do {
        try await model.disconnect()
        sender.reply(toApplicationShouldTerminate: true)
      } catch {
        model.error = error.localizedDescription
        model.busy = ""
        sender.reply(toApplicationShouldTerminate: false)
      }
    }
    return .terminateLater
  }
}
