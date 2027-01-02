import SwiftUI
import XCTest

@testable import Tern

final class TrafficTests: XCTestCase {
  @MainActor func testReopenKeepsLastSampleUntilFreshData() {
    let model = Model()
    model.port = 7890
    let traffic = PanelTraffic(model)
    let rate = TrafficRate(up: 1536, down: 1048576)
    traffic.receive(rate)
    traffic.pause()
    model.port = 7890
    XCTAssertEqual(traffic.reading, .sample(rate))
    traffic.receive(nil)
    XCTAssertEqual(traffic.reading, .retrying)
    traffic.pause()
    XCTAssertEqual(traffic.reading, .sample(rate))
    let idle = TrafficRate(up: 0, down: 0)
    traffic.receive(idle)
    XCTAssertEqual(traffic.reading, .sample(idle))
    traffic.receive(rate)
    traffic.pause()
    model.port = nil
    model.port = 7890
    XCTAssertEqual(traffic.reading, .waiting)
    traffic.receive(rate)
    model.port = 7891
    XCTAssertEqual(traffic.reading, .waiting)
  }

  @MainActor func testRates() throws {
    let sample = try JSONDecoder().decode(
      TrafficRate.self, from: Data(#"{"up":1536,"down":1048576}"#.utf8))
    XCTAssertEqual(TrafficRate.display(sample.up).number, "1.5")
    XCTAssertEqual(TrafficRate.display(sample.up).unit, "KB/s")
    XCTAssertEqual(TrafficRate.display(sample.down).number, "1.0")
    XCTAssertEqual(TrafficRate.display(sample.down).unit, "MB/s")
    XCTAssertEqual(TrafficRate.display(0).number, "0.0")
    XCTAssertEqual(TrafficRate.display(1_048_575).unit, "KB/s")
    let disconnected = TrafficReading.home(connected: false, reading: .sample(sample))
    for key in [\TrafficRate.up, \TrafficRate.down] {
      XCTAssertEqual(disconnected.display(key).number, "0.0")
      XCTAssertEqual(disconnected.display(key).unit, "KB/s")
      let waiting = TrafficReading.home(connected: true, reading: .waiting).display(key)
      XCTAssertEqual(waiting.number, "0.0")
      XCTAssertEqual(waiting.unit, "KB/s")
      XCTAssertEqual(TrafficReading.retrying.display(key).number, "重连中…")
    }
    let width = PanelLayout.width - 2 * PanelLayout.inset
    for reading in [TrafficReading.waiting, .sample(sample), .retrying] {
      let view = NSHostingView(rootView: TrafficCards(reading: reading).frame(width: width))
      XCTAssertEqual(view.fittingSize, CGSize(width: width, height: PanelLayout.rates))
    }
  }

  @MainActor func testStream() async throws {
    guard FileManager.default.isExecutableFile(atPath: coreBinary.path) else {
      throw XCTSkip("Install mihomo")
    }
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let core = Core(directory: dir)
    let data = Data(#"[{"type":"http","server":"127.0.0.1","port":9,"name":"A"}]"#.utf8)
    let routes = try Routes([Source(name: "one", data: data)])
    let port = try await core.start(routes, selection: "A", purpose: .probe)
    let received = expectation(description: "traffic sample")
    let origin = ProcessInfo.processInfo.environment["TERN_TEST_HTTP_PORT"].flatMap(UInt16.init)
    var done = false
    let stream = Task {
      try await core.traffic(port: port) { rate in
        guard !done, origin == nil || (rate.down > 0 && rate.up > 0) else { return }
        done = true
        if origin != nil { print("Traffic sample: down=\(rate.down) up=\(rate.up)") }
        received.fulfill()
      }
    }
    if let origin {
      let curl = Process()
      curl.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
      curl.arguments = [
        "-q", "-fsS", "--max-time", "3", "--noproxy", "", "-x", "http://127.0.0.1:\(port)",
        "-o", "/dev/null", "http://127.0.0.1:\(origin)/",
      ]
      do {
        try curl.run()
        curl.waitUntilExit()
        XCTAssertEqual(curl.terminationStatus, 0)
      } catch { XCTFail(error.localizedDescription) }
    }
    await fulfillment(of: [received], timeout: 5)
    stream.cancel()
    _ = await stream.result
    await core.stop()
    XCTAssertTrue(mixedPortAvailable(Int32(port)))
  }
}
