import BridgeKit
import Foundation
import PortCheck
import SystemConfiguration

// Each connection owns its child. No paths, commands, environment or YAML cross XPC.
final class Session: NSObject, TunnelControl {
  static let queue = DispatchQueue(label: Contract.service)
  static weak var owner: Session?
  weak var connection: NSXPCConnection?
  private var child: Process?
  private var folder: URL?
  private var closed = false
  private var route: String?
  private func interface() -> String? {
    let task = Process()
    let output = Pipe()
    task.executableURL = URL(fileURLWithPath: "/sbin/route")
    task.arguments = ["-n", "get", "1.1.1.1"]
    task.environment = [:]
    task.standardOutput = output
    task.standardError = FileHandle.nullDevice
    do { try task.run() } catch { return nil }
    let text = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    task.waitUntilExit()
    return text.split(separator: "\n").first(where: { $0.contains("interface:") })?.split(
      separator: " "
    ).last.map(String.init)
  }
  private func launch(_ port: Int) throws {
    let config = try Contract.config(port)
    let pinned = Bundle.main.executableURL!.deletingLastPathComponent().deletingLastPathComponent()
      .appendingPathComponent("Resources/bridge.gz")
    let bytes = try Contract.unpack(pinned)
    let dir = URL(fileURLWithPath: "/private/var/run/tern-" + UUID().uuidString)
    guard mkdir(dir.path, 0o700) == 0 else { throw CocoaError(.fileWriteNoPermission) }
    folder = dir
    let binary = dir.appendingPathComponent("tern-tun")
    try bytes.write(to: binary, options: .withoutOverwriting)
    guard chmod(binary.path, 0o500) == 0 else { throw CocoaError(.fileWriteNoPermission) }
    let yaml = dir.appendingPathComponent("config.yaml")
    try config.write(to: yaml, options: .withoutOverwriting)
    let p = Process()
    p.executableURL = binary
    p.currentDirectoryURL = dir
    p.environment = ["HOME": dir.path, "TMPDIR": dir.path, "PATH": "/usr/bin:/bin:/usr/sbin:/sbin"]
    p.arguments = ["-d", dir.path, "-f", yaml.path]
    p.standardInput = FileHandle.nullDevice
    p.standardOutput = FileHandle.nullDevice
    p.standardError = FileHandle.nullDevice
    let before = interface()
    try p.run()
    child = p
    for _ in 0..<30 where p.isRunning {
      Thread.sleep(forTimeInterval: 0.2)
      if let next = interface(), next.hasPrefix("utun"), next != before {
        route = next
        return
      }
    }
    throw CocoaError(.fileReadUnknown)
  }
  private var healthy: () -> Bool = { false }
  func start(_ port: Int, pid: Int32, supervisor: Int32, reply: @escaping (Bool) -> Void) {
    Self.queue.async {
      guard let app = self.connection?.processIdentifier else {
        reply(false)
        return
      }
      self.healthy = {
        tern_child(supervisor, app) && tern_child(pid, supervisor)
          && tern_ready(pid, Int32(clamping: port), 0)
      }
      guard !self.closed, Self.owner == nil, self.healthy() else {
        reply(false)
        return
      }
      Self.owner = self
      do {
        try self.launch(port)
        reply(true)
        self.watch()
      } catch {
        self.cleanup()
        reply(false)
      }
    }
  }
  private func watch(retrying: Bool = false) {
    Self.queue.asyncAfter(deadline: .now() + (retrying ? 0.15 : 2)) {
      guard !self.closed else { return }
      guard self.child?.isRunning == true, self.route == self.interface(),
        self.connection != nil
      else {
        self.cleanup()
        self.connection?.invalidate()
        return
      }
      // A live reload briefly closes both sockets while changing the bind address.
      if !self.healthy() {
        if !retrying {
          self.watch(retrying: true)
          return
        }
        self.cleanup()
        self.connection?.invalidate()
        return
      }
      self.watch()
    }
  }
  private func cleanup() {
    closed = true
    if let child, child.isRunning {
      child.terminate()
      for _ in 0..<40 where child.isRunning { Thread.sleep(forTimeInterval: 0.1) }
      if child.isRunning { kill(child.processIdentifier, SIGKILL) }
      child.waitUntilExit()
    }
    child = nil
    if let folder {
      try? FileManager.default.removeItem(at: folder)
      self.folder = nil
    }
    if Self.owner === self { Self.owner = nil }
  }
  func stop(_ reply: @escaping (Bool) -> Void) {
    Self.queue.async {
      self.cleanup()
      reply(true)
    }
  }
}
final class Listener: NSObject, NSXPCListenerDelegate {
  func listener(_ listener: NSXPCListener, shouldAcceptNewConnection client: NSXPCConnection)
    -> Bool
  {
    var uid: uid_t = 0
    guard SCDynamicStoreCopyConsoleUser(nil, &uid, nil) != nil, uid != 0,
      uid == client.effectiveUserIdentifier,
      let requirement = Contract.requirement("app.tern.mac")
    else { return false }
    client.setCodeSigningRequirement(requirement)
    let session = Session()
    session.connection = client
    client.exportedInterface = NSXPCInterface(with: TunnelControl.self)
    client.exportedObject = session
    client.invalidationHandler = { session.stop { _ in } }
    client.interruptionHandler = { session.stop { _ in } }
    client.resume()
    return true
  }
}
guard geteuid() == 0, Contract.requirement(Contract.service) != nil else { exit(1) }
umask(0o077)
let delegate = Listener()
let listener = NSXPCListener(machServiceName: Contract.service)
listener.delegate = delegate
listener.resume()
let termination = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
signal(SIGTERM, SIG_IGN)
termination.setEventHandler {
  Session.queue.async {
    guard let owner = Session.owner else { exit(0) }
    owner.stop { _ in exit(0) }
  }
}
termination.resume()
dispatchMain()
