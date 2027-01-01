import CryptoKit
import SwiftUI

@MainActor final class Model: ObservableObject {
  enum Screen { case home, settings, nodes, sources, edit }
  @Published var screen = Screen.home {
    didSet { if screen != oldValue { restartPanelDelay() } }
  }
  @Published var sources = [Source]() {
    didSet { idleWait?.cancel() }
  }
  @Published var draft = Source()
  @Published var routes = try! Routes([])
  @Published var group = "Auto" {
    didSet { if screen == .nodes && group != oldValue { restartPanelDelay() } }
  }
  @Published var selection = "Auto" {
    didSet {
      UserDefaults.standard.set(Self.token(selection), forKey: "selectedRoute")
    }
  }

  private static func token(_ key: String) -> Data {
    Data(SHA256.hash(data: Data(key.utf8)))
  }
  @Published var delay = [String: Int]()
  @Published var actual: String?
  @Published var port: Int? {
    didSet { idleWait?.cancel() }
  }
  @Published var busy = ""
  @Published var error = ""
  @Published var recovery = SystemProxy.recoveryState() == .required
  @Published var enhanced = UserDefaults.standard.bool(forKey: "enhanced")
  @Published var tunnel = false
  @Published var login = false
  var visible = false {
    didSet {
      idleWait?.cancel()
      if visible { refreshPanelDelay() } else { panelProbe?.cancel() }
    }
  }
  @Published private(set) var panelProbe: Task<Void, Never>?
  private var retry = [UUID: Date]()
  private let core: Core
  init(core: Core = Core()) { self.core = core }

  private let bridge = Bridge()
  private var poll = Date.distantPast
  private var probe: Task<Void, Never>?
  private var nextProbe = Date.distantPast

  func nodeDelay(_ key: String) -> Int? {
    delay[key == selection ? (actual ?? key) : key]
  }

  var currentDelay: Int? { nodeDelay(selection) }

  var currentUsage: SubscriptionUsage? {
    // The default routing policy may use the first source, but its quota belongs only to that source.
    let key = online ? (actual ?? selection) : selection
    return routes.source(for: key, fallbackToFirst: routes.sources.count == 1)?.usage
  }

  private var locked = true
  var online: Bool { port != nil }
  func watchTraffic(port: Int, receive: @MainActor (TrafficRate?) -> Void) async {
    while !Task.isCancelled && self.port == port {
      try? await core.traffic(port: port) { rate in
        if !Task.isCancelled && self.port == port { receive(rate) }
      }
      guard !Task.isCancelled else { return }
      receive(nil)
      try? await Task.sleep(for: .seconds(2))
    }
  }

  var title: String {
    if selection == "Auto" { return "自动优选" }
    if let source = sources.first(where: { $0.id.uuidString == selection }) {
      return "自动优选 · " + source.name
    }
    return selection
  }
  func loadSources() {
    guard locked else { return }
    do {
      sources = try Vault.read()
      routes = try Routes(sources)
      routes.routing =
        UserDefaults.standard.string(forKey: "routing").flatMap(Routing.init) ?? .subscription
      routes.sharing = !enhanced && UserDefaults.standard.bool(forKey: "sharing")
      if let token = UserDefaults.standard.data(forKey: "selectedRoute"),
        let key = (Array(routes.lists.keys) + Array(routes.owners.keys)).first(where: {
          Self.token($0) == token
        })
      {
        selection = key
      }
      locked = false
    } catch { self.error = error.localizedDescription }
  }
  private var authorization: ProxyAuthorization?

