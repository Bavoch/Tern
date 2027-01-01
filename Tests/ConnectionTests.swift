import XCTest

@testable import Tern

final class ConnectionTests: XCTestCase {
  @MainActor func testAutomaticRoutePrecedesSortedNodes() throws {
    let model = Model()
    let data = Data(#"[{"name":"A","type":"http","server":"127.0.0.1","port":9},{"name":"B","type":"http","server":"127.0.0.1","port":9}]"#.utf8)
    let source = Source(name: "test", data: data)
    model.routes = try Routes([source])
    for key in ["Auto", source.id.uuidString] {
      model.group = key
      model.delay = [:]
      XCTAssertEqual(model.nodeKeys, [key, "A", "B"])
      model.delay = ["A": 90, "B": 15, key: 50]
      XCTAssertEqual(model.nodeKeys, [key, "B", "A"])
      model.delay[key] = 0
      XCTAssertEqual(model.nodeKeys, [key, "B", "A"])
    }
  }

  func testLatestFailureReplacesSuccessfulLatency() {
    let state = Snapshot([
      "stale": ["alive": false, "history": [["delay": 18]]],
      "timeout": ["history": [["delay": 20], ["delay": 0]]],
      "unknown": ["history": [] as [Object]],
      "recovered": ["alive": true, "history": [["delay": 0], ["delay": 34]]],
    ])
    XCTAssertEqual(state.delays["stale"], 0)
    XCTAssertEqual(state.delays["timeout"], 0)
    XCTAssertNil(state.delays["unknown"])
    XCTAssertEqual(state.delays["recovered"], 34)
  }

  func testDefaultTransport() throws {
    let node = Data(#"[{"name":"A","type":"http","server":"proxy.example","port":9}]"#.utf8)
    let source = Source(name: "old", data: node)
    let data = try Routes([source]).config("A", port: 7890, controller: 19091, secret: "").data
    let config = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? Object)
    XCTAssertNil(config["tcp-concurrent"])
    XCTAssertNil(config["unified-delay"])
    XCTAssertEqual(config["ipv6"] as? Bool, true)
    XCTAssertNil(config["dns"])
  }

  private let network = ConnectionProfile(
    ipv6: false, concurrent: true, unified: true, resolvers: ["https://doh.pub/dns-query"])

  private func source(_ name: String, _ hosts: [String]) throws -> Source {
    let rows = hosts.enumerated().map { i, host -> Object in
      ["name": name + String(i), "type": "http", "server": host, "port": 9]
    }
    return Source(
      name: name, address: "https://" + name + ".example",
      data: try JSONSerialization.data(withJSONObject: rows))
  }

  func testImportedProfileAndCrossSourceSwitch() throws {
    var a = try source(
      "A",
      [
        "A.example", "shared.example.", "127.0.0.1", "printer.local", "router.home.arpa",
        "probe.localhost", "*.example", "::1", "other.example",
      ])
    a.network = network
    let b = try source("B", ["b.example", "SHARED.example"])
    let routes = try Routes([a, b])
    XCTAssertTrue(routes.requiresReload(from: "A0", to: "B0"))
    XCTAssertFalse(routes.requiresReload(from: "A0", to: "A8"))
    XCTAssertEqual(routes.network(for: a.id.uuidString), network)
    XCTAssertEqual(routes.network(for: "Auto"), ConnectionProfile())
    let data = try routes.config("A0", port: 7890, controller: 19091, secret: "").data
    let config = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? Object)
    XCTAssertEqual(config["tcp-concurrent"] as? Bool, true)
    XCTAssertEqual(config["unified-delay"] as? Bool, true)
    XCTAssertEqual(config["ipv6"] as? Bool, false)
    let dns = try XCTUnwrap(config["dns"] as? Object)
    XCTAssertNil(dns["listen"])
    XCTAssertEqual(dns["nameserver"] as? [String], ["system"])
    XCTAssertEqual(dns["proxy-server-nameserver"] as? [String], ["system"])
    XCTAssertEqual(
      dns["proxy-server-nameserver-policy"] as? [String: [String]],
      ["a.example": network.resolvers, "other.example": network.resolvers])
  }

