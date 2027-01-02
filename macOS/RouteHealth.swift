import Foundation

struct RouteHealth {
  var pinned: String?
  var failures = 0
  var recentChecks: [(time: Date, failed: Bool)] = []
  var unreachable = 0
  var latency: Int?
  var next = Date.distantPast
  var nextComparison = Date.distantPast
  var nextCostCheck = Date.distantPast
  var nextWebCheck = Date.distantPast
  var rejected = [String: Date]()

  static func accepts(status: Int, exit: Int32, bytes: Int) -> Bool {
    exit == 0 && (200..<300).contains(status) && bytes > 0
  }

  // Mihomo 的 delay 对 403 也会返回毫秒数。只向公开页面发送无账号、无 Cookie 的 GET。
  static func measure(_ url: String, port: Int, socks: Bool = false) async -> Int? {
    await Task.detached(priority: .utility) { () -> Int? in
      let curl = Process()
      let pipe = Pipe()
      curl.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
      let scheme = socks ? "socks5h" : "http"
      curl.arguments = [
        "-q", "-s", "--noproxy", "", "-x", "\(scheme)://127.0.0.1:\(port)",
        "--proto", "=https", "-L", "--max-redirs", "3", "--compressed", "--connect-timeout", "3",
        "--max-time", "5", "-o", "/dev/null", "-w", "%{http_code} %{size_download} %{time_total}", url,
      ]
      curl.standardOutput = pipe
      curl.standardError = FileHandle.nullDevice
      guard (try? curl.run()) != nil else { return nil }
      curl.waitUntilExit()
      let fields = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        .split(separator: " ")
      guard fields.count == 3, let status = Int(fields[0]), let size = Int(fields[1]),
        let seconds = Double(fields[2]), curl.terminationStatus == 0,
        socks ? status == 204 : accepts(status: status, exit: curl.terminationStatus, bytes: size)
      else { return nil }
      return Int(seconds * 1000)
    }.value
  }

  static func sample(port: Int, full: Bool) async -> Int? {
    async let ai = measure(full ? "https://chatgpt.com/" : "https://chatgpt.com/robots.txt", port: port)
    async let git = measure("https://github.com/robots.txt", port: port)
    async let tunnel = measure(Routes.probe, port: port, socks: true)
    let values = await [ai, git, tunnel].compactMap { $0 }
    guard values.count == 3 else { return nil }
    return (values.reduce(0, +) + (values.max() ?? 0)) / 4
  }

  static func usable(port: Int) async -> Bool {
    if await sample(port: port, full: true) != nil { return true }
    guard !Task.isCancelled else { return false }
    do { try await Task.sleep(for: .milliseconds(500)) } catch { return false }
    return await sample(port: port, full: true) != nil
  }

