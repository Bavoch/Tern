import Foundation
import PortCheck

struct Routes {
  static let probe = "https://www.gstatic.com/generate_204"
  var lists: [String: [String]] = ["Auto": []]
  var proxies = [Object]()
  var sharing = false
  var allowedIPs = ["127.0.0.0/8", "::1/128", "10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16"]
  var routing = Routing.subscription
  var sources: [Source]
  var owners = [String: UUID]()
  func retained(_ key: String, from previous: Routes) -> String {
    if lists[key] != nil { return key }
    if let id = owners[key], id == previous.owners[key] { return key }
    return "Auto"
  }
  init(_ sources: [Source]) throws {
    self.sources = sources
    var used = Set(
      ["Route", "Auto", "DIRECT", "REJECT", "GLOBAL", "PASS", "COMPATIBLE", "REJECT-DROP"]
        + sources.map { $0.id.uuidString })
    var nextSuffix = [String: Int]()
    for source in sources {
      guard let rows = try JSONSerialization.jsonObject(with: source.data) as? [Object],
        !rows.isEmpty
      else { throw Failure("订阅为空") }
      for var row in rows {
        guard let base = row["name"] as? String,
          !base.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
          !["剩余流量", "距离下次", "套餐到期", "如果可用", "建议每天"].contains(where: base.hasPrefix),
          row["server"] is String, row["type"] is String
        else { continue }
        var name = base
        if !used.insert(base).inserted {
          let prefix = "\(base) · \(source.name) "
          var index = nextSuffix[prefix] ?? 1
          repeat {
            name = prefix + String(index)
            index += 1
          } while !used.insert(name).inserted
          nextSuffix[prefix] = index
        }
        owners[name] = source.id
        row["name"] = name
        lists["Auto", default: []].append(name)
        lists[source.id.uuidString, default: []].append(name)
        proxies.append(row)
      }
      guard lists[source.id.uuidString] != nil else { throw Failure("订阅没有可用节点") }
    }
  }
  func config(_ selection: String, port: Int, controller: Int, secret: String) throws
    -> (data: Data, providers: Set<String>)
  {
    var options = Array(lists.keys) + lists["Auto", default: []]
    options.removeAll { $0 == selection }
    options.insert(selection, at: 0)
    var groups: [Object] = [["type": "select", "name": "Route", "proxies": options]]
    for (key, names) in lists {
      groups.append([
        "name": key, "type": "url-test", "proxies": names, "url": Self.probe, "interval": 300,
        "tolerance": 60, "lazy": true,
      ])
    }
    let network = network(for: selection)
    let rules = policy(selection)
    let required = Routing.requiredProviders(for: rules)
    var config: Object = [
      "mixed-port": port, "allow-lan": sharing, "bind-address": "*",
      "lan-allowed-ips": allowedIPs,
      "external-controller": "127.0.0.1:\(controller)",
      "secret": secret, "mode": "rule", "ipv6": network.ipv6,
      "proxies": proxies, "proxy-groups": groups,
      "rule-providers": Routing.providers.filter { required.contains($0.key) },
      "rules": [
        "DOMAIN-SUFFIX,localhost,DIRECT", "DOMAIN-SUFFIX,local,DIRECT",
        "IP-CIDR,127.0.0.0/8,DIRECT,no-resolve", "IP-CIDR,10.0.0.0/8,DIRECT,no-resolve",
        "IP-CIDR,172.16.0.0/12,DIRECT,no-resolve", "IP-CIDR,192.168.0.0/16,DIRECT,no-resolve",
        "IP-CIDR,169.254.0.0/16,DIRECT,no-resolve", "IP-CIDR6,fc00::/7,DIRECT,no-resolve",
        "IP-CIDR6,fe80::/10,DIRECT,no-resolve", "IP-CIDR6,::1/128,DIRECT,no-resolve",
      ] + rules,
    ]
    config["tcp-concurrent"] = network.concurrent
    config["unified-delay"] = network.unified
    config["dns"] = nodeDNS(ipv6: network.ipv6)
    return (try JSONSerialization.data(withJSONObject: config, options: .withoutEscapingSlashes), required)
  }
}

