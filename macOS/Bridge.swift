import BridgeKit
import Foundation
import ServiceManagement

struct RequestGate {
  private var current: UUID?
  mutating func begin() -> UUID {
    let key = UUID()
    current = key
    return key
  }
  mutating func take(_ id: UUID) -> Bool {
    guard current == id else { return false }
    current = nil
    return true
  }
}
@MainActor final class Bridge {
  private var gate = RequestGate()
  static var daemon: SMAppService { SMAppService.daemon(plistName: Contract.service + ".plist") }
  static var registered: Bool { [.enabled, .requiresApproval].contains(daemon.status) }
  func uninstall() async throws {
    await stop()
    if Self.registered { try await Self.daemon.unregister() }
  }
  private var connection: NSXPCConnection?
  private var waiting: CheckedContinuation<Bool, Never>?
  var running: Bool { connection != nil }
  private func finish(_ channel: NSXPCConnection?, _ ok: Bool) {
    guard let channel, connection === channel else { return }
    waiting?.resume(returning: ok)
    waiting = nil
    if !ok {
      connection = nil
      channel.invalidate()
    }
  }
  private func send(_ channel: NSXPCConnection, port: Int?, identity: (Int32, Int32)? = nil) async
    -> Bool
  {
    await withCheckedContinuation { continuation in
      waiting = continuation
      let id = gate.begin()
      let reply: (Bool) -> Void = { [weak self, weak channel] ok in
        Task { @MainActor in
          guard let self, self.gate.take(id) else { return }
          self.finish(channel, ok)
        }
      }
      guard
        let service = channel.remoteObjectProxyWithErrorHandler({ _ in reply(false) })
          as? TunnelControl
      else {
        reply(false)
        return
      }
      if let port, let identity {
        service.start(port, pid: identity.0, supervisor: identity.1, reply: reply)
      } else {
        service.stop(reply)
      }
      DispatchQueue.main.asyncAfter(deadline: .now() + 12) { reply(false) }
    }
  }
  func start(_ port: Int, identity: (Int32, Int32)) async throws {
    guard let requirement = Contract.requirement(Contract.service),
      Bundle.main.bundleIdentifier == "app.tern.mac"
    else { throw Failure("增强模式需要带签名的 Tern 应用和桥接服务") }
    let daemon = SMAppService.daemon(plistName: Contract.service + ".plist")
    if daemon.status == .notRegistered { try daemon.register() }
    guard daemon.status == .enabled else { throw Failure("请在系统设置的登录项与扩展中允许 Tern 后台服务") }
    let channel = NSXPCConnection(machServiceName: Contract.service, options: .privileged)
    channel.setCodeSigningRequirement(requirement)
    channel.remoteObjectInterface = NSXPCInterface(with: TunnelControl.self)
    channel.invalidationHandler = { [weak self, weak channel] in
      Task { @MainActor in self?.finish(channel, false) }
    }
    channel.interruptionHandler = channel.invalidationHandler
    connection = channel
    channel.resume()
    guard await send(channel, port: port, identity: identity), running else {
      throw Failure("增强模式未就绪，请检查桥接内核和授权")
    }
  }
  func stop() async {
    guard let channel = connection else { return }
    _ = await send(channel, port: nil)
    finish(channel, false)
  }
}
