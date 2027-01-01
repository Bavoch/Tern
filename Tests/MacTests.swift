import XCTest

@testable import Tern

final class MacTests: XCTestCase {
  func testRestore() {
    var current = SystemProxy.fields(7890)
    current["HTTPSProxy"] = "other"
    let result = SystemProxy.restore(
      current, ["HTTPEnable": 0, "HTTPProxy": "original"], port: 7890)
    XCTAssertEqual(result["HTTPProxy"] as? String, "original")
    XCTAssertNil(result["HTTPPort"])
    XCTAssertEqual(result["HTTPSProxy"] as? String, "other")
  }
  func testGuardEOF() throws {
    let guardProcess = Process()
    let input = Pipe()
    let output = Pipe()
    guardProcess.executableURL = guardBinary
    guardProcess.arguments = ["/bin/sleep", "15", "0", "0", "0"]
    guardProcess.standardInput = input
    guardProcess.standardOutput = output
    try guardProcess.run()
    defer {
      try? input.fileHandleForWriting.close()
      guardProcess.waitUntilExit()
    }
    let data = output.fileHandleForReading.readData(ofLength: 4)
    guard data.count == 4 else { return XCTFail("guard did not start") }
    let pid = data.withUnsafeBytes { $0.loadUnaligned(as: pid_t.self) }
    XCTAssertEqual(kill(pid, 0), 0)
    try input.fileHandleForWriting.close()
    guardProcess.waitUntilExit()
    XCTAssertEqual(kill(pid, 0), -1)
  }
  func testRoutes() async throws {
    let data = Data(#"[{"type":"http","server":"127.0.0.1","port":9,"name":"Auto"}]"#.utf8)
    let first = Source(name: "A", data: data)
    let second = Source(name: "B", data: data)
    let routes = try Routes([first, second])
    XCTAssertEqual(Set(routes.lists["Auto"]!).count, 2)
    XCTAssertEqual(routes.lists[first.id.uuidString]?.count, 1)
    guard FileManager.default.isExecutableFile(atPath: root.appendingPathComponent("mihomo").path)
    else { throw XCTSkip("Install mihomo") }
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let core = Core(directory: dir)
    do {
      let port = try await core.start(routes, selection: "Auto")
      let identity = try await core.identity(port)
      XCTAssertNotEqual(identity.0, identity.1)
      do {
        _ = try await core.identity(port == 7890 ? 17891 : 7890)
        XCTFail()
      } catch {}
      try await core.choose(first.id.uuidString)
      let changed = try Routes([second])
      try await core.reload(changed, selection: second.id.uuidString, port: port)
      let state = try await core.snapshot()
      XCTAssertEqual(state.actual, changed.lists[second.id.uuidString]?.first)
      try await core.reload(routes, selection: first.id.uuidString, port: port)
      await core.stop()
      XCTAssertTrue(free(Int32(port), SOCK_STREAM))
      XCTAssertTrue(free(Int32(port), SOCK_DGRAM))
    } catch {
      await core.stop()
      throw error
    }
  }
}
