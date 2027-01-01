import Combine
import XCTest

@testable import Tern

final class PerformanceTests: XCTestCase {
  @MainActor func testIdleSchedule() {
    let model = Model()
    let now = Date()
    XCTAssertEqual(model.monitorInterval(now: now), 86400)
    model.sources = [
      Source(
        name: "local", address: "https://example.invalid", hours: 6,
        updated: now.addingTimeInterval(-21591))
    ]
    XCTAssertEqual(model.monitorInterval(now: now), 9, accuracy: 0.01)
    XCTAssertEqual(model.monitorInterval(now: now.addingTimeInterval(-3600)), 60)
    model.visible = true
    XCTAssertEqual(model.monitorInterval(now: now), 1)
    model.visible = false
    model.port = 17891
    XCTAssertEqual(model.monitorInterval(now: now), 1)
  }

  @MainActor func testBatchDelayPublication() {
    let model = Model()
    model.delay = ["pinned": 1, "stored": 20]
    var count = 0
    let observer = model.$delay.dropFirst().sink { _ in count += 1 }
    let updates = ["pinned": 50, "A": 20, "B": 30]
    model.mergeDelays(updates, preserving: "pinned")
    model.mergeDelays(updates, preserving: "pinned")
    XCTAssertEqual(count, 1)
    XCTAssertEqual(model.delay, ["pinned": 1, "stored": 20, "A": 20, "B": 30])
    observer.cancel()
  }

  func testSuffixCollision() throws {
    let data = try JSONSerialization.data(
      withJSONObject: ["A", "A · x 1", "A", "A", "Auto"].map {
        ["name": $0, "server": "127.0.0.1", "type": "http"]
      })
    let routes = try Routes([Source(name: "x", data: data)])
    XCTAssertEqual(routes.lists["Auto"], ["A", "A · x 1", "A · x 2", "A · x 3", "Auto · x 1"])
  }

  func testProviderSelection() {
    XCTAssertTrue(Routing.requiredProviders(for: ["MATCH,Route"]).isEmpty)
    XCTAssertEqual(Routing.requiredProviders(for: ["RULE-SET,geoip-cn,DIRECT"]), ["geoip-cn"])
    XCTAssertEqual(
      Routing.requiredProviders(for: ["AND,((RULE-SET,geoip-cn),(NETWORK,TCP)),DIRECT"]),
      Set(Routing.providers.keys))
  }

  func testGlobalAndRules() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let core = Core(directory: dir)
    var routes = try Routes([
      Source(
        name: "one", data: Data(#"[{"type":"http","server":"127.0.0.1","port":9,"name":"A"}]"#.utf8)
      )
    ])
    do {
      routes.routing = .global
      let port = try await core.start(routes, selection: "A", purpose: .probe)
      let ruleFile = dir.appendingPathComponent("geoip-cn.mrs")
      XCTAssertFalse(FileManager.default.fileExists(atPath: ruleFile.path))
      if ProcessInfo.processInfo.environment["TERN_BENCH"] == "1" {
        let (pid, _) = try await core.identity(port)
        for _ in 0..<3 {
          try await Task.sleep(for: .milliseconds(500))
          var info = rusage_info_v4()
          let status = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
              proc_pid_rusage(pid, RUSAGE_INFO_V4, $0)
            }
          }
          XCTAssertEqual(status, 0)
          print("BENCH global=\(info.ri_phys_footprint)")
        }
      }
      routes.routing = .subscription
      try await core.reload(routes, selection: "A", port: port)
      XCTAssertTrue(FileManager.default.fileExists(atPath: ruleFile.path))
      routes.routing = .global
      try await core.reload(routes, selection: "A", port: port)
      let snapshot = try await core.snapshot()
      XCTAssertEqual(snapshot.actual, "A")
      await core.stop()
      XCTAssertTrue(mixedPortAvailable(Int32(port)))
    } catch {
      await core.stop()
      throw error
    }
  }

  func testLocalWorkload() async throws {
    guard ProcessInfo.processInfo.environment["TERN_BENCH"] == "1" else {
      throw XCTSkip("Opt-in isolated release benchmark")
    }
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let core = Core(directory: dir)
    let data = try JSONSerialization.data(
      withJSONObject: (0..<1000).map { _ in
        ["name": "A", "type": "http", "server": "127.0.0.1", "port": 9] as Object
      })
    let source = Source(name: "local", data: data)
    let small = try Routes([
      Source(
        name: "small",
        data: Data(#"[{"type":"http","server":"127.0.0.1","port":9,"name":"A"}]"#.utf8))
    ])
    for _ in 0..<6 {
      let start = ContinuousClock.now
      let routes = try Routes([source])
      let parsed = ContinuousClock.now
      XCTAssertEqual(routes.proxies.count, 1000)
      do {
        let port = try await core.start(small, selection: "A", purpose: .probe)
        let ready = ContinuousClock.now
        let snapshot = try await core.snapshot()
        XCTAssertEqual(snapshot.actual, "A")
        await core.stop()
        XCTAssertTrue(mixedPortAvailable(Int32(port)))
        print("BENCH parse=\(parsed-start) ready=\(ready-parsed)")
      } catch {
        await core.stop()
        throw error
      }
    }
  }
}