  func startup(importing: Bool, connecting: Bool, waitForPort: Bool) async -> String {
    busy = "proxy"
    defer { busy = "" }
    loadSources()
    guard !locked else { return "无法读取订阅，请检查钥匙串权限" }
    do {
      if waitForPort {
        let access = try ProxyAuthorization()
        try await Task.detached { try access.preflight() }.value
        authorization = access
      }
      if recovery && connecting {
        try await Task.detached {
          try SystemProxy.set(nil, automatic: true)
        }.value
        recovery = SystemProxy.recoveryState() == .required
      }
      if importing { try await importVerge() }
      if waitForPort {
        guard !sources.isEmpty, !enhanced else { throw Failure("请先选择普通模式订阅") }
        FileHandle.standardOutput.write(Data("READY\n".utf8))
        for _ in 0..<900 {
          if mixedPortAvailable(7890) { break }
          try await Task.sleep(nanoseconds: 200_000_000)
        }
        guard mixedPortAvailable(7890) else { throw Failure("7890 仍在使用") }
      }
      if connecting { try await connect() }
      return "节点 \(routes.lists[selection]?.count ?? routes.proxies.count)，规则 \(routes.policy(selection).count)，端口 \(port ?? 0)"
    } catch {
      return (error as? Failure)?.errorDescription ?? "启动操作失败"
    }
  }

  func run(_ label: String, _ work: @escaping () async throws -> Void) {
    guard busy.isEmpty else { return }
    busy = label
    error = ""
    // Wait for the temporary core to release its lease before reusing it for a connection.
    let pending = panelProbe
    pending?.cancel()
    Task {
      await pending?.value
      defer {
        busy = ""
        recovery = !online && SystemProxy.recoveryState() == .required
        refreshPanelDelay()
      }
      do { try await work() } catch { self.error = error.localizedDescription }
    }
  }
  private func apply(_ next: Routes, selection target: String, save: () throws -> Void = {})
    async throws
  {
    if let port {
      do {
        try await Change.commit(
          apply: { try await self.core.reload(next, selection: target, port: port) },
          save: save,
          rollback: {
            try await self.core.reload(self.routes, selection: self.selection, port: port)
          })
      } catch is Change.LostRollback {
        try await disconnect()
        throw Failure("无法恢复线路，已断开")
      } catch {
        clearProbe()
        throw error
      }
    } else {
      try save()
    }
    routes = next
    selection = target
    clearProbe()
  }

  func configure(routing: Routing? = nil, sharing: Bool? = nil) async throws {
    var next = routes
    next.routing = routing ?? routes.routing
    next.sharing = sharing ?? routes.sharing
    guard !(next.sharing && enhanced) else { throw Failure("请先关闭增强模式") }
    try await apply(next, selection: selection)
    UserDefaults.standard.set(next.routing.rawValue, forKey: "routing")
    UserDefaults.standard.set(next.sharing, forKey: "sharing")
  }

  func importVerge() async throws {
    var item = try await Task.detached { try Source.fromVerge() }.value
    if let existing = sources.first(where: { $0.address == item.address }) {
      item.id = existing.id
      item.name = existing.name
      item.hours = existing.hours
    }
    try await update(item, imported: true)
  }

  func changeLogin() async throws {
    defer { login = Login.enabled }
    try await Login.set(!login)
  }
  func changeMode() async throws {
    let enable = !enhanced
    guard !(enable && routes.sharing) else { throw Failure("请先关闭局域网共享") }
    if let port, enable != tunnel {
      if enable {
        try await bridge.start(port, identity: core.identity(port))
        do { try await proxy(nil) } catch {
          await bridge.stop()
          throw error
        }
      } else {
        try await proxy(port)
        await bridge.stop()
      }
      tunnel = enable
    }
    enhanced = enable
    UserDefaults.standard.set(enable, forKey: "enhanced")
  }
  @Published var registered = false
  func uninstall() async throws {
    if tunnel { try await disconnect() }
    try await bridge.uninstall()
    registered = Bridge.registered
    enhanced = false
    UserDefaults.standard.set(false, forKey: "enhanced")
  }
  private func proxy(_ port: Int?) async throws {
    if let port { _ = try await core.identity(port) }
    if authorization == nil { authorization = try ProxyAuthorization() }
    var owned: Int?
    if port == nil, let active = self.port, (try? await core.identity(active)) != nil { owned = active }
    try await Task.detached { [authorization, owned] in
      try SystemProxy.set(port, authorization: authorization, owned: owned)
    }.value
    if port == nil { authorization = nil }
  }
  private func startCore(_ purpose: StartPurpose, restoreProfile: Bool = true) async throws -> Int {
    if restoreProfile, Source.vergeAvailable,
      let restored = await Task.detached(operation: { [sources] in
        Source.restoringProfile(in: sources, read: Source.fromVerge)
      }).value
    {
      // Existing nodes, selection and routing remain authoritative during migration.
      sources = restored
      routes.sources = restored
      do { try Vault.save(restored) } catch {
        self.error = "连接参数仅本次生效，未能保存到订阅"
      }
    }
    return try await core.start(routes, selection: selection, purpose: purpose)
  }

