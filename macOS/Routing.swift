import Foundation

enum Routing: String, CaseIterable {
  case subscription = "订阅优先"
  case smart = "国内直连"
  case global = "全部代理"

  static let providers: [String: Object] = Dictionary(
    uniqueKeysWithValues: ["geosite-private", "geosite-cn", "geosite-geolocation-!cn", "geoip-cn"]
      .map { name in
        let path = name.replacingOccurrences(of: "geosite-", with: "geosite/")
          .replacingOccurrences(of: "geoip-", with: "geoip/")
        return (
          name,
          [
            "type": "http", "format": "mrs", "interval": 86400,
            "url":
              "https://testingcf.jsdelivr.net/gh/MetaCubeX/meta-rules-dat@meta/geo/\(path).mrs",
            "behavior": name.hasPrefix("geoip") ? "ipcidr" : "domain",
            "path": "./\(name).mrs",
          ]
        )
      })

  static func requiredProviders(for rules: [String]) -> Set<String> {
    var required = Set<String>()
    for rule in rules where rule.contains("RULE-SET") {
      // Compound rules may contain nested providers. Keep all if the syntax is ambiguous.
      let parts = rule.split(separator: ",", maxSplits: 2)
      guard parts.count == 3, parts[0] == "RULE-SET", providers[String(parts[1])] != nil
      else { return Set(providers.keys) }
      required.insert(String(parts[1]))
    }
    return required
  }

  static func install(
    in directory: URL, resources: URL = root, required: Set<String> = Set(providers.keys)
  ) throws {
    for name in required {
      let file = directory.appendingPathComponent("\(name).mrs")
      // Keep Mihomo's refreshed copy across restarts.
      if !FileManager.default.fileExists(atPath: file.path) {
        let data = try Data(contentsOf: resources.appendingPathComponent("assets/rules/\(name).mrs"))
        try data.write(to: file, options: .atomic)
      }
    }
  }
}

extension Routes {
  func source(for selection: String, fallbackToFirst: Bool = true) -> Source? {
    let id = owners[selection] ?? UUID(uuidString: selection)
    return sources.first { $0.id == id } ?? (fallbackToFirst ? sources.first : nil)
  }

  func policy(_ selection: String) -> [String] {
    if routing == .global { return ["MATCH,Route"] }
    if routing == .subscription, let source = source(for: selection),
      let rules = source.rules, !rules.isEmpty
    {
      let full = (source.prefix ?? []) + rules
      return full.last?.hasPrefix("MATCH,") == true ? full : full + ["MATCH,Route"]
    }
    return [
      "RULE-SET,geosite-private,DIRECT,no-resolve", "RULE-SET,geosite-cn,DIRECT,no-resolve",
      "RULE-SET,geosite-geolocation-!cn,Route,no-resolve", "RULE-SET,geoip-cn,DIRECT",
      "MATCH,Route",
    ]
  }
}
