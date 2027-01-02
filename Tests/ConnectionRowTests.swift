import SwiftUI
import XCTest

@testable import Tern

final class ConnectionRowTests: XCTestCase {
  @MainActor private func mount(_ host: NSView) -> NSWindow {
    let window = NSWindow(
      contentRect: NSRect(origin: .zero, size: host.fittingSize),
      styleMask: .borderless, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    window.alphaValue = 0
    window.orderFrontRegardless()
    host.layoutSubtreeIfNeeded()
    window.displayIfNeeded()
    RunLoop.current.run(until: Date().addingTimeInterval(0.15))
    return window
  }

  @MainActor func testHomeAutomaticallyMeasuresOffline() async throws {
    guard FileManager.default.isExecutableFile(atPath: coreBinary.path) else {
      throw XCTSkip("Install mihomo")
    }
    _ = NSApplication.shared
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let core = Core(directory: dir)
    let model = Model(core: core)
    model.recovery = false
    let data = Data(#"[{"name":"Local","type":"http","server":"127.0.0.1","port":9}]"#.utf8)
    model.sources = [Source(name: "test", data: data)]
    model.routes = try Routes(model.sources)
    let window = mount(NSHostingView(rootView: Panel(m: model)))
    defer { window.close() }
    let first = try XCTUnwrap(model.panelProbe)
    XCTAssertTrue(model.busy.isEmpty)
    await first.value
    XCTAssertNil(model.port)
    XCTAssertEqual(model.currentDelay, 0)
    XCTAssertTrue(model.error.isEmpty, model.error)
    model.visible = false
    model.visible = true
    XCTAssertNil(model.panelProbe)
    model.visible = false
    model.clearProbe()
    model.visible = true
    let second = try XCTUnwrap(model.panelProbe)
    model.screen = .settings
    await second.value
    XCTAssertTrue(second.isCancelled)
    XCTAssertNil(model.panelProbe)

    model.visible = false
    model.screen = .home
    model.visible = true
    let third = try XCTUnwrap(model.panelProbe)
    for _ in 0..<100 {
      if await core.alive { break }
      try await Task.sleep(for: .milliseconds(10))
    }
    let running = await core.alive
    XCTAssertTrue(running)
    let handedOff = expectation(description: "proxy command receives an idle core")
    model.run("proxy") {
      let alive = await core.alive
      XCTAssertFalse(alive)
      XCTAssertNil(model.panelProbe)
      model.visible = false
      handedOff.fulfill()
    }
    await fulfillment(of: [handedOff], timeout: 4)
    XCTAssertTrue(third.isCancelled)
  }

  @MainActor func testListMeasuresOnlyMissingNodes() async throws {
    guard FileManager.default.isExecutableFile(atPath: coreBinary.path) else {
      throw XCTSkip("Install mihomo")
    }
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let core = Core(directory: dir)
    let model = Model(core: core)
    model.recovery = false
    func source(_ names: [String]) throws -> Source {
      let rows: [Object] = names.map { ["name": $0, "type": "http", "server": "127.0.0.1", "port": 9] }
      return Source(name: names[0], data: try JSONSerialization.data(withJSONObject: rows))
    }
    model.sources = try [source(["香港 01", "cached", "timeout", "HK/02 + 5%"]), source(["台湾 #2"])]
    model.routes = try Routes(model.sources)
    model.delay = ["cached": 75, "timeout": 0]
    model.group = model.sources[0].id.uuidString
    model.screen = .nodes
    model.visible = true
    let first = try XCTUnwrap(model.panelProbe)
    XCTAssertTrue(model.busy.isEmpty)
    await first.value
    XCTAssertTrue(model.error.isEmpty, model.error)
    XCTAssertEqual(model.delay["香港 01"], 0)
    XCTAssertEqual(model.delay["HK/02 + 5%"], 0)
    XCTAssertEqual(model.delay["cached"], 75)
    XCTAssertNil(model.delay["台湾 #2"])
    model.group = model.sources[1].id.uuidString
    let second = try XCTUnwrap(model.panelProbe)
    await second.value
    XCTAssertEqual(model.delay["台湾 #2"], 0)
    model.group = "Auto"
    XCTAssertNil(model.panelProbe)
    model.visible = false
    model.visible = true
    XCTAssertNil(model.panelProbe)

    model.delay = ["cached": 75, "timeout": 0]
    model.group = model.sources[0].id.uuidString
    let replaced = try XCTUnwrap(model.panelProbe)
    model.group = model.sources[1].id.uuidString
    await replaced.value
    XCTAssertTrue(replaced.isCancelled)
    let replacement = try XCTUnwrap(model.panelProbe)
    await replacement.value
    XCTAssertNil(model.delay["香港 01"])
    XCTAssertEqual(model.delay["台湾 #2"], 0)
    model.group = "Auto"
    let closing = try XCTUnwrap(model.panelProbe)
    model.visible = false
    await closing.value
    XCTAssertTrue(closing.isCancelled)
    XCTAssertNil(model.panelProbe)
    XCTAssertNil(model.port)
    let running = await core.alive
    XCTAssertFalse(running)
  }

  @MainActor func testTrafficStreamSurvivesNodeNavigation() async throws {
    guard FileManager.default.isExecutableFile(atPath: coreBinary.path) else { throw XCTSkip("Install mihomo") }
    _ = NSApplication.shared
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let core = Core(directory: dir)
    let model = Model(core: core)
    model.sources = [Source(name: "test", data: Data(#"[{"name":"Local","type":"http","server":"127.0.0.1","port":9}]"#.utf8))]
    model.routes = try Routes(model.sources)
    model.routes.routing = .global
    model.delay = ["Auto": 10, "Local": 10]
    model.recovery = false
    let port = try await core.start(model.routes, selection: "Local", purpose: .probe)
    do {
      let pid = try await core.identity(port).0
      func clients() throws -> Set<String> {
        let command = Process()
        let output = Pipe()
        command.executableURL = URL(fileURLWithPath: "/usr/sbin/lsof")
        command.arguments = ["-nP", "-a", "-p", String(pid), "-iTCP", "-sTCP:ESTABLISHED", "-Fn"]
        command.standardOutput = output
        try command.run()
        command.waitUntilExit()
        let text = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        return Set(text.components(separatedBy: .newlines).filter { $0.hasPrefix("n127.0.0.1:19") && $0.contains("->127.0.0.1:") })
      }
      model.port = port
      let window = mount(NSHostingView(rootView: Panel(m: model)))
      defer { window.close() }
      try await Task.sleep(for: .milliseconds(1250))
      let home = try clients()
      model.openNodes()
      try await Task.sleep(for: .milliseconds(1250))
      let nodes = try clients()
      model.screen = .home
      try await Task.sleep(for: .milliseconds(250))
      let returned = try clients()
      // URLSession can reuse a readiness socket. Identify the stream by its closure on disconnect.
      model.port = nil
      let continuous = home.intersection(nodes).intersection(returned)
      XCTAssertFalse(continuous.isEmpty)
      for _ in 0..<20 {
        try await Task.sleep(for: .milliseconds(100))
        if !continuous.isSubset(of: try clients()) { break }
      }
      XCTAssertFalse(continuous.isSubset(of: try clients()))
      await core.stop()
    } catch {
      model.port = nil
      await core.stop()
      throw error
    }
  }

  @MainActor func testNodeScrollViewFillsCard() throws {
    _ = NSApplication.shared
    let model = Model()
    let nodes: [Object] = (1...24).map {
      ["name": "香港 \($0)", "type": "http", "server": "127.0.0.1", "port": 9]
    }
    model.sources = [Source(name: "test", data: try JSONSerialization.data(withJSONObject: nodes))]
    model.routes = try Routes(model.sources)
    model.delay = Dictionary(uniqueKeysWithValues: model.routes.lists["Auto", default: []].map { ($0, 42) })
    model.screen = .nodes
    let host = NSHostingView(rootView: Panel(m: model))
    let window = mount(host)
    defer { window.close() }
    func findScroll(_ view: NSView) -> NSScrollView? {
      if let scroll = view as? NSScrollView { return scroll }
      return view.subviews.lazy.compactMap(findScroll).first
    }
    let scroll = try XCTUnwrap(findScroll(host))
    let frame = scroll.convert(scroll.bounds, to: host)
    XCTAssertEqual(frame.minX, PanelLayout.inset, accuracy: 1)
    XCTAssertEqual(frame.maxX, host.bounds.width - PanelLayout.inset, accuracy: 1)
    let bar = try XCTUnwrap(scroll.verticalScroller)
    XCTAssertEqual(bar.convert(bar.bounds, to: host).maxX, frame.maxX, accuracy: 1)
    XCTAssertGreaterThan(try XCTUnwrap(scroll.documentView).frame.height, frame.height)
  }

  @MainActor func testNodeHoverStaysInsideSelector() throws {
    let row = ConnectionRow(name: "美国洛杉矶-hy2", online: .constant(true)) {}
    for dark in [true, false] {
      func render(_ highlighted: Bool) throws -> NSBitmapImageRep {
        let view = NSHostingView(rootView: row.environment(\.panelButtonPhase, highlighted ? .hover : .idle)
          .frame(width: PanelLayout.width - 2 * PanelLayout.inset)
          .background(Color(nsColor: .windowBackgroundColor)))
        view.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        view.setFrameSize(view.fittingSize)
        view.layoutSubtreeIfNeeded()
        let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        if highlighted, let dir = ProcessInfo.processInfo.environment["TERN_PREVIEW"] {
          let url = URL(fileURLWithPath: dir).appendingPathComponent(dark ? "hover.png" : "hover-light.png")
          try rep.representation(using: .png, properties: [:])?.write(to: url)
        }
        return rep
      }
      let idle = try render(false)
      let hover = try render(true)
      XCTAssertEqual(idle.size, hover.size)
      let y = hover.pixelsHigh / 2
      let scale = CGFloat(hover.pixelsWide) / hover.size.width
      let inside = Int(36 * scale)
      XCTAssertNotEqual(idle.colorAt(x: inside, y: y), hover.colorAt(x: inside, y: y))
      for x in [22, 230, 300] {
        let pixel = Int(CGFloat(x) * scale)
        XCTAssertEqual(idle.colorAt(x: pixel, y: y), hover.colorAt(x: pixel, y: y))
      }
    }
  }

  @MainActor func testConnectionSwitchAndNodeTargetsAreIndependent() throws {
    _ = NSApplication.shared
    var selections = 0
    var toggles = 0
    let row = ConnectionRow(
      name: "香港 01", online: Binding(get: { false }, set: { _ in toggles += 1 })
    ) { selections += 1 }
    let width = PanelLayout.width - 2 * PanelLayout.inset
    let host = NSHostingView(rootView: row.frame(width: width))
    let window = mount(host)
    defer { window.close() }
    func click(_ x: CGFloat) throws {
      let point = NSPoint(x: x, y: host.bounds.midY)
      func event(_ type: NSEvent.EventType) throws -> NSEvent {
        try XCTUnwrap(
          NSEvent.mouseEvent(
            with: type, location: point, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
      }
      NSApp.postEvent(try event(.leftMouseUp), atStart: true)
      NSApp.postEvent(try event(.leftMouseDown), atStart: true)
      while let e = NSApp.nextEvent(
        matching: [.leftMouseDown, .leftMouseUp], until: .distantPast, inMode: .default,
        dequeue: true)
      {
        NSApp.sendEvent(e)
      }
      RunLoop.current.run(until: Date().addingTimeInterval(0.08))
    }
    try click(width - 32)
    XCTAssertEqual(toggles, 1)
    XCTAssertEqual(selections, 0)
    for x in [22, 135, width - 86] {
      try click(x)
      XCTAssertEqual(selections, 0)
      XCTAssertEqual(toggles, 1)
    }
    for (index, x) in [CGFloat(60), 100].enumerated() {
      try click(x)
      XCTAssertEqual(selections, index + 1)
      XCTAssertEqual(toggles, 1)
    }
  }
}
