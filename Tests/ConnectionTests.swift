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

  func testAddressChangeClearsStoredProfile() throws {
    var saved = try source("old", ["old.example"])
    saved.network = network
    XCTAssertEqual(try saved.prepare(in: [saved], refresh: true, fetch: { $0 }).network, network)
    var edit = saved
    edit.address = "https://other.example"
    XCTAssertNil(try edit.prepare(in: [saved], refresh: true, fetch: { $0 }).network)
  }
}