  func connect() async throws {
    if online { try await disconnect(); return }
    guard !sources.isEmpty else { throw Failure("请先添加订阅") }
    if try await SystemProxy.needsRestoreBeforeConnecting() { try await disconnect() }
    do {
      let p = try await startCore(.connect)
      if enhanced {
        try await bridge.start(p, identity: core.identity(p))
        tunnel = true
      } else {
        try await proxy(p)
      }
      port = p
      clearProbe()
    } catch {
      await bridge.stop()
      await core.stop()
      if SystemProxy.pending { try await proxy(nil) }
      throw error
    }
  }
  func disconnect() async throws {
    if SystemProxy.pending { try await proxy(nil) }
    await bridge.stop()
    tunnel = false
    await core.stop()
    port = nil
    clearProbe()
    recovery = false
  }
  func update(
    _ source: Source, remove: Bool = false, background: Bool = false, imported: Bool = false
  ) async throws {
    guard !locked else { throw Failure("请解锁钥匙串后重新启动") }
    var next = sources
    if remove {
      next = try Change.removing(source.id, from: sources, online: online)
    } else {
      let refresh = background || screen != .edit
      let item = try await Task.detached { [sources] in
        try source.prepare(in: sources, refresh: refresh, fetch: { imported ? $0 : try $0.fetch() })
      }.value
      if let i = next.firstIndex(where: { $0.id == item.id }) {
        next[i] = item
      } else {
        next.append(item)
      }
    }
    var list = try Routes(next)
    list.routing = routes.routing
    list.sharing = routes.sharing
    let target = imported ? source.id.uuidString : list.retained(selection, from: routes)
    if !next.isEmpty { _ = try await Core().start(list, selection: target, purpose: .validate) }
    try await apply(list, selection: target) { try Vault.save(next) }
    sources = next
    delay = [:]
    if list.lists[group] == nil { group = "Auto" }
    retry[source.id] = nil
    if !background && screen == .edit { screen = .sources }
  }
  private var health = RouteHealth()
  private var review: Task<Void, Never>?
  private var reviewID = UUID()
  private var lastHealthError = ""

  private func monitorRoute(port: Int) {
    guard review == nil, routes.lists[selection] != nil, health.next <= Date() else { return }
    let id = reviewID
    review = Task { [self, routes, selection] in
      defer { if id == reviewID { review = nil } }
      var state = health
      do {
        let target = try await state.review(core: core, routes: routes, group: selection, port: port)
        guard !Task.isCancelled, id == reviewID, busy.isEmpty, self.port == port else { return }
        if let target {
          busy = "select:" + selection
          defer { busy = "" }
          try await core.activateVerified(target, fallback: health.pinned ?? selection)
          actual = target
          nextProbe = .distantPast
        }
        health = state
        if let node = health.pinned, let ms = health.latency {
          delay[node] = ms
          nextProbe = health.next
        }
        if error == lastHealthError { error = "" }
        lastHealthError = ""
      } catch {
        guard !Task.isCancelled, id == reviewID, busy.isEmpty, self.port == port else { return }
        health.rejected = state.rejected
        if state.unreachable >= 2, health.pinned != nil {
          // 整条线路失联且没有已验证替代时，交回原订阅自动组，避免锁死在离线节点。
          busy = "select:" + selection
          defer { busy = "" }
          if (try? await core.choose(selection)) != nil {
            health.pinned = nil
            actual = nil
          }
        }
        health.next = Date().addingTimeInterval(30)
        if self.error.isEmpty || self.error == lastHealthError {
          lastHealthError = error.localizedDescription
          self.error = lastHealthError
        }
      }
    }
  }

