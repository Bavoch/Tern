import CryptoKit
import Foundation
import Security

let bundled = Bundle.main.bundleIdentifier == "app.tern.mac"
let root =
  bundled
  ? Bundle.main.bundleURL.appendingPathComponent("Contents/Resources")
  : URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
#if DEBUG
private let swiftBuildFolder = ".build/debug"
#else
private let swiftBuildFolder = ".build/release"
#endif
let bin =
  bundled
  ? Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS")
  : (Bundle.main.bundleURL.pathExtension == "xctest"
    ? Bundle.main.bundleURL.deletingLastPathComponent()
    : root.appendingPathComponent(swiftBuildFolder))
let coreBinary = (bundled ? bin : root).appendingPathComponent("mihomo")
let guardBinary = bin.appendingPathComponent("TernGuard")
let storage = URL.applicationSupportDirectory.appendingPathComponent("Tern")
struct Source: Codable, Identifiable {
  var id = UUID()
  var name = ""
  var address = ""
  var hours = 24
  var updated = Date.distantPast
  var data = Data()

  var rules: [String]?
  var prefix: [String]?
  var network: ConnectionProfile?
  var unsupported: Bool?
  var usage: SubscriptionUsage?

  func updatedLabel(at now: Date) -> String {
    guard updated > .distantPast else { return "" }
    let dt = max(0, Int(now.timeIntervalSince(updated)))
    switch dt {
    case 0..<60: return "刚刚更新"
    case 60..<3600: return "\(dt / 60) 分钟前更新"
    case 3600..<86_400: return "\(dt / 3600) 小时前更新"
    default: return "\(dt / 86_400) 天前更新"
    }
  }

  func metaLabel(nodes: Int, failed: Bool, at now: Date) -> String {
    var parts = ["\(nodes) 个节点"]
    if failed {
      parts.append("更新失败")
    } else {
      let elapsed = updatedLabel(at: now)
      if !elapsed.isEmpty { parts.append(elapsed) }
    }
    if hours > 0 { parts.append("每 \(hours) 小时") }
    return parts.joined(separator: " · ")
  }

  func fetch() throws -> Source {
    guard let url = URL(string: address), url.scheme == "https", url.host != nil, !name.isEmpty
    else { throw Failure("请填写名称和 HTTPS 地址") }
    let p = Process()
    let input = Pipe()
    let output = Pipe()
    p.executableURL = try Self.python()
    p.arguments = ["-B", "-E", "-s", root.appendingPathComponent("import.py").path, "--mac"]
    p.standardInput = input
    p.standardOutput = output
    p.standardError = FileHandle.nullDevice
    try p.run()
    try input.fileHandleForWriting.write(contentsOf: Data(address.utf8))
    try input.fileHandleForWriting.close()
    let bytes = output.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    switch p.terminationStatus {
    case 0: break
    case 3: throw Failure("下载失败，请检查网络和订阅地址")
    case 4: throw Failure("请使用含 proxies 的 Clash YAML 订阅")
    default: throw Failure("请安装 Python 3 和 PyYAML")
    }
    var next = self
    guard let payload = try JSONSerialization.jsonObject(with: bytes) as? Object,
      let nodes = payload["nodes"] as? [Object]
    else { throw Failure("订阅格式不正确") }
    next.rules = payload["rules"] as? [String]
    next.unsupported = payload["unsupported"] as? Bool
    next.data = try JSONSerialization.data(withJSONObject: nodes)
    next.updated = Date()
    let sampled = (payload["sampled"] as? Double).map(Date.init(timeIntervalSince1970:))
    next.usage = SubscriptionUsage(fields: payload["usage"] as? [String: Int64] ?? [:],
      names: nodes.compactMap { $0["name"] as? String }, sampled: sampled ?? next.updated)
    return next
  }

  static func python() throws -> URL {
    let system = ["/opt/homebrew/bin/python3", "/usr/local/bin/python3", "/usr/bin/python3"]
    let paths = bundled ? system : [root.appendingPathComponent(".venv/bin/python3").path] + system
    for path in paths where FileManager.default.isExecutableFile(atPath: path) {
      let check = Process()
      check.executableURL = URL(fileURLWithPath: path)
      check.arguments = ["-B", "-I", "-c",
        "import sys; sys.path.insert(0,sys.argv[1]); import yaml; assert yaml.safe_load('ok: true')['ok']",
        root.path]
      check.standardError = FileHandle.nullDevice
      check.standardOutput = FileHandle.nullDevice
      guard (try? check.run()) != nil else { continue }
      check.waitUntilExit()
      if check.terminationStatus == 0 { return URL(fileURLWithPath: path) }
    }
    throw Failure("未找到可用的 Python 3 和 PyYAML，请按 README 准备订阅依赖")
  }
}

enum Vault {
  static let file = storage.appendingPathComponent("subscriptions.dat")
  static func key(create: Bool) throws -> SymmetricKey {
    var query: Object = [
      kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "app.tern.mac",
      kSecAttrAccount as String: "subscriptions",
    ]
    var item: CFTypeRef?
    let status = SecItemCopyMatching(
      query.merging([kSecReturnData as String: true]) { $1 } as CFDictionary, &item)
    if status == errSecSuccess, let bytes = item as? Data { return SymmetricKey(data: bytes) }
    if status == errSecItemNotFound && create {
      let key = SymmetricKey(size: .bits256)
      query[kSecValueData as String] = key.withUnsafeBytes { Data($0) }
      if SecItemAdd(query as CFDictionary, nil) == errSecSuccess { return key }
    }
    throw Failure("无法读取订阅密钥，请检查钥匙串权限")
  }
  static func read() throws -> [Source] {
    guard FileManager.default.fileExists(atPath: file.path) else { return [] }
    let box = try AES.GCM.SealedBox(combined: Data(contentsOf: file))
    return try JSONDecoder().decode(
      [Source].self, from: AES.GCM.open(box, using: key(create: false))).map { source in
        var source = source
        if source.usage == nil { source.usage = source.cachedUsage }
        return source
      }
  }
  static func save(_ sources: [Source]) throws {
    let box = try AES.GCM.seal(
      JSONEncoder().encode(sources),
      using: key(create: !FileManager.default.fileExists(atPath: file.path)))
    try box.combined!.write(to: file, options: .atomic)
  }
}