  static func penalty(_ name: String) -> Int {
    if name.contains("勿跑大流量") { return 100 }
    let text = name.lowercased()
    guard let range = text.range(of: #"(?:[0-9]+(?:[.][0-9]+)?\s*(?:倍|[x×](?![a-z0-9]))|倍率\s*[:：]?\s*[0-9]+(?:[.][0-9]+)?)"#, options: .regularExpression),
      let number = text[range].split(whereSeparator: { !$0.isNumber && $0 != "." }).first,
      let factor = Double(number), factor > 1 else { return 0 }
    return Int(min(100, (factor - 1) * 25))
  }

  static func score(_ name: String, delay: Int?, web: Int) -> Int {
    (delay ?? 2000) + web / 2 + penalty(name)
  }

  func candidates(_ names: [String], delays: [String: Int], now: Date) -> [String] {
    var ranked = names.filter { $0 != pinned && (rejected[$0] ?? .distantPast) <= now }
      .map { ($0, Self.score($0, delay: delays[$0], web: 0)) }
      .sorted { $0.1 < $1.1 }.map { $0.0 }
    // Alternate cost-aware and raw latency picks, skipping links already shortlisted.
    for slot in [1, 3] where slot < ranked.count {
      let fastest = (slot..<ranked.count).min {
        (delays[ranked[$0]] ?? .max) < (delays[ranked[$1]] ?? .max)
      }
      if let fastest, fastest != slot {
        let name = ranked.remove(at: fastest)
        ranked.insert(name, at: slot)
      }
    }
    return ranked
  }

  mutating func needsReplacement(reachable: Bool, web: Bool?, now: Date) -> Bool {
    next = now.addingTimeInterval(20)
    guard pinned != nil else { return true }
    // A latency-only success cannot clear a failed multi-site check.
    recentChecks.removeAll { now.timeIntervalSince($0.time) > 180 || $0.time > now }
    if !reachable || web != nil {
      recentChecks.append((now, !reachable || web == false))
      if recentChecks.count > 5 { recentChecks.removeFirst() }
    }
    unreachable = reachable ? 0 : unreachable + 1
    if reachable && web != false {
      failures = 0
      if web == true {
        let unstable = recentChecks.suffix(3).contains { $0.failed }
        nextWebCheck = now.addingTimeInterval(unstable ? 20 : 120)
      }
      return false
    }
    failures += 1
    next = now.addingTimeInterval(5)
    nextWebCheck = .distantPast
    return failures >= 2 || recentChecks.filter { $0.failed }.count >= 3
  }

  // 候选用独立回环内核验证，失败或取消都不改变业务线路。
  mutating func review(core: Core, routes: Routes, group: String, port: Int) async throws -> String?
  {
    guard let names = routes.lists[group] else { return nil }
    var baseline: Int?
    if let current = pinned, let actual = try await core.snapshot().actual, actual != current {
      rejected[current] = Date().addingTimeInterval(180)
      pinned = nil
      failures = 0
      unreachable = 0
      recentChecks.removeAll()
    }
    if let current = pinned {
      latency = try await core.nodeDelay("Route")
      let reachable = (latency ?? 0) > 0
      var web: Bool?
      var sample: Int?
      if reachable && (nextWebCheck <= Date() || (latency ?? 0) > 800) {
        sample = await Self.sample(port: port, full: false)
        web = sample != nil
      }
      try Task.checkCancellation()
      if !needsReplacement(reachable: reachable, web: web, now: Date()) {
        guard let sample, nextComparison <= Date(),
          (Self.penalty(current) > 0 && nextCostCheck <= Date()) || sample > 1000 || (latency ?? 0) > 500 else { return nil }
        nextComparison = Date().addingTimeInterval(600)
        baseline = Self.score(current, delay: latency, web: sample)
      }
    }
    let delays = try await core.delays(group, timeout: 2500)
    try Task.checkCancellation()
    rejected = rejected.filter { $0.value > Date() }
    let shortlist = candidates(names, delays: delays, now: Date()).prefix(4)
    guard let first = shortlist.first else {
      if baseline != nil { return nil }
      throw Failure("暂无其他可用线路，将自动重试")
    }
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
      var finalists = [(name: String, score: Int)]()
      for name in shortlist {
        try Task.checkCancellation()
        if name != first { try await trial.choose(name) }
        guard try await trial.snapshot().actual == name else { throw Failure("未能确认候选线路") }
        if let web = await Self.sample(port: testPort, full: false) {
          let score = Self.score(name, delay: delays[name], web: web)
          finalists.append((name, score))
          if finalists.count == 2 { break }
        } else {
          rejected[name] = Date().addingTimeInterval(180)
        }
      }
      try Task.checkCancellation()
      // Repeat the measurement after other connections have warmed up. Penalize the slower round.
      var winner: (name: String, score: Int)?
      for best in finalists.sorted(by: { $0.score < $1.score }) {
        if let baseline, best.score + 150 >= baseline {
          break
        }
        if best.name != (try await trial.snapshot()).actual { try await trial.choose(best.name) }
        guard try await trial.snapshot().actual == best.name,
          let web = await Self.sample(port: testPort, full: true),
          !Task.isCancelled,
          let repeatWeb = await Self.sample(port: testPort, full: false) else {
          rejected[best.name] = Date().addingTimeInterval(180)
          continue
        }
        try Task.checkCancellation()
        let cost = max(best.score, Self.score(best.name, delay: delays[best.name], web: max(web, repeatWeb)))
        if cost < (winner?.score ?? .max) { winner = (best.name, cost) }
      }
      if let best = winner, baseline.map({ best.score + 150 < $0 }) ?? true {
        await trial.stop()
        if let pinned, baseline == nil { rejected[pinned] = Date().addingTimeInterval(180) }
        recentChecks.removeAll()
        pinned = best.name
        latency = delays[best.name]
        unreachable = 0
        failures = 0
        next = Date().addingTimeInterval(20)
        nextWebCheck = Date().addingTimeInterval(20)
        nextComparison = nextWebCheck
        nextCostCheck = Date().addingTimeInterval(600)
        return best.name
      }
      if baseline != nil {
        await trial.stop()
        return nil
      }
      throw Failure("候选线路未通过服务可用性检测，将自动重试")
    } catch {
      await trial.stop()
      throw error
    }
  }
}