  func clearProbe() {
    reviewID = UUID()
    review?.cancel()
    review = nil
    health = RouteHealth()
    if error == lastHealthError { error = "" }
    lastHealthError = ""
    probe?.cancel()
    probe = nil
    nextProbe = .distantPast
    actual = nil
    poll = .distantPast
  }
  var nodeKeys: [String] {
    guard let nodes = routes.lists[group], !nodes.isEmpty else { return [] }
    func rank(_ key: String) -> Int {
      guard let ms = delay[key], ms > 0 else { return .max }
      return ms
    }
    return [group] + nodes.sorted { rank($0) < rank($1) }
  }

  func openNodes() {
    if routes.lists[selection] != nil { group = selection }
    screen = .nodes
  }

  func select(_ key: String) {
    run("select:" + key) { [self] in
      if online {
        if routes.requiresReload(from: selection, to: key) {
          try await apply(routes, selection: key)
        } else {
          try await core.choose(key)
        }
      }
      clearProbe()
      selection = key
      screen = .home
    }
  }
  private var probeError: String?
  private func restartPanelDelay() {
    panelProbe?.cancel()
    refreshPanelDelay()
  }

  private func refreshPanelDelay() {
    guard visible, !recovery, busy.isEmpty, !routes.proxies.isEmpty, panelProbe == nil else { return }
    let missing: [String]
    switch screen {
    case .nodes:
      missing = routes.lists[group, default: []].filter { delay[$0] == nil }
      guard !missing.isEmpty else { return }
    case .home:
      guard !online, nextProbe <= Date() else { return }
      missing = []
    default: return
    }
    panelProbe = Task { [self] in
      defer {
        panelProbe = nil
        // A page or subscription change can arrive while the old core is stopping.
        if Task.isCancelled { refreshPanelDelay() }
      }
      do {
        try Task.checkCancellation()
        if missing.isEmpty { try await testOfflineDelay() }
        else { try await testMissing(missing) }
        if self.error == probeError { self.error = "" }
        probeError = nil
      } catch {
        guard !Task.isCancelled else { return }
        if missing.isEmpty { nextProbe = Date().addingTimeInterval(30) }
        if self.error.isEmpty || self.error == probeError {
          probeError = error.localizedDescription
          self.error = error.localizedDescription
        }
      }
    }
  }

  private func testMissing(_ names: [String]) async throws {
    try await measure(automatic: true) {
      try await withThrowingTaskGroup(of: (String, Int).self) { tasks in
        var remaining = names.makeIterator()
        func schedule(_ name: String) {
          tasks.addTask { [core] in
            try Task.checkCancellation()
            let ms = try await core.nodeDelay(name)
            return (name, ms)
          }
        }
        for _ in 0..<min(6, names.count) {
          if let name = remaining.next() { schedule(name) }
        }
        while let (name, ms) = try await tasks.next() {
          try Task.checkCancellation()
          if delay[name] == nil { delay[name] = ms }
          if let next = remaining.next() { schedule(next) }
        }
      }
    }
  }

  private func measure(automatic: Bool = false, _ operation: () async throws -> Void) async throws {
    probe?.cancel()
    probe = nil
    let temporary = !online
    do {
      if temporary {
        // Opening the panel must not migrate or save subscription profiles.
        _ = try await startCore(.probe, restoreProfile: !automatic)
      }
      try Task.checkCancellation()
      try await operation()
    } catch {
      if temporary { await core.stop() }
      throw error
    }
    if temporary { await core.stop() }
  }

  private func testOfflineDelay() async throws {
    try await measure(automatic: true) {
      let before = try await core.snapshot().actual
      let value = (try? await core.currentDelay()) ?? 0
      try Task.checkCancellation()
      let after = try await core.snapshot().actual
      try Task.checkCancellation()
      guard before == after else { return }
      delay[selection] = value
      nextProbe = Date().addingTimeInterval(30)
    }
  }

