import XCTest

@testable import Tern

final class HealthTests: XCTestCase {
  func testFailureThresholdAndScope() {
    var state = RouteHealth(pinned: "a")
    let now = Date()
    XCTAssertFalse(state.needsReplacement(reachable: true, web: false, now: now))
    XCTAssertFalse(state.needsReplacement(reachable: true, web: true, now: now))
    XCTAssertFalse(state.needsReplacement(reachable: false, web: nil, now: now))
    XCTAssertTrue(state.needsReplacement(reachable: false, web: nil, now: now))
    state.rejected["c"] = now.addingTimeInterval(5)
    let delays = ["a": 1, "b": 300, "c": 4, "other": 2]
    XCTAssertEqual(state.candidates(["a", "b", "c"], delays: delays, now: now), ["b"])
    XCTAssertEqual(
      state.candidates(["a", "b", "c"], delays: delays, now: now.addingTimeInterval(6)), ["c", "b"])
    XCTAssertFalse(RouteHealth.accepts(status: 403, exit: 0, bytes: 51))
    XCTAssertFalse(RouteHealth.accepts(status: 200, exit: 28, bytes: 51))
    XCTAssertFalse(RouteHealth.accepts(status: 200, exit: 0, bytes: 0))
    XCTAssertTrue(RouteHealth.accepts(status: 200, exit: 0, bytes: 51))
  }

  func testRecoveryDefersWhileAnotherProxyOwnsThePort() throws {
    let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: file) }
    XCTAssertEqual(SystemProxy.recoveryState(file: file), .none)
    let record: Object = ["port": 7890, "id": UUID().uuidString, "old": ["HTTPEnable": 0]]
    let data = try PropertyListSerialization.data(fromPropertyList: record, format: .binary, options: 0)
    try data.write(to: file)
    XCTAssertEqual(SystemProxy.recoveryState(file: file) { $0 != 7890 }, .deferred)
    XCTAssertEqual(try Data(contentsOf: file), data)
    XCTAssertEqual(SystemProxy.recoveryState(file: file) { _ in true }, .required)
    try Data().write(to: file)
    XCTAssertEqual(SystemProxy.recoveryState(file: file) { _ in false }, .required)
  }

  func testConnectionWaitsOnlyWhileBackupStillApplies() async throws {
    let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: file) }
    let absent = try await SystemProxy.needsRestoreBeforeConnecting(file: file)
    XCTAssertFalse(absent)
    let record: Object = ["port": 7890, "id": UUID().uuidString, "old": ["HTTPEnable": 0], "socks": true]
    let data = try PropertyListSerialization.data(fromPropertyList: record, format: .binary, options: 0)
    try data.write(to: file)
    var ticks = 0
    var current = SystemProxy.fields(7890)
    func check(release: Int, disable: Int = 99) async throws -> Bool {
      ticks = 0
      return try await SystemProxy.needsRestoreBeforeConnecting(
        file: file, available: { $0 == 7890 && ticks >= release }, settings: { _ in current },
        sleep: { _ in
          ticks += 1
          if ticks == disable { current = ["HTTPEnable": 0] }
        })
    }
    let released = try await check(release: 4)
    XCTAssertTrue(released)
    XCTAssertEqual(ticks, 4)
    do {
      _ = try await check(release: 99)
      XCTFail("must not replace another client's active proxy")
    } catch {
      XCTAssertTrue(error.localizedDescription.contains("7890"))
    }
    XCTAssertEqual(ticks, 12)
    XCTAssertEqual(try Data(contentsOf: file), data)
    let changed = try await check(release: 99, disable: 3)
    XCTAssertTrue(changed)
    let inactive = try await check(release: 99)
    XCTAssertTrue(inactive)
    XCTAssertEqual(ticks, 0)
    XCTAssertEqual(try Data(contentsOf: file), data)
  }

  func testForeignListenerAndManualChanges() async throws {
    XCTAssertFalse(SystemProxy.mayRelease(7890, owned: nil) { _ in false })
    XCTAssertFalse(SystemProxy.mayRelease(7890, owned: 17891) { _ in false })
    XCTAssertTrue(SystemProxy.mayRelease(17891, owned: 17891) { _ in false })
    let old = SystemProxy.fields(7890)
    var current = SystemProxy.fields(17891)
    current["HTTPEnable"] = 0
    let restored = SystemProxy.restore(current, old, port: 17891)
    XCTAssertEqual(restored["HTTPEnable"] as? Int, 0)
    XCTAssertEqual(restored["HTTPSPort"] as? Int, 7890)
    XCTAssertEqual(restored["SOCKSPort"] as? Int, 7890)
    for purpose in [StartPurpose.validate, .probe] {
      let port = try await purpose.mixedPort(available: { _ in true })
      XCTAssertEqual(port, 17891)
    }
  }
}

extension HealthTests {
  func testVergeFailover() async throws {
    guard ProcessInfo.processInfo.environment["TERN_VERIFY_VERGE"] == "1" else {
      throw XCTSkip("Opt-in local Clash Verge failover test")
    }
    let source = try Source.fromVerge()
    var routes = try Routes([source])
    routes.routing = .global
    let group = source.id.uuidString
    let dead = UUID().uuidString
    routes.proxies.append(["name": dead, "type": "http", "server": "127.0.0.1", "port": 9])
    routes.lists["Auto"]?.append(dead)
    routes.lists[group]?.append(dead)
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(
      at: directory, withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: directory) }
    let core = Core(directory: directory)
    do {
      let port = try await core.start(routes, selection: dead, purpose: .probe)
      var state = RouteHealth(pinned: dead)
      let first = try await state.review(core: core, routes: routes, group: group, port: port)
      XCTAssertNil(first)
      let before = try await core.snapshot()
      XCTAssertTrue(before.actual == dead)
      guard
        let replacement = try await state.review(
          core: core, routes: routes, group: group, port: port)
      else { throw Failure("没有找到替代线路") }
      XCTAssertTrue(routes.owners[replacement] == source.id)
      try await core.activateVerified(replacement, fallback: group)
      let after = try await core.snapshot()
      XCTAssertTrue(after.actual == replacement)
      let passed = await RouteHealth.usable(port: port)
      XCTAssertTrue(passed)
      await core.stop()
      XCTAssertTrue(mixedPortAvailable(Int32(port)))
    } catch {
      await core.stop()
      throw error
    }
  }
}
