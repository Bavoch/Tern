import XCTest
import Darwin
@testable import Tern

final class ProxyPortTests: XCTestCase {
  func testOrder() async throws {
    for (release, backup, expected, waits) in [
      (0, 0, 7890, 0), (4, 17891, 7890, 4), (12, 17891, 7890, 12),
      (13, 17893, 17893, 12), (13, 0, 0, 12)
    ] {
      var seen = [Int]()
      var ticks = 0
      do {
        let result = try await StartPurpose.connect.mixedPort(available: { p in
          seen.append(Int(p))
          return p == 7890 ? ticks >= release : Int(p) == backup
        }, sleep: { ns in
          XCTAssertEqual(ns, 250_000_000)
          ticks += 1
        })
        XCTAssertEqual(Int(result), expected)
      } catch {
        XCTAssertEqual(expected, 0)
        XCTAssertEqual(error.localizedDescription, "没有空闲端口")
      }
      XCTAssertEqual(ticks, waits)
      let backups = expected == 7890 ? [] : Array(17891...(expected == 0 ? 17922 : expected))
      XCTAssertEqual(seen, Array(repeating: 7890, count: waits + 1) + backups)
    }
    for purpose in [StartPurpose.probe, .validate] {
      let result = try await purpose.mixedPort(available: { $0 != 7890 }, sleep: { _ in XCTFail() })
      XCTAssertEqual(result, 17891)
    }
  }

  func testLoopback() throws {
    for type in [SOCK_DGRAM, SOCK_STREAM] {
      var addr = sockaddr_in()
      addr.sin_family = sa_family_t(AF_INET)
      addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
      addr.sin_addr.s_addr = inet_addr("127.0.0.1")
      var size = socklen_t(addr.sin_len)
      try withUnsafeMutablePointer(to: &addr) { a in
        try a.withMemoryRebound(to: sockaddr.self, capacity: 1) { ptr in
          let fd = socket(AF_INET, type, 0)
          var open = true
          defer { if open { close(fd) } }
          try XCTSkipUnless(Darwin.bind(fd, ptr, size) == 0 && getsockname(fd, ptr, &size) == 0)
          let port = Int32(UInt16(bigEndian: a.pointee.sin_port))
          if type == SOCK_STREAM { XCTAssertEqual(listen(fd, 1), 0) }
          XCTAssertFalse(mixedPortAvailable(port))
          if type == SOCK_STREAM {
            let client = socket(AF_INET, type, 0)
            defer { close(client) }
            try XCTSkipUnless(connect(client, ptr, size) == 0)
            let peer = accept(fd, nil, nil)
            try XCTSkipUnless(peer >= 0)
            close(peer)
            close(fd)
            open = false
            XCTAssertTrue(mixedPortAvailable(port), "FIN_WAIT must not block a new listener")
            var byte: UInt8 = 0
            XCTAssertEqual(read(client, &byte, 1), 0)
          }
          if open { close(fd) }
          open = false
          XCTAssertTrue(mixedPortAvailable(port), "port \(port), type \(type)")
        }
      }
    }
  }
}