  func test() async throws {
    try await measure {
      let result = try await core.delays(group)
      var next = delay
      for name in routes.lists[group, default: []] { next[name] = result[name] ?? 0 }
      if next != delay { delay = next }
    }
  }
  private func refreshRoute() async {
    guard visible, screen == .home || screen == .nodes else { return }
    let revision = poll
    guard revision < Date(), let snapshot = try? await core.snapshot(),
      poll == revision, busy.isEmpty, online else { return }
    poll = Date().addingTimeInterval(screen == .nodes ? 3 : 6)
    if actual != snapshot.actual {
      probe?.cancel()
      probe = nil
      actual = snapshot.actual
      nextProbe = .distantPast
    }
    // A group history can predate the most recent individual measurement.
    mergeDelays(snapshot.delays, preserving: nextProbe > Date() ? actual : nil)
    guard visible, screen == .home, let node = actual, nextProbe <= Date(),
      routes.lists[selection] == nil else { return }
    nextProbe = Date().addingTimeInterval(30)
    probe = Task { [weak self, core] in
      let value = (try? await core.currentDelay()) ?? 0
      // Auto selection can change while Mihomo measures the route.
      guard !Task.isCancelled, let self, self.online, self.actual == node,
        let latest = try? await core.snapshot(), !Task.isCancelled,
        latest.actual == node, self.busy.isEmpty else { return }
      self.delay[node] = value
    }
  }
  func mergeDelays(_ updates: [String: Int], preserving pinned: String?) {
    var next = delay
    for (name, value) in updates where name != pinned && next[name] != value {
      next[name] = value
    }
    if next != delay { delay = next }
  }

  private var idleWait: Task<Void, Never>?

  func monitorInterval(now: Date) -> TimeInterval {
    guard !online, !visible else { return 1 }
    // Recheck scheduled updates after sleep or clock changes, even with the panel closed.
    let next = sources.lazy.compactMap { $0.nextUpdate(retry: self.retry[$0.id]) }.min()
    guard let next else { return 86_400 }
    return min(60, max(1, next.timeIntervalSince(now)))
  }

  private func waitForMonitor() async {
    let interval = monitorInterval(now: Date())
    if interval <= 1 {
      try? await Task.sleep(for: .seconds(1))
      return
    }
    let wait = Task<Void, Never> {
      do { try await Task.sleep(for: .seconds(interval)) } catch {}
    }
    idleWait = wait
    await withTaskCancellationHandler { await wait.value } onCancel: { wait.cancel() }
    idleWait = nil
  }

  func monitor() async {
    recovery = !online && SystemProxy.recoveryState() == .required
    if recovery {
      run("proxy") {
        try await Task.detached {
          for attempt in 0..<8 {
            guard SystemProxy.recoveryState() == .required else { return }
            do { try SystemProxy.set(nil, automatic: true); return }
            catch {
              if attempt == 7 { throw error }
              try await Task.sleep(nanoseconds: 500_000_000)
            }
          }
        }.value
      }
    }
    while !Task.isCancelled {
      await waitForMonitor()
      guard !Task.isCancelled, busy.isEmpty else { continue }
      if let p = port {
        if !(await core.alive), busy.isEmpty {
          port = nil
          recovery = true
          run("proxy") { [self] in
            try await disconnect()
            error = "内核已停止"
          }
        } else if tunnel && !bridge.running, busy.isEmpty {
          run("mode") { [self] in
            await bridge.stop()
            tunnel = false
            do {
              try await proxy(p)
              error = "增强模式中断，已切换为普通模式"
            } catch {
              await core.stop()
              port = nil
              throw Failure("增强模式中断，请重新连接")
            }
          }
        } else {
          if busy.isEmpty, port == p { monitorRoute(port: p) }
          await refreshRoute()
        }
      } else if screen == .home {
        refreshPanelDelay()
      }
      if busy.isEmpty, !recovery, !locked,
        let item = sources.first(where: {
          (screen != .edit || draft.id != $0.id) && $0.due(at: Date(), retry: retry[$0.id])
        })
      {
        retry[item.id] = Date().addingTimeInterval(1800)
        run(item.id.uuidString) { [self] in try await update(item, background: true) }
      }
    }
  }
}
