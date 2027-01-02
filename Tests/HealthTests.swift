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
    XCTAssertTrue(SystemProxy.canHandoff(file: file) { $0 == 7890 })
    XCTAssertFalse(SystemProxy.canHandoff(file: file) { _ in false })
    let active = SystemProxy.fields(7890)
    XCTAssertEqual(SystemProxy.restore(SystemProxy.fields(17891), active, port: 17891)["HTTPPort"] as? Int, 7890)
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
  func testAutomaticQualityAndCooldown() {
    let now = Date()
    var state = RouteHealth(pinned: "active")
    let names = ["active", "A 5x倍率", "B", "C 2倍", "D"]
    let delays = ["A 5x倍率": 12, "B": 99, "C 2倍": 70]
    XCTAssertEqual(state.candidates(names, delays: delays, now: now), ["C 2倍", "A 5x倍率", "B", "D"])
    let mixed = ["one": 49, "two": 64, "three": 98, "four": 121, "five 5x": 53, "six 5x": 65]
    XCTAssertEqual(Array(state.candidates(Array(mixed.keys), delays: mixed, now: now).prefix(4)),
      ["one", "five 5x", "two", "six 5x"])
    XCTAssertEqual(RouteHealth.penalty("A 0.5×"), 0)
    XCTAssertEqual(RouteHealth.penalty("A 倍率：1.5"), 12)
    XCTAssertEqual(RouteHealth.penalty("A 5X"), 100)
    XCTAssertEqual(RouteHealth.penalty("A 12"), 0)
    XCTAssertLessThan(RouteHealth.score("B", delay: 100, web: 300),
      RouteHealth.score("C", delay: 50, web: 1000))
    XCTAssertFalse(state.needsReplacement(reachable: true, web: false, now: now))
    XCTAssertEqual(state.next, now.addingTimeInterval(5))
    XCTAssertTrue(state.needsReplacement(reachable: true, web: false, now: now))
    XCTAssertFalse(state.needsReplacement(reachable: true, web: true, now: now))
    XCTAssertEqual(state.next, now.addingTimeInterval(20))
    XCTAssertEqual(state.nextWebCheck, now.addingTimeInterval(20))
  }

  func testIntermittentFailuresAndRecovery() {
    var state = RouteHealth(pinned: "a")
    let now = Date()
    func check(_ seconds: Double, _ passed: Bool) -> Bool {
      state.needsReplacement(reachable: true, web: passed, now: now.addingTimeInterval(seconds))
    }
    for t in [0.0, 25.0] {
      XCTAssertFalse(check(t, false))
      XCTAssertFalse(check(t + 5, true))
      XCTAssertEqual(state.nextWebCheck, now.addingTimeInterval(t + 25))
    }
    XCTAssertTrue(check(50, false))
    XCTAssertEqual(state.unreachable, 0)
    for t in [55.0, 75.0, 95.0] { XCTAssertFalse(check(t, true)) }
    XCTAssertEqual(state.nextWebCheck, now.addingTimeInterval(215))
    XCTAssertFalse(check(215, false))
    XCTAssertFalse(check(220, true))
    XCTAssertFalse(check(240, false))
    XCTAssertFalse(check(245, true))
    XCTAssertFalse(check(430, false))
  }
}
