import BridgeKit
import XCTest

@testable import Tern

final class ParityTests: XCTestCase {
  func testDeleteLastSubscription() throws {
    let first = Source(), second = Source()
    XCTAssertThrowsError(try Change.removing(first.id, from: [first], online: true)) {
      XCTAssertEqual($0.localizedDescription, "请先断开连接，再删除最后一条订阅")
    }
    XCTAssertTrue(try Change.removing(first.id, from: [first], online: false).isEmpty)
    XCTAssertEqual(try Change.removing(first.id, from: [first, second], online: true).map(\.id), [second.id])
  }
  func testLateTimeout() {
    var gate = RequestGate()
    let start = gate.begin()
    XCTAssertTrue(gate.take(start))
    let stop = gate.begin()
    XCTAssertFalse(gate.take(start))
    XCTAssertTrue(gate.take(stop))
    XCTAssertFalse(gate.take(stop))
  }
  func testPolicy() throws {
    for invalid in [0, 1, 17890, 17923, 65536] {
      XCTAssertThrowsError(try Contract.config(invalid))
    }
    XCTAssertFalse(Contract.trusted(Data("replacement".utf8)))
    let config = try XCTUnwrap(JSONSerialization.jsonObject(with: Contract.config(7890)) as? Object)
    XCTAssertNil(config["external-controller"])
    XCTAssertNil(config["proxy-providers"])
    let tun = try XCTUnwrap(config["tun"] as? Object)
    XCTAssertEqual(tun["auto-route"] as? Bool, true)
    XCTAssertEqual(tun["dns-hijack"] as? [String], ["any:53", "tcp://any:53"])
    let endpoints = try XCTUnwrap(config["proxies"] as? [Object])
    XCTAssertEqual(endpoints.count, 1)
    XCTAssertEqual(endpoints.first?["server"] as? String, "127.0.0.1")
  }
  func testRecovery() {
    var current = SystemProxy.fields(7890)
    XCTAssertTrue(SystemProxy.canRecover(current, port: 7890) { _, _ in true })
    XCTAssertFalse(SystemProxy.canRecover(current, port: 7890) { _, type in type == SOCK_STREAM })
    current["HTTPEnable"] = 0
    XCTAssertFalse(SystemProxy.canRecover(current, port: 7890) { _, _ in true })
    XCTAssertEqual(
      SystemProxy.restore(current, ["ProxyAutoConfigEnable": 1], port: 7890)[
        "ProxyAutoConfigEnable"] as? Int, 0)
  }
  func testScheduleAndEdit() throws {
    let now = Date()
    let original = Source(
      name: "A", address: "https://example.invalid", hours: 6,
      updated: now.addingTimeInterval(-21600))
    XCTAssertTrue(original.due(at: now, retry: nil))
    XCTAssertFalse(original.due(at: now, retry: now.addingTimeInterval(1)))
    var edit = original
    edit.name = "B"
    edit.address = ""
    let result = try edit.prepare(in: [original], refresh: false) { _ in
      XCTFail()
      throw Failure("fetch")
    }
    XCTAssertEqual(result.address, original.address)
    XCTAssertThrowsError(
      try Source(name: "A", address: "https://invalid.invalid").prepare(
        in: [original], refresh: false
      ) { _ in
        XCTFail()
        throw Failure("unexpected download")
      })
  }
  func testIncompleteRouteHasNoActualNode() {
    XCTAssertNil(Snapshot(["Route": [:]]).actual)
    XCTAssertNil(Snapshot(["Route": ["now": "Auto"], "Auto": [:]]).actual)
    XCTAssertNil(Snapshot(["Route": ["now": "group"], "group": ["all": ["a"]]]).actual)
    XCTAssertNil(Snapshot(["Route": ["now": "missing"]]).actual)
    XCTAssertEqual(Snapshot(["Route": ["now": "a"], "a": [:]]).actual, "a")
  }

  func testProbe() {
    let state = Snapshot([
      "Route": ["now": "Auto"], "Auto": ["now": "a"], "a": ["history": [["delay": 17]]],
    ])
    XCTAssertEqual(state.actual, "a")
    XCTAssertEqual(state.delays["a"], 17)
    XCTAssertNil(Snapshot(["Route": ["now": "Route"]]).actual)
  }
  func testRollback() async {
    var order = [Int]()
    do {
      try await Change.commit(
        apply: { order.append(1) },
        save: {
          order.append(2)
          throw Failure("save")
        }, rollback: { order.append(3) })
      XCTFail()
    } catch { XCTAssertEqual(order, [1, 2, 3]) }
    do {
      try await Change.commit(
        apply: { throw Failure("apply") }, save: { XCTFail() },
        rollback: { throw Failure("rollback") })
      XCTFail()
    } catch { XCTAssertTrue(error is Change.LostRollback) }
  }
}
