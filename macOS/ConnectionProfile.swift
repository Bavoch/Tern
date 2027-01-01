import Foundation
import Network

struct ConnectionProfile: Codable, Equatable {
  var ipv6 = true
  var concurrent: Bool?
  var unified: Bool?
  var resolvers: [String] = []
}

extension Routes {
  func network(for selection: String) -> ConnectionProfile {
    if selection == "Auto", sources.count > 1 {
      let first = sources[0].network
      if !sources.dropFirst().allSatisfy({ $0.network == first }) { return ConnectionProfile() }
    }
    return source(for: selection)?.network ?? ConnectionProfile()
  }

  func requiresReload(from old: String, to new: String) -> Bool {
    policy(old) != policy(new) || network(for: old) != network(for: new)
  }

  // DNS is global in Mihomo. Restrict each source to exact node names, even during
  // background URL tests. Conflicting subscriptions fall back to the system resolver.
  func nodeDNS(ipv6: Bool) -> Object? {
    guard sources.contains(where: { $0.network?.resolvers.isEmpty == false }) else { return nil }
    let resolvers = sources.reduce(into: [UUID: [String]]()) {
      $0[$1.id] = $1.network?.resolvers ?? []
    }
    var policy = [String: [String]]()
    for proxy in proxies {
      guard let name = proxy["name"] as? String, let owner = owners[name],
        let server = proxy["server"] as? String,
        let host = Self.nodeHost(server)
      else { continue }
      let servers = resolvers[owner] ?? []
      if let previous = policy[host], previous != servers {
        policy[host] = []
      } else {
        policy[host] = servers
      }
    }
    policy = policy.filter { !$0.value.isEmpty }
    guard !policy.isEmpty else { return nil }
    return [
      "enable": true, "enhanced-mode": "redir-host", "ipv6": ipv6,
      "default-nameserver": ["system"], "nameserver": ["system"],
      "proxy-server-nameserver": ["system"], "proxy-server-nameserver-policy": policy,
    ]
  }

  private static func nodeHost(_ server: String) -> String? {
    let host = (server.hasSuffix(".") ? String(server.dropLast()) : server).lowercased()
    for suffix in ["localhost", "local", "home.arpa", "internal", "lan"] {
      if host == suffix || host.hasSuffix("." + suffix) { return nil }
    }
    guard host.utf8.count <= 253, host.contains("."), IPv4Address(host) == nil,
      host.split(separator: ".", omittingEmptySubsequences: false).allSatisfy({ label in
        (1...63).contains(label.utf8.count) && label.first != "-" && label.last != "-"
          && label.utf8.allSatisfy { (97...122).contains($0) || (48...57).contains($0) || $0 == 45 }
      })
    else { return nil }
    return host
  }
}
