import Foundation
import Security
import SystemConfiguration

typealias Object = [String: Any]
struct Failure: LocalizedError {
  let errorDescription: String?
  init(_ text: String) { errorDescription = text }
}

final class ProxyAuthorization: @unchecked Sendable {
  let ref: AuthorizationRef
  init() throws {
    var auth: AuthorizationRef?
    guard AuthorizationCreate(nil, nil, [], &auth) == 0, let auth else { throw SystemProxy.denied }
    ref = auth
  }
  deinit { AuthorizationFree(ref, []) }
  func preflight() throws {
    guard let prefs = SCPreferencesCreateWithAuthorization(nil, "Tern" as CFString, nil, ref),
      SCPreferencesLock(prefs, true) else { throw SystemProxy.denied }
    SCPreferencesUnlock(prefs)
  }
}

enum SystemProxy {
  static let backup = storage.appendingPathComponent("previous.plist")
  static var pending: Bool { FileManager.default.fileExists(atPath: backup.path) }
  enum Recovery { case none, deferred, required }

  // 备份只说明 Tern 曾接管过代理。其他程序复用端口时保留记录，不进入恢复流程。
  static func recoveryState(
    file: URL = backup, available: (Int32) -> Bool = mixedPortAvailable
  ) -> Recovery {
    guard FileManager.default.fileExists(atPath: file.path) else { return .none }
    guard let record = try? readBackup(file) else { return .required }
    return mayRelease(record.port, owned: nil, available: available) ? .required : .deferred
  }