func free(_ port: Int32, _ type: Int32) -> Bool {
  bindProbe(port, type, reuseAddress: false)
}

private func bindProbe(_ port: Int32, _ type: Int32, reuseAddress: Bool) -> Bool {
  let fd = socket(AF_INET, type, 0)
  guard fd >= 0 else { return false }
  defer { close(fd) }
  if reuseAddress {
    var one: Int32 = 1
    guard
      setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &one, socklen_t(MemoryLayout.size(ofValue: one)))
        == 0
    else { return false }
  }
  var addr = sockaddr_in()
  addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
  addr.sin_family = sa_family_t(AF_INET)
  addr.sin_port = UInt16(port).bigEndian
  addr.sin_addr.s_addr = inet_addr("127.0.0.1")
  return withUnsafePointer(to: &addr) { ptr in
    ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
      bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) == 0
    }
  }
}

func mixedPortAvailable(_ port: Int32) -> Bool {
  guard free(port, SOCK_DGRAM) else { return false }
  if free(port, SOCK_STREAM) { return true }
  return tern_closing_only(port) && bindProbe(port, SOCK_STREAM, reuseAddress: true)
}

func waitForPortRelease(
  _ port: Int32, available: (Int32) -> Bool,
  sleep: (UInt64) async throws -> Void
) async throws -> Bool {
  if available(port) { return true }
  for _ in 0..<12 {
    try await sleep(250_000_000)
    if available(port) { return true }
  }
  return false
}

enum StartPurpose {
  case connect, probe, validate

  func mixedPort(
    available: (Int32) -> Bool = mixedPortAvailable,
    sleep: (UInt64) async throws -> Void = { try await Task.sleep(nanoseconds: $0) }
  ) async throws -> Int32 {
    if self == .connect, try await waitForPortRelease(7890, available: available, sleep: sleep) {
      return 7890
    }
    guard let port = (Int32(17891)...17922).first(where: available) else {
      throw Failure("没有空闲端口")
    }
    return port
  }
}

struct TrafficRate: Decodable, Equatable {
  let up, down: UInt64

  static func display(_ bytes: UInt64) -> (number: String, unit: String) {
    let mb = bytes >= 1_048_576
    return (String(format: "%.1f", Double(bytes) / (mb ? 1_048_576 : 1024)), mb ? "MB/s" : "KB/s")
  }
}

