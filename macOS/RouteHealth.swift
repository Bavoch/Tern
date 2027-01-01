import Foundation

struct RouteHealth {
  var pinned: String?
  var failures = 0
  var unreachable = 0
  var latency: Int?
  var next = Date.distantPast
  var nextWebCheck = Date.distantPast
  var rejected = [String: Date]()

  static func accepts(status: Int, exit: Int32, bytes: Int) -> Bool {
    exit == 0 && (200..<300).contains(status) && bytes > 0
  }

  // Mihomo 的 delay 对 403 也会返回毫秒数。只向公开页面发送无账号、无 Cookie 的 GET。
  static func fetch(_ url: String, port: Int, socks: Bool = false) async -> Bool {
    await Task.detached(priority: .utility) {
      let curl = Process()
      let pipe = Pipe()
      curl.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
      let scheme = socks ? "socks5h" : "http"
      curl.arguments = [
        "-q", "-s", "--noproxy", "", "-x", "\(scheme)://127.0.0.1:\(port)",
        "--proto", "=https", "-L", "--max-redirs", "3", "--compressed", "--connect-timeout", "3",
        "--max-time", "6", "-o", "/dev/null", "-w", "%{http_code} %{size_download}", url,
      ]
      curl.standardOutput = pipe
      curl.standardError = FileHandle.nullDevice
      guard (try? curl.run()) != nil else { return false }
      curl.waitUntilExit()
      let values = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        .split(separator: " ").compactMap { Int($0) }
      if socks { return curl.terminationStatus == 0 && values.first == 204 }
      return values.count == 2
        && accepts(status: values[0], exit: curl.terminationStatus, bytes: values[1])
    }.value
  }

  static func usable(port: Int) async -> Bool {
    async let ai = fetch("https://chatgpt.com/", port: port)
    async let git = fetch("https://github.com/robots.txt", port: port)
    async let tunnel = fetch(Routes.probe, port: port, socks: true)
    let result = await (ai, git, tunnel)
    return result.0 && result.1 && result.2
  }

  func candidates(_ names: [String], delays: [String: Int], now: Date) -> [String] {
    names.filter { $0 != pinned && (rejected[$0] ?? .distantPast) <= now }
      .sorted { (delays[$0] ?? Int.max) < (delays[$1] ?? Int.max) }
  }

  mutating func needsReplacement(reachable: Bool, web: Bool?, now: Date) -> Bool {
    next = now.addingTimeInterval(30)
    guard pinned != nil else { return true }
    unreachable = reachable ? 0 : unreachable + 1
    if reachable && web != false {
      failures = 0
      if web == true { nextWebCheck = now.addingTimeInterval(300) }
      return false
    }
    failures += 1
    next = now.addingTimeInterval(5)
    nextWebCheck = .distantPast
    return failures >= 2
  }

  // 候选用独立回环内核验证，失败或取消都不改变业务线路。
  mutating func review(core: Core, routes: Routes, group: String, port: Int) async throws -> String?
  {
    guard let names = routes.lists[group] else { return nil }
    if pinned != nil {
      latency = (try? await core.currentDelay()) ?? 0
      let reachable = (latency ?? 0) > 0
      var web: Bool?
      if reachable && nextWebCheck <= Date() { web = await Self.usable(port: port) }
      try Task.checkCancellation()
      guard needsReplacement(reachable: reachable, web: web, now: Date()) else { return nil }
    }
    let delays = (try? await core.delays(group)) ?? [:]
    try Task.checkCancellation()
    rejected = rejected.filter { $0.value > Date() }
    let shortlist = candidates(names, delays: delays, now: Date()).prefix(4)
    guard let first = shortlist.first else { throw Failure("暂无其他可用线路，将自动重试") }
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(
      at: dir, withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: dir) }
    let trial = Core(directory: dir)
    var check = routes
    check.routing = .global
    do {
      let testPort = try await trial.start(check, selection: first, purpose: .probe)
      for name in shortlist {
        try Task.checkCancellation()
        if name != first { try await trial.choose(name) }
        guard try await trial.snapshot().actual == name else { throw Failure("未能确认候选线路") }
        if await Self.usable(port: testPort) {
          try Task.checkCancellation()
          await trial.stop()
          if let pinned { rejected[pinned] = Date().addingTimeInterval(180) }
          pinned = name
          latency = delays[name]
          unreachable = 0
          failures = 0
          next = Date().addingTimeInterval(30)
          nextWebCheck = Date().addingTimeInterval(300)
          return name
        }
        rejected[name] = Date().addingTimeInterval(180)
      }
      throw Failure("候选线路未通过服务可用性检测，将自动重试")
    } catch {
      await trial.stop()
      throw error
    }
  }
}