  static func listening(_ port: Int) -> Bool {
    let fd = socket(AF_INET, SOCK_STREAM, 0)
    guard fd >= 0 else { return false }
    defer { close(fd) }
    var address = sockaddr_in()
    address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    address.sin_family = sa_family_t(AF_INET)
    address.sin_port = UInt16(port).bigEndian
    address.sin_addr.s_addr = inet_addr("127.0.0.1")
    var timeout = timeval(tv_sec: 0, tv_usec: 250_000)
    return withUnsafePointer(to: &address) { ptr in
      ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        connectxWithTimeout(fd, $0, &timeout)
      }
    }
  }

  private static func connectxWithTimeout(_ fd: Int32, _ address: UnsafePointer<sockaddr>,
    _ timeout: inout timeval) -> Bool {
    guard setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size)) == 0
    else { return false }
    return Darwin.connect(fd, address, socklen_t(MemoryLayout<sockaddr_in>.size)) == 0
  }

  static func recordedPort() -> Int? { try? readBackup(backup).port }

  static func canHandoff(file: URL = backup, listening: (Int) -> Bool = SystemProxy.listening) -> Bool {
    guard let record = try? readBackup(file) else { return false }
    return listening(record.port)
  }

  static func needsRestoreBeforeConnecting(
    file: URL = backup, available: (Int32) -> Bool = mixedPortAvailable,
    settings: (String) throws -> Object = { id in
      guard let prefs = SCPreferencesCreate(nil, "Tern" as CFString, nil) else { throw denied }
      return try read(prefs, id)
    },
    sleep: (UInt64) async throws -> Void = { try await Task.sleep(nanoseconds: $0) }
  ) async throws -> Bool {
    guard FileManager.default.fileExists(atPath: file.path) else { return false }
    let record = try readBackup(file)
    // A stopped client can leave closing sockets after it has disabled the system proxy.
    // set(nil) rechecks the settings and ownership under the preferences lock.
    func stillInUse() throws -> Bool {
      let current = try settings(record.id)
      return protocols.contains { key in
        (record.socks || key != "SOCKS") && pointsTo(current, key, port: record.port)
      }
    }
    if try stillInUse(),
      try await !waitForPortRelease(Int32(record.port), available: available, sleep: sleep),
      try stillInUse()
    {
      throw Failure("系统代理仍在使用端口 \(record.port)，请关闭其他代理后重试")
    }
    return true
  }

  private static func pointsTo(_ current: Object, _ prefix: String, port: Int) -> Bool {
    current[prefix + "Enable"] as? Int == 1
      && current[prefix + "Proxy"] as? String == "127.0.0.1"
      && current[prefix + "Port"] as? Int == port
  }

  private static func readBackup(_ file: URL) throws -> (id: String, port: Int, old: Object, socks: Bool) {
    guard let record = try PropertyListSerialization.propertyList(
      from: Data(contentsOf: file), format: nil) as? Object,
      let id = record["id"] as? String, UUID(uuidString: id) != nil,
      let port = record["port"] as? Int, port == 7890 || (17891...17922).contains(port),
      let old = record["old"] as? Object
    else { throw denied }
    return (id, port, old, record["socks"] as? Bool ?? false)
  }

  static let denied = Failure("无法更改系统代理，请检查网络设置和授权")
  static var localAddress: String? {
    guard let store = SCDynamicStoreCreate(nil, "Tern" as CFString, nil, nil),
      let global = SCDynamicStoreCopyValue(store, "State:/Network/Global/IPv4" as CFString)
        as? Object,
      let id = global["PrimaryService"] as? String,
      let service = SCDynamicStoreCopyValue(store, "State:/Network/Service/\(id)/IPv4" as CFString)
        as? Object,
      let addresses = service["Addresses"] as? [String]
    else { return nil }
    return addresses.first
  }

  static let protocols = ["HTTP", "HTTPS", "SOCKS"]
  static func fields(_ port: Int, socks: Bool = true) -> Object {
    var result: Object = ["ProxyAutoConfigEnable": 0, "ProxyAutoDiscoveryEnable": 0]
    for key in protocols where socks || key != "SOCKS" {
      result[key + "Enable"] = 1
      result[key + "Proxy"] = "127.0.0.1"
      result[key + "Port"] = port
    }
    return result
  }
  static func restore(_ current: Object, _ old: Object, port: Int, socks: Bool = true) -> Object {
    var result = current
    let intact = fields(port, socks: socks).allSatisfy { key, value in
      (current[key] as? NSObject)?.isEqual(value) == true
    }
    for prefix in protocols where socks || prefix != "SOCKS" {
      guard pointsTo(current, prefix, port: port) else { continue }
      for suffix in ["Enable", "Proxy", "Port"] {
        let key = prefix + suffix
        result[key] = old[key]
      }
      for key in ["ProxyAutoConfigEnable", "ProxyAutoDiscoveryEnable"] where intact {
        result[key] = old[key]
      }
    }
    return result
  }
  static func canRecover(
    _ current: Object, port: Int, socks: Bool = true, available: (Int32, Int32) -> Bool = free
  )
    -> Bool
  {
    guard port == 7890 || (17891...17922).contains(port),
      fields(port, socks: socks).allSatisfy({ key, value in
        (current[key] as? NSObject)?.isEqual(value) == true
      })
    else { return false }
    return available(Int32(port), SOCK_STREAM) && available(Int32(port), SOCK_DGRAM)
  }
  static func mayRelease(_ port: Int, owned: Int?, available: (Int32) -> Bool = mixedPortAvailable) -> Bool {
    port == owned || available(Int32(port))
  }

  static func set(_ port: Int?, automatic: Bool = false, authorization: ProxyAuthorization? = nil,
    owned: Int? = nil) throws {
    if port == nil && !pending { return }

    let access = try automatic ? nil : (authorization ?? ProxyAuthorization())
    defer { withExtendedLifetime(access) {} }
    let session =
      automatic
      ? SCPreferencesCreate(nil, "Tern" as CFString, nil)
      : SCPreferencesCreateWithAuthorization(nil, "Tern" as CFString, nil, access?.ref)
    guard let prefs = session, SCPreferencesLock(prefs, !automatic)
    else { throw denied }
    defer { SCPreferencesUnlock(prefs) }
    let id: String
    let updated: Object
    if let port {
      guard let store = SCDynamicStoreCreate(nil, "Tern" as CFString, nil, nil),
        let primary = ["IPv4", "IPv6"].compactMap({ family in
          (SCDynamicStoreCopyValue(store, "State:/Network/Global/\(family)" as CFString) as? Object)?[
            "PrimaryService"] as? String
        }).first
      else { throw Failure("请先连接网络") }
      id = primary
      let old = try read(prefs, id)
      guard protocols.allSatisfy({ old[$0 + "User"] == nil }) else { throw Failure("请先关闭带认证的系统代理") }
      // A different client may now serve the endpoint from a stale crash record.
      // Preserve its current settings as the rollback target only after verifying it again.
      if pending {
        let prior = try readBackup(backup)
        guard prior.id == id, prior.port != port, listening(prior.port),
          protocols.contains(where: { pointsTo(old, $0, port: prior.port) })
        else { throw Failure("原代理已变化，请重新连接") }
      }
      let data = try PropertyListSerialization.data(
        fromPropertyList: ["id": id, "old": old, "port": port, "socks": true], format: .binary,
        options: 0)
      try data.write(to: backup, options: .atomic)
      updated = old.merging(fields(port)) { _, new in new }
    } else {
      let record = try readBackup(backup)
      id = record.id
      let (port, old, socks) = (record.port, record.old, record.socks)
      let current = try read(prefs, id)
      updated = restore(current, old, port: port, socks: socks)
      if NSDictionary(dictionary: updated).isEqual(to: current) {
        try FileManager.default.removeItem(at: backup)
        return
      }
      // 本机另一款代理可能已复用相同地址，旧备份不能证明当前端口仍属于 Tern。
      guard mayRelease(port, owned: owned) else {
        throw Failure("端口已由其他程序使用，未更改系统代理")
      }
      if automatic && !canRecover(current, port: port, socks: socks) {
        throw Failure("代理已变化或端口被占用，请检查系统代理")
      }
    }
    guard SCPreferencesPathSetValue(prefs, path(id), updated as CFDictionary),
      SCPreferencesCommitChanges(prefs), SCPreferencesApplyChanges(prefs)
    else { throw denied }
    if port == nil { try FileManager.default.removeItem(at: backup) }
  }
  static func path(_ id: String) -> CFString { "/NetworkServices/\(id)/Proxies" as CFString }
  static func read(_ prefs: SCPreferences, _ id: String) throws -> Object {
    guard SCNetworkServiceCopy(prefs, id as CFString) != nil else { throw denied }
    return SCPreferencesPathGetValue(prefs, path(id)) as? Object ?? [:]
  }
}
