import CryptoKit
import Foundation
import Security
import zlib

@objc public protocol TunnelControl {
  func start(_ port: Int, pid: Int32, supervisor: Int32, reply: @escaping (Bool) -> Void)
  func stop(_ reply: @escaping (Bool) -> Void)
}
public enum Contract {
  public static let service = "app.tern.mac.bridge"
  public static func requirement(_ identifier: String) -> String? {
    var code: SecCode?
    var staticCode: SecStaticCode?
    var info: CFDictionary?
    guard SecCodeCopySelf([], &code) == 0, let code,
      SecCodeCopyStaticCode(code, [], &staticCode) == 0, let staticCode,
      SecCodeCopySigningInformation(
        staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == 0,
      let team = (info as NSDictionary?)?[kSecCodeInfoTeamIdentifier] as? String,
      team.range(of: "^[A-Z0-9]{10}$", options: .regularExpression) != nil
    else { return nil }
    return
      "anchor apple generic and identifier \"\(identifier)\" and certificate leaf[subject.OU] = \"\(team)\""
  }
  static let pinnedDigest = "059cdc6ea7b10b4fdbf61be6541160a833a095f53ba1618aec3363a8c37c0f05"
  public static func trusted(_ data: Data) -> Bool {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() == pinnedDigest
  }
  public static func unpack(_ file: URL) throws -> Data {
    let fd = open(file.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
    guard fd >= 0 else { throw CocoaError(.fileReadUnknown) }
    var info = stat()
    guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size <= 32 * 1024 * 1024,
      let stream = gzdopen(fd, "rb")
    else {
      close(fd)
      throw CocoaError(.fileReadCorruptFile)
    }
    defer { gzclose(stream) }
    var bytes = Data(count: 64 * 1024 * 1024)
    let count = bytes.withUnsafeMutableBytes { gzread(stream, $0.baseAddress, UInt32($0.count)) }
    guard count > 0 else { throw CocoaError(.fileReadCorruptFile) }
    bytes.count = Int(count)
    guard trusted(bytes) else { throw CocoaError(.fileReadCorruptFile) }
    return bytes
  }
  public static func config(_ port: Int) throws -> Data {
    guard port == 7890 || (17891...17922).contains(port) else {
      throw CocoaError(.fileReadInvalidFileName)
    }
    let obj: [String: Any] = [
      "mode": "rule", "ipv6": true, "find-process-mode": "always", "log-level": "warning",
      "tun": [
        "enable": true, "stack": "mixed", "mtu": 1500, "auto-route": true,
        "auto-detect-interface": true, "strict-route": true,
        "dns-hijack": ["any:53", "tcp://any:53"],
        "route-exclude-address": [
          "127.0.0.0/8", "10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16", "169.254.0.0/16",
          "224.0.0.0/4", "::1/128", "fc00::/7", "fe80::/10", "ff00::/8",
        ],
      ] as [String: Any],
      "dns": [
        "enable": true, "ipv6": true, "enhanced-mode": "redir-host",
        "nameserver": ["https://223.5.5.5/dns-query", "https://1.1.1.1/dns-query"],
      ] as [String: Any],
      "proxies": [
        ["name": "Local", "type": "socks5", "server": "127.0.0.1", "port": port, "udp": true]
          as [String: Any]
      ],
      "rules": [
        "PROCESS-NAME,mihomo,DIRECT", "DOMAIN-SUFFIX,localhost,DIRECT",
        "DOMAIN-SUFFIX,local,DIRECT", "MATCH,Local",
      ],
    ]
    return try JSONSerialization.data(withJSONObject: obj, options: .withoutEscapingSlashes)
  }
}
