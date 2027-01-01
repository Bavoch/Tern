import SwiftUI
import XCTest

@testable import Tern

final class RoutingTests: XCTestCase {
  @MainActor func testSettingsLayout() throws {
    let model = Model()
    model.port = 7890
    model.recovery = false
    var source = Source(
      name: "示例订阅 · 很长的套餐名称用于检查订阅管理换行", updated: .now,
      data: Data(#"[{"name":"香港 01","server":"127.0.0.1","type":"http","port":9}]"#.utf8))
    source.usage = SubscriptionUsage(
      fields: [
        "upload": 1_073_741_824, "download": 33_758_143_447,
        "total": 214_748_364_800,
      ], names: ["距离下次重置剩余：20 天"], sampled: .now)
    model.sources = [source]
    model.routes = try Routes(model.sources)
    model.routes.sharing = true
    var backgrounds: [Bool: NSColor] = [:]
    func render(_ screen: Model.Screen, file: String, light: Bool = false, reading: TrafficReading? = nil) throws -> CGFloat {
      model.screen = screen
      let panel = Panel(m: model)
      let view = NSHostingView(
        rootView: Group {
          if let reading { panel.surface(reading: reading) }
          else { panel }
        })
      view.appearance = NSAppearance(named: light ? .aqua : .darkAqua)
      let size = view.fittingSize
      XCTAssertEqual(size.width, PanelLayout.width, accuracy: 1)
      XCTAssertLessThan(size.height, 550)
      view.setFrameSize(size)
      view.layoutSubtreeIfNeeded()
      let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
      view.cacheDisplay(in: view.bounds, to: rep)
      XCTAssertGreaterThan(rep.pixelsHigh, 0)
      let background = try XCTUnwrap(rep.colorAt(x: 4, y: 4)?.usingColorSpace(.sRGB))
      XCTAssertEqual(background.alphaComponent, 0.8, accuracy: 0.01, file)
      if let previous = backgrounds[light] {
        XCTAssertEqual(background, previous, file)
      }
      backgrounds[light] = background
      if let dir = ProcessInfo.processInfo.environment["TERN_PREVIEW"] {
        try rep.representation(using: .png, properties: [:])?.write(
          to:
            URL(fileURLWithPath: dir).appendingPathComponent("\(file).png"))
      }
      return size.height
    }
    XCTAssertEqual(PanelLayout.width, 360)
    model.delay = ["香港 01": 86]
    _ = try render(.nodes, file: "nodes")
    model.delay = [:]
    _ = try render(.edit, file: "edit")
    _ = try render(.settings, file: "settings")
    _ = try render(.settings, file: "settings-light", light: true)
    _ = try render(.sources, file: "sources")
    let saved = UserDefaults.standard.data(forKey: "selectedRoute")
    defer { UserDefaults.standard.set(saved, forKey: "selectedRoute") }
    model.selection = "美国凤凰城-hy2"
    model.delay[model.selection] = 86
    XCTAssertEqual(model.currentDelay, 86)
    let height = try render(.home, file: "home")
    XCTAssertGreaterThan(height, 218 + UsageBarStyle.height)
    let sample = TrafficReading.sample(TrafficRate(up: 293_312, down: 13_002_340))
    XCTAssertEqual(try render(.home, file: "rates", reading: sample), height)
    XCTAssertEqual(try render(.home, file: "rates-light", light: true, reading: sample), height)
    var withoutUsage = source
    withoutUsage.usage = nil
    model.routes = try Routes([withoutUsage])
    let connectionOnly = try render(.home, file: "connection-only")
    XCTAssertEqual(connectionOnly, 218)
    model.routes = try Routes(model.sources)
    XCTAssertEqual(try render(.home, file: "light", light: true), height)
    var samples = [Source]()
    for percent in [0, 1, 50, 100, 110] {
      var sample = source
      sample.id = UUID()
      sample.name = "套餐 · \(percent)%"
      sample.usage = SubscriptionUsage(fields: ["upload": 0, "download": Int64(percent), "total": 100],
                                       names: [], sampled: .now)
      samples.append(sample)
    }
    let original = model.sources
    model.sources = samples
    _ = try render(.sources, file: "amounts")
    model.routes = try Routes(samples)
    let names = try XCTUnwrap(model.routes.lists["Auto"])
    model.selection = "Auto"
    XCTAssertNil(model.currentUsage)
    XCTAssertEqual(try render(.home, file: "unresolved", reading: sample), connectionOnly)
    model.actual = names[2]
    XCTAssertEqual(model.currentUsage?.fraction, 0.5)
    model.actual = nil
    model.selection = samples[1].id.uuidString
    XCTAssertEqual(model.currentUsage?.fraction, 0.01)
    model.selection = names[3]
    XCTAssertEqual(model.currentUsage?.fraction, 1)
    model.selection = "Auto"
    model.actual = names[0]
    model.delay = [names[0]: 43, names[1]: 0, names[2]: 218]
    XCTAssertEqual(model.nodeDelay("Auto"), 43)
    XCTAssertEqual(model.nodeDelay(names[1]), 0)
    XCTAssertNil(model.nodeDelay(names[3]))
    XCTAssertEqual(NodeStatus(delay: 43, testing: false).color, .green)
    XCTAssertEqual(NodeStatus(delay: 0, testing: false).color, .red)
    XCTAssertEqual(NodeStatus(delay: nil, testing: false).color, .secondary)
    model.delay[names[3]] = 320
    model.delay[names[4]] = 409
    let listHeight = try render(.nodes, file: "multi")
    XCTAssertEqual(try render(.nodes, file: "multi-light", light: true), listHeight)
    model.busy = "test"
    model.delay[names[3]] = nil
    XCTAssertEqual(try render(.nodes, file: "multi-refreshing"), listHeight)
    model.busy = ""
    model.actual = nil
    model.delay = [:]
    model.routes = try Routes(original)
    model.sources = Array(samples.suffix(2))
    _ = try render(.sources, file: "full")
    model.sources = original
    model.selection = "美国圣克拉拉 · Silicon Valley · 高速专线 · 低延迟 · 01"
    model.delay[model.selection] = 1234
    XCTAssertEqual(try render(.home, file: "long"), height)
    model.actual = model.selection
    model.selection = "Auto"
    XCTAssertEqual(model.currentDelay, 1234)
    XCTAssertEqual(try render(.home, file: "auto"), height)
    model.actual = nil
    model.port = nil
    XCTAssertNil(model.currentDelay)
    XCTAssertEqual(try render(.home, file: "offline", reading: .waiting), height)
    model.recovery = true
    XCTAssertEqual(try render(.home, file: "recovery", reading: .waiting), height)
  }

  func testProxyBackup() {
    let current = SystemProxy.fields(17891)
    XCTAssertEqual(current["SOCKSPort"] as? Int, 17891)
    let original = ["SOCKSPort": 7890, "SOCKSEnable": 0]
    let result = SystemProxy.restore(current, original, port: 17891)
    XCTAssertEqual(result["SOCKSPort"] as? Int, 7890)
    XCTAssertEqual(result["SOCKSEnable"] as? Int, 0)
    let legacy = SystemProxy.restore(current, original, port: 17891, socks: false)
    XCTAssertEqual(legacy["SOCKSPort"] as? Int, 17891)
  }

  func testRuleCacheSurvivesMissingResources() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    try Routing.install(in: dir)
    let cached = dir.appendingPathComponent("geosite-geolocation-!cn.mrs")
    let refreshed = Data("refreshed".utf8)
    try refreshed.write(to: cached)
    let missing = dir.appendingPathComponent("missing")
    try Routing.install(in: dir, resources: missing)
    XCTAssertEqual(try Data(contentsOf: cached), refreshed)
    try FileManager.default.removeItem(at: cached)
    XCTAssertThrowsError(try Routing.install(in: dir, resources: missing))
    try Routing.install(in: dir)
    XCTAssertGreaterThan(try Data(contentsOf: cached).count, refreshed.count)
  }

  func testPolicy() throws {
    let data = Data(#"[{"type":"http","server":"127.0.0.1","port":9,"name":"A"}]"#.utf8)
    var first = Source(name: "one", data: data)
    first.prefix = ["DOMAIN,local.test,DIRECT"]
    first.rules = ["MATCH,Route"]
    let other = Source(name: "two", data: data)
    var routes = try Routes([first, other])
    XCTAssertEqual(routes.policy("A").first, "DOMAIN,local.test,DIRECT")
    XCTAssertTrue(routes.policy(other.id.uuidString).contains("RULE-SET,geoip-cn,DIRECT"))
    routes.routing = .global
    XCTAssertEqual(routes.policy("Auto"), ["MATCH,Route"])
  }

  func testVerge() async throws {
    guard ProcessInfo.processInfo.environment["TERN_VERIFY_VERGE"] == "1" else {
      throw XCTSkip("Opt-in local Clash Verge smoke test")
    }
    let source = try Source.fromVerge()
    let routes = try Routes([source])
    XCTAssertFalse(source.unsupported == true)
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(
      at: dir, withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: dir) }
    let core = Core(directory: dir)
    do {
      let fixed = ProcessInfo.processInfo.environment["TERN_VERIFY_NODE"]
      let selection: String
      if let fixed {
        guard let index = Int(fixed), let names = routes.lists["Auto"], names.indices.contains(index)
        else { throw Failure("验证节点序号超出范围") }
        selection = names[index]
      } else {
        selection = "Auto"
      }
      let port = try await core.start(routes, selection: selection, purpose: .probe)
      if fixed == nil {
        let delays = try await core.delays("Auto")
        print(
          "Tern verification port=\(port) nodes=\(routes.proxies.count) rules=\(routes.policy("Auto").count) responding=\(delays.count)"
        )
        for kind in Set(routes.proxies.compactMap { $0["type"] as? String }) {
          let nodes = routes.proxies.filter { $0["type"] as? String == kind }
          print(kind, nodes.filter { delays[$0["name"] as! String] != nil }.count, "/", nodes.count)
        }
        var health = RouteHealth()
        guard let verified = try await health.review(core: core, routes: routes, group: selection, port: port)
        else { throw Failure("没有通过检测的节点") }
        try await core.activateVerified(verified, fallback: selection)
        let current = try await core.snapshot()
        XCTAssertTrue(current.actual == verified)
        let latency = try await core.currentDelay()
        XCTAssertGreaterThan(latency, 0)
        print("Current delay: \(latency) ms")
      }
      func status(_ scheme: String, _ url: String) throws -> Int {
        let pipe = Pipe()
        let curl = Process()
        curl.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
        curl.standardOutput = pipe
        curl.arguments = [
          "-q", "-s", "--noproxy", "", "-x", "\(scheme)://127.0.0.1:\(port)",
          "--max-time", "12", "-o", "/dev/null", "-w", "%{http_code}", url,
        ]
        try curl.run()
        curl.waitUntilExit()
        let code =
          Int(String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)) ?? 0
        print(scheme, url, code)
        return curl.terminationStatus == 0 ? code : 0
      }
      func verifySelection() async throws {
        let state = try await core.snapshot()
        // Do not print private node names in test failure output.
        XCTAssertTrue(state.actual == selection)
      }
      if fixed != nil {
        try await verifySelection()
        for _ in 0..<2 {
          for (scheme, url) in [
            ("http", "https://github.com"), ("socks5h", "https://github.com/robots.txt"),
            ("http", "https://raw.githubusercontent.com/github/gitignore/main/Swift.gitignore"),
          ] {
            XCTAssertEqual(try status(scheme, url), 200)
          }
        }
        try await verifySelection()
      } else {
        for (scheme, url) in [
          ("http", "https://www.baidu.com"), ("socks5h", Routes.probe),
          ("http", "https://github.com"),
        ] {
          XCTAssertTrue((200..<400).contains(try status(scheme, url)))
        }
        let chat = try status("http", "https://chatgpt.com")
        XCTAssertEqual(chat, 200)
        print("ChatGPT HTTP response", chat)
      }
      await core.stop()
      XCTAssertTrue(mixedPortAvailable(Int32(port)))
    } catch {
      await core.stop()
      throw error
    }
  }

  func testSharing() async throws {
    guard ProcessInfo.processInfo.environment["TERN_VERIFY_LAN"] == "1" else {
      throw XCTSkip("Opt-in LAN test")
    }
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let core = Core(directory: dir)
    let data = Data(#"[{"type":"http","server":"127.0.0.1","port":9,"name":"A"}]"#.utf8)
    var routes = try Routes([Source(name: "one", data: data)])
    do {
      let port = try await core.start(routes, selection: "A", purpose: .probe)
      routes.allowedIPs = ["127.0.0.0/8", "::1/128"]
      routes.sharing = true
      try await core.reload(routes, selection: "A", port: port)
      routes.sharing = false
      try await core.reload(routes, selection: "A", port: port)
      await core.stop()
      XCTAssertTrue(mixedPortAvailable(Int32(port)))
    } catch {
      await core.stop()
      throw error
    }
  }
}
