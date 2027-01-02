import Foundation

struct Snapshot {
  let selection: String?
  var actual: String?
  var delays = [String: Int]()
  init(_ nodes: [String: Object]) {
    selection = nodes["Route"]?["now"] as? String
    var current = "Route"
    var visited = Set<String>()
    while let next = nodes[current]?["now"] as? String, visited.insert(current).inserted {
      current = next
    }
    if let node = nodes[current], !visited.contains(current),
      current != "Route", current != "Auto", node["all"] as? [String] == nil
    {
      actual = current
    }
    for (name, row) in nodes {
      if row["alive"] as? Bool == false {
        delays[name] = 0
      } else if let ms = (row["history"] as? [Object])?.last?["delay"] as? Int {
        delays[name] = max(0, ms)
      }
    }
  }
}

extension Source {
  func due(at now: Date, retry: Date?) -> Bool {
    guard let next = nextUpdate(retry: retry) else { return false }
    return now >= next
  }
  func nextUpdate(retry: Date?) -> Date? {
    guard [6, 12, 24].contains(hours), !address.isEmpty else { return nil }
    return max(updated.addingTimeInterval(Double(hours * 3600)), retry ?? .distantPast)
  }
  func prepare(
    in sources: [Source], refresh: Bool, fetch: (Source) throws -> Source = { try $0.fetch() }
  ) throws -> Source {
    var item = self
    item.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
    item.address = address.trimmingCharacters(in: .whitespacesAndNewlines)
    let previous = sources.first { $0.id == id }
    if item.address.isEmpty { item.address = previous?.address ?? "" }
    guard !item.name.isEmpty, !item.address.isEmpty else { throw Failure("请填写名称和 HTTPS 地址") }
    guard
      !sources.contains(where: {
        $0.id != id && ($0.name == item.name || $0.address == item.address)
      })
    else { throw Failure("订阅名称或地址已存在") }
    if let previous, previous.address != item.address {
      item.prefix = nil
      item.network = nil
    }
    if !refresh, let previous, previous.address == item.address {
      item.data = previous.data
      item.network = previous.network
      item.usage = previous.usage
      item.updated = previous.updated
      return item
    }
    return try fetch(item)
  }
}

enum Change {
  static func removing(_ id: UUID, from sources: [Source], online: Bool) throws -> [Source] {
    let remaining = sources.filter { $0.id != id }
    guard !online || !remaining.isEmpty else {
      throw Failure("请先断开连接，再删除最后一条订阅")
    }
    return remaining
  }

  struct LostRollback: Error {}
  static func commit(
    apply: () async throws -> Void, save: () throws -> Void, rollback: () async throws -> Void
  ) async throws {
    do {
      try await apply()
      try save()
    } catch {
      do { try await rollback() } catch { throw LostRollback() }
      throw error
    }
  }
}
