import Foundation
import ServiceManagement

enum Login {
  static var enabled: Bool { SMAppService.mainApp.status == .enabled }
  static func set(_ value: Bool) async throws {
    guard Bundle.main.bundleURL.pathExtension == "app" else { throw Failure("登录自启需要使用应用包") }
    if value {
      if SMAppService.mainApp.status != .requiresApproval { try SMAppService.mainApp.register() }
      if !enabled { throw Failure("请在系统设置的登录项中允许 Tern") }
    } else {
      try await SMAppService.mainApp.unregister()
    }
  }
}
