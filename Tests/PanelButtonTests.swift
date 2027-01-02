import SwiftUI
import XCTest

@testable import Tern

final class PanelButtonTests: XCTestCase {
  @MainActor func testFeedbackAndDisabledStates() throws {
    _ = NSApplication.shared
    let model = Model()
    model.delay = ["香港 01": 86]
    func examples(_ phase: PanelButtonPhase, disabled: Bool = false) -> some View {
      VStack(spacing: PanelLayout.gap) {
        Button {} label: { Image(systemName: "gearshape").font(PanelLayout.actionIcon) }
          .panelIconButton("设置")
        Panel(m: model).row("香港 01", "香港 01")
        Button("退出") {}.buttonStyle(PanelButtonStyle(.text))
        Button("删除", role: .destructive) {}.buttonStyle(PanelButtonStyle(.text))
        Button("保存") {}.buttonStyle(PanelButtonStyle(.primary))
      }
      .frame(width: 150)
      .padding(PanelLayout.inset)
      .environment(\.panelButtonPhase, phase)
      .disabled(disabled)
    }
    for dark in [true, false] {
      func render<V: View>(_ view: V) throws -> NSBitmapImageRep {
        let host = NSHostingView(rootView: view.background(Color(nsColor: .windowBackgroundColor)))
        host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        host.setFrameSize(host.fittingSize)
        host.layoutSubtreeIfNeeded()
        let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        return rep
      }
      let normal = try render(examples(.idle))
      let hover = try render(examples(.hover))
      let press = try render(examples(.pressed))
      let disabled = try render(examples(.idle, disabled: true))
      let blocked = try render(examples(.hover, disabled: true))
      let x = normal.pixelsWide / 2
      for y in [18, 54, 90, 126, 162] {
        let line = Int(CGFloat(y) * CGFloat(normal.pixelsHigh) / normal.size.height)
        XCTAssertNotEqual(normal.colorAt(x: x, y: line), hover.colorAt(x: x, y: line))
        XCTAssertNotEqual(hover.colorAt(x: x, y: line), press.colorAt(x: x, y: line))
        XCTAssertEqual(disabled.colorAt(x: x, y: line), blocked.colorAt(x: x, y: line))
      }
      for image in [hover, press, disabled, blocked] { XCTAssertEqual(image.size, normal.size) }
      if let dir = ProcessInfo.processInfo.environment["TERN_PREVIEW"] {
        let chart = HStack(spacing: 0) {
          VStack { Text("默认"); examples(.idle) }
          VStack { Text("悬停"); examples(.hover) }
          VStack { Text("按下"); examples(.pressed) }
          VStack { Text("禁用"); examples(.hover, disabled: true) }
        }.padding(.top, PanelLayout.inset)
        let url = URL(fileURLWithPath: dir).appendingPathComponent(dark ? "buttons.png" : "buttons-light.png")
        try render(chart).representation(using: .png, properties: [:])?.write(to: url)
      }
    }
  }
}

extension PanelButtonTests {
  @MainActor func testNodeSelectionContrast() throws {
    _ = NSApplication.shared
    let model = Model()
    model.delay = ["a": 340, "Auto": 401, "b": 561]
    for dark in [true, false] {
      let chart = VStack(spacing: PanelLayout.gap) {
        Panel(m: model).row("a", "新加坡1|高速下载|移动优化")
        Panel(m: model).row("Auto", "美国洛杉矶-hy2")
        Panel(m: model).row("b", "香港 02 HKT").environment(\.panelButtonPhase, .hover)
      }.frame(width: PanelLayout.width - 4 * PanelLayout.inset)
        .padding(PanelLayout.inset)
        .background(Color(nsColor: .windowBackgroundColor))
      let host = NSHostingView(rootView: chart)
      host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
      host.setFrameSize(host.fittingSize)
      host.layoutSubtreeIfNeeded()
      let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
      host.cacheDisplay(in: host.bounds, to: rep)
      let x = rep.pixelsWide * 2 / 3
      let y = rep.pixelsHigh / 2
      let step = Int((PanelLayout.row + PanelLayout.gap) * CGFloat(rep.pixelsHigh) / rep.size.height)
      for line in [y - step, y, y + step] {
        let pixel = try XCTUnwrap(rep.colorAt(x: x, y: line)?.usingColorSpace(.sRGB))
        let blue = pixel.blueComponent - pixel.redComponent
        if line == y { XCTAssertGreaterThan(blue, 0.10) }
        else { XCTAssertLessThan(blue, 0.05) }
      }
      if let dir = ProcessInfo.processInfo.environment["TERN_PREVIEW"] {
        let url = URL(fileURLWithPath: dir).appendingPathComponent(dark ? "dark.png" : "light.png")
        try rep.representation(using: .png, properties: [:])?.write(to: url)
      }
    }
  }
}