  func testMigrationKeepsNodesAndClearsProfileOnAddressChange() throws {
    var old = try source("old", ["old.example"])
    var local = try source("new", ["new.example"])
    local.network = network
    local.address = old.address
    XCTAssertNil(
      Source.restoringProfile(in: [old]) {
        XCTFail()
        return local
      })
    old.prefix = []
    XCTAssertNil(Source.restoringProfile(in: [old]) { throw Failure("unavailable") })
    let other = try source("other", ["other.example"])
    XCTAssertNil(Source.restoringProfile(in: [old]) { other })
    let restored = try XCTUnwrap(Source.restoringProfile(in: [old]) { local }?.first)
    XCTAssertEqual(restored.id, old.id)
    XCTAssertEqual(restored.data, old.data)
    XCTAssertEqual(restored.network, network)
    let saved = try JSONDecoder().decode(Source.self, from: JSONEncoder().encode(restored))
    XCTAssertNil(
      Source.restoringProfile(in: [saved]) {
        XCTFail()
        return local
      })
    XCTAssertEqual(try saved.prepare(in: [saved], refresh: true, fetch: { $0 }).network, network)
    var edit = saved
    edit.address = "https://other.example"
    XCTAssertNil(try edit.prepare(in: [saved], refresh: true, fetch: { $0 }).network)
  }

  func testLocalVergeImportFiltersDNSOptions() throws {
    let python = try Source.python()
    let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let base = home.appendingPathComponent(
      "Library/Application Support/io.github.clash-verge-rev.clash-verge-rev")
    try FileManager.default.createDirectory(
      at: base.appendingPathComponent("profiles"), withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: home) }
    let profile: Object = ["uid": "test", "file": "example.yaml", "url": "https://example.invalid"]
    let index: Object = ["current": "test", "items": [profile]]
    try JSONSerialization.data(withJSONObject: index).write(
      to: base.appendingPathComponent("profiles.yaml"))
    let dns: Object = [
      "enable": true, "listen": "0.0.0.0:53",
      "proxy-server-nameserver": [
        "https://doh.pub/dns-query#skip-cert-verify=true", "https://doh.pub/dns-query",
        "https://doh.pub/dns-query?token=example", "https://doh.pub/dns-query#proxy",
        "http://127.0.0.1", "system",
      ],
    ]
    let config: Object = [
      "ipv6": false, "tcp-concurrent": true, "unified-delay": true, "dns": dns,
      "proxies": [["name": "one", "server": "one.example", "type": "http"]],
    ]
    for file in ["profiles/example.yaml", "clash-verge.yaml"] {
      try JSONSerialization.data(withJSONObject: config).write(
        to: base.appendingPathComponent(file))
    }
    func run(_ nodes: [Object], expected: Int32) throws -> Data {
      var active = config
      active["proxies"] = nodes
      try JSONSerialization.data(withJSONObject: active).write(to: base.appendingPathComponent("clash-verge.yaml"))
      let task = Process()
      task.environment = ["HOME": home.path]
      task.executableURL = python
      task.arguments = [
        "-B", "-E", "-s", root.appendingPathComponent("import.py").path, "--mac", "--verge",
      ]
      let pipe = Pipe()
      task.standardOutput = pipe
      try task.run()
      let data = pipe.fileHandleForReading.readDataToEndOfFile()
      task.waitUntilExit()
      XCTAssertEqual(task.terminationStatus, expected)
      return data
    }
    var nodes = try XCTUnwrap(config["proxies"] as? [Object])
    let data = try run(nodes, expected: 0)
    nodes[0]["name"] = "two"
    _ = try run(nodes, expected: 6)
    nodes[0]["name"] = "剩余流量：5 GB"
    try JSONSerialization.data(withJSONObject: ["proxies": nodes]).write(
      to: base.appendingPathComponent("profiles/example.yaml"))
    nodes[0]["name"] = "剩余流量：4 GB"
    _ = try run(nodes, expected: 0)
    nodes[0]["server"] = "changed.example"
    _ = try run(nodes, expected: 6)
    struct Import: Decodable { let network: ConnectionProfile }
    XCTAssertEqual(try JSONDecoder().decode(Import.self, from: data).network, network)
  }
}
