#if DEBUG
import SwiftUI

@MainActor protocol PanelFactory: AnyObject {
  static func make(_ model: Model, close: @escaping () -> Void) -> AnyView
}

enum PanelCompiler {
  private static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
  private static let sources = root.appendingPathComponent("macOS")
  private static let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  static func cleanUp() { try? FileManager.default.removeItem(at: dir) }
  private static let inputs = ["Panel.swift", "PanelButtonStyle.swift", "PanelUsage.swift"]

  private static func snapshot() throws -> [Data] {
    try inputs.map { try Data(contentsOf: sources.appendingPathComponent($0)) }
  }

  private static func log(_ message: String) {
    FileHandle.standardOutput.write(Data((message + "\n").utf8))
  }

  // Compile against the same module as the running host even when another build replaces .build/debug.
  private static func prepare(_ dir: URL) throws {
    let debug = root.appendingPathComponent(".build/debug")
    for file in ["Modules", "PortCheck.build/module.modulemap"] {
      try FileManager.default.copyItem(at: debug.appendingPathComponent(file),
        to: dir.appendingPathComponent(URL(fileURLWithPath: file).lastPathComponent))
    }
  }

  private static func build(_ files: [Data], in dir: URL, name: String) throws -> URL {
    let output = dir.appendingPathComponent(name + ".dylib")
    for (file, bytes) in zip(inputs, files) {
      try (Data("@testable import Tern\n".utf8) + bytes).write(to: dir.appendingPathComponent(file))
    }
    try """
      import SwiftUI
      @testable import Tern
      final class Factory: NSObject, PanelFactory {
        static func make(_ model: Model, close: @escaping () -> Void) -> AnyView {
          AnyView(Panel(m: model, close: close))
        }
      }
      """.write(to: dir.appendingPathComponent("Factory.swift"), atomically: true, encoding: .utf8)
    let compiler = Process()
    compiler.currentDirectoryURL = dir
    compiler.executableURL = URL(fileURLWithPath: "/usr/bin/swiftc")
    compiler.arguments = ["-emit-library", "-module-name", name, "-I", "Modules", "-I", ".",
      "-Xlinker", "-undefined", "-Xlinker", "dynamic_lookup", "-o", output.path,
      "Factory.swift"] + inputs
    try compiler.run()
    compiler.waitUntilExit()
    guard compiler.terminationStatus == 0 else { throw Failure("面板编译失败，继续使用上次界面") }
    return output
  }

  static func watch(apply: @escaping @MainActor (PanelFactory.Type) async -> Void) async {
    do {
      try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
      defer { cleanUp() }
      try prepare(dir)
      var last = try snapshot()
      log("[pandago] native-source-watch")
      while !Task.isCancelled {
        try await Task.sleep(for: .milliseconds(400))
        guard let files = try? snapshot(), files != last else { continue }
        try await Task.sleep(for: .milliseconds(200))
        guard (try? snapshot()) == files else { continue }
        last = files
        do {
          let name = "TernPanel" + UUID().uuidString.replacingOccurrences(of: "-", with: "")
          log("Building for debugging... Tern panel")
          let file = try build(files, in: dir, name: name)
          defer { try? FileManager.default.removeItem(at: file) }
          guard !Task.isCancelled, (try? snapshot()) == files else { continue }
          // SwiftUI may retain view metadata after replacement. Never unload a registered Swift image.
          guard dlopen(file.path, RTLD_NOW | RTLD_LOCAL) != nil else {
            throw Failure(dlerror().map { String(cString: $0) } ?? "无法加载面板")
          }
          guard let factory = NSClassFromString(name + ".Factory") as? PanelFactory.Type else {
            throw Failure("无法识别面板入口")
          }
          await apply(factory)
          log("Build complete! Tern panel " + name)
        } catch { log("error: " + error.localizedDescription) }
      }
    } catch is CancellationError {} catch { log("error: " + error.localizedDescription) }
  }
}
#endif