actor Core {
  private let storage: URL
  init(directory: URL = Tern.storage) { self.storage = directory }
  private var process: Process?
  private var controller = 0
  private var sharing = false
  private let secret = UUID().uuidString
  private lazy var session: URLSession = {
    let config = URLSessionConfiguration.ephemeral
    config.connectionProxyDictionary = [:]
    config.urlCache = nil
    config.httpCookieStorage = nil
    return URLSession(configuration: config)
  }()
  private var lease: FileHandle?
  private var pid: pid_t = 0
  var alive: Bool { process?.isRunning == true && tern_child(pid, process?.processIdentifier ?? 0) }
  func identity(_ port: Int) throws -> (Int32, Int32) {
    guard let process, alive, tern_child(process.processIdentifier, getpid()),
      tern_ready_mode(pid, Int32(port), Int32(controller), sharing)
    else { throw Failure("本机代理端口未就绪") }
    return (pid, process.processIdentifier)
  }
  func stop() {
    try? lease?.close()
    lease = nil
    pid = 0
    if let process, process.isRunning {
      process.waitUntilExit()
    }
    process = nil
  }
  func start(_ routes: Routes, selection: String, purpose: StartPurpose = .connect) async throws
    -> Int
  {
    stop()
    var routes = routes
    if purpose != .connect { routes.sharing = false }
    sharing = routes.sharing
    if !bundled && !FileManager.default.isExecutableFile(atPath: coreBinary.path) {
      throw Failure("找不到代理内核，请检查 mihomo 文件并从当前项目目录重新启动 Tern")
    }
    let validate = purpose == .validate
    let port = try await purpose.mixedPort()
    guard let ctl = (19091...19122).first(where: { free($0, SOCK_STREAM) })
    else { throw Failure("没有空闲端口") }
    controller = Int(ctl)
    let file = storage.appendingPathComponent("config-\(UUID().uuidString).yaml")
    let config = try routes.config(selection, port: Int(port), controller: controller, secret: secret)
    try Routing.install(in: storage, required: config.providers)
    try config.data.write(to: file, options: .atomic)
    defer { try? FileManager.default.removeItem(at: file) }
    let p = Process()
    let binary = coreBinary
    let input = Pipe()
    let output = Pipe()
    p.executableURL = validate ? binary : guardBinary
    p.arguments =
      (validate ? [] : [binary.path]) + ["-d", storage.path, "-f", file.path]
      + (validate ? ["-t"] : [])
    if !validate {
      p.standardInput = input
      p.standardOutput = output
    } else {
      p.standardOutput = FileHandle.nullDevice
    }
    p.standardError = FileHandle.nullDevice
    do { try p.run() } catch { throw Failure("请在项目目录安装 Mac 版 mihomo") }
    process = p
    if validate {
      p.waitUntilExit()
      guard p.terminationStatus == 0 else { throw Failure("内核无法使用这些节点，请检查订阅") }
      return 0
    }
    lease = input.fileHandleForWriting
    let bytes = output.fileHandleForReading.readData(ofLength: MemoryLayout<pid_t>.size)
    guard bytes.count == MemoryLayout<pid_t>.size else {
      stop()
      throw Failure("内核守护进程未就绪")
    }
    pid = bytes.withUnsafeBytes { $0.loadUnaligned(as: pid_t.self) }
    do {
      for attempt in 0..<62 {
        guard p.isRunning, process === p else { break }
        try await readinessPause(attempt)
        guard process === p else { throw CancellationError() }
        guard (try? identity(Int(port))) != nil, let current = try? await request("/configs"),
          current["mixed-port"] as? Int == Int(port) else { continue }
        guard process === p else { throw CancellationError() }
        try await verifyRules(config.providers)
        guard process === p else { throw CancellationError() }
        try await choose(selection)
        guard process === p else { throw CancellationError() }
        return Int(port)
      }
      throw Failure("内核启动失败，请检查端口和订阅")
    } catch {
      if process === p { stop() }
      throw error
    }
  }

  // Split only the first 100 ms into three probes, retaining the existing slow-start budget.
  private func readinessPause(_ attempt: Int) async throws {
    let early = [25, 35, 40]
    try await Task.sleep(for: .milliseconds(attempt < early.count ? early[attempt] : 100))
  }
  private func controllerRequest(_ path: String) -> URLRequest {
    var req = URLRequest(
      url: URL(string: "http://127.0.0.1:\(controller)" + path)!, timeoutInterval: 8)
    req.setValue("Bearer " + secret, forHTTPHeaderField: "Authorization")
    return req
  }

  func traffic(port: Int, receive: @MainActor (TrafficRate) -> Void) async throws {
    _ = try identity(port)
    let (bytes, response) = try await session.bytes(for: controllerRequest("/traffic"))
    defer { bytes.task.cancel() }
    guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw Failure("读取速率失败") }
    let decoder = JSONDecoder()
    var last: TrafficRate?
    for try await line in bytes.lines {
      try Task.checkCancellation()
      let rate = try decoder.decode(TrafficRate.self, from: Data(line.utf8))
      if last != rate {
        await receive(rate)
        last = rate
      }
    }
  }

  private func request(_ path: String, body: Object? = nil, nodeProbe: Bool = false, clear: Bool = false) async throws -> Object {
    var req = controllerRequest(path)
    if clear { req.httpMethod = "DELETE" }
    if let body {
      req.httpMethod = "PUT"
      req.httpBody = try JSONSerialization.data(withJSONObject: body)
      req.setValue("application/json", forHTTPHeaderField: "Content-Type")
    }
    let (data, response) = try await session.data(for: req)
    guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
      let status = (response as? HTTPURLResponse)?.statusCode ?? 0
      // Mihomo reports a failed individual latency check as 503 or 504.
      if nodeProbe && (status == 503 || status == 504) { return ["delay": 0] }
      let action = path.contains("/delay?") ? "线路测速" : (body == nil ? "读取内核状态" : "应用线路配置")
      throw Failure("\(action)失败（HTTP \(status)）")
    }
    return data.isEmpty ? [:] : try JSONSerialization.jsonObject(with: data) as? Object ?? [:]
  }
  func choose(_ name: String) async throws {
    _ = try await request("/proxies/Route", body: ["name": name])
  }
  func releasePreference(_ group: String) async throws {
    guard group == "Auto" || UUID(uuidString: group) != nil else { throw Failure("自动组无效") }
    _ = try await request("/proxies/\(group)", clear: true)
  }

  func activateVerified(_ name: String, group: String) async throws {
    guard group == "Auto" || UUID(uuidString: group) != nil else { throw Failure("自动组无效") }
    // Keep the URLTest group in the data path so dial failures can trigger immediate failover.
    let path = "/proxies/\(group)"
    let previous = try await request(path)["fixed"] as? String
    do {
      _ = try await request(path, body: ["name": name])
      try await choose(group)
      let state = try await snapshot()
      guard state.selection == group, state.actual == name else { throw Failure("线路切换未生效") }
    } catch {
      if let previous, !previous.isEmpty {
        _ = try await request(path, body: ["name": previous])
      } else {
        try await releasePreference(group)
      }
      throw error
    }
  }

  func nodeDelay(_ name: String) async throws -> Int {
    guard let segment = name.addingPercentEncoding(withAllowedCharacters: .alphanumerics)
    else { throw Failure("无法识别节点名称") }
    let result = try await request(
      "/proxies/\(segment)/delay?timeout=5000&url=\(Routes.probe)", nodeProbe: true)
    return result["delay"] as? Int ?? 0
  }

  func currentDelay() async throws -> Int {
    var failure: Error = Failure("当前线路测速无响应")
    for attempt in 0...1 {
      if attempt > 0 { try await Task.sleep(nanoseconds: 300_000_000) }
      do {
        let delay = try await nodeDelay("Route")
        if delay > 0 { return delay }
      } catch { failure = error }
    }
    throw failure
  }

  func delays(_ group: String, timeout: Int = 5000) async throws -> [String: Int] {
    let result = try await request("/group/\(group)/delay?timeout=\(timeout)&url=\(Routes.probe)")
    return result.compactMapValues { $0 as? Int }.filter { $0.value > 0 }
  }
  func reload(_ routes: Routes, selection: String, port: Int) async throws {
    guard alive else { throw Failure("内核已退出") }
    let config = try routes.config(selection, port: port, controller: controller, secret: secret)
    try Routing.install(in: storage, required: config.providers)
    _ = try await request(
      "/configs?force=true", body: ["payload": String(decoding: config.data, as: UTF8.self)])
    sharing = routes.sharing
    _ = try identity(port)
    try await verifyRules(config.providers)
    try await choose(selection)
    guard try await request("/proxies/Route")["now"] as? String == selection,
      try await request("/configs")["mixed-port"] as? Int == port, alive
    else { throw Failure("线路配置未生效") }
  }
  private func verifyRules(_ required: Set<String>) async throws {
    guard !required.isEmpty else { return }
    // HTTP providers can finish loading their local cache after the API starts listening.
    for attempt in 0..<42 {
      let counts = try await ruleCounts()
      if required.allSatisfy({ counts[$0, default: 0] > 0 }) { return }
      try await readinessPause(attempt)
    }
    throw Failure("分流规则未加载，请检查规则文件")
  }

  private func ruleCounts() async throws -> [String: Int] {
    let providers = try await request("/providers/rules")["providers"] as? [String: Object] ?? [:]
    return providers.compactMapValues { $0["ruleCount"] as? Int }
  }

  func snapshot() async throws -> Snapshot {
    Snapshot(try await request("/proxies")["proxies"] as? [String: Object] ?? [:])
  }
}
