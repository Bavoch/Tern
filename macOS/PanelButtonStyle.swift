import SwiftUI

enum PanelButtonPhase: Equatable {
  case idle, hover, pressed

  func opacity(dark: Bool) -> Double {
    switch self {
    case .idle: return 0
    case .hover: return dark ? 0.13 : 0.085
    case .pressed: return dark ? 0.21 : 0.15
    }
  }
}

private struct PanelButtonPhaseKey: EnvironmentKey {
  static let defaultValue = PanelButtonPhase.idle
}

extension EnvironmentValues {
  var panelButtonPhase: PanelButtonPhase {
    get { self[PanelButtonPhaseKey.self] }
    set { self[PanelButtonPhaseKey.self] = newValue }
  }
}

struct PanelButtonFill: View {
  @Environment(\.panelButtonPhase) private var phase
  @Environment(\.colorScheme) private var scheme
  var prominent = false
  var destructive = false

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: PanelLayout.hoverRadius, style: .continuous)
    let tint: Color = prominent ? .black : destructive ? .red : .primary
    shape.fill(prominent ? Color.accentColor : .clear)
      .overlay(shape.fill(tint.opacity(phase.opacity(dark: scheme == .dark))))
      .allowsHitTesting(false)
  }
}

struct PanelButtonStyle: ButtonStyle {
  enum Kind: CaseIterable { case icon, row, text, primary, inline }
  let kind: Kind
  init(_ kind: Kind) { self.kind = kind }

  func makeBody(configuration: Configuration) -> some View {
    Face(kind: kind, configuration: configuration)
  }

  private struct Face: View {
    let kind: Kind
    let configuration: Configuration
    @Environment(\.isEnabled) private var enabled
    @Environment(\.panelButtonPhase) private var inherited
    @State private var hovering = false

    private var phase: PanelButtonPhase {
      if !enabled { return .idle }
      if configuration.isPressed { return .pressed }
      return hovering ? .hover : inherited
    }

    var body: some View {
      let destructive = configuration.role == .destructive
      let primary = kind == .primary
      let row = kind == .row
      let inset = kind == .icon || kind == .inline ? 0 : PanelLayout.gap
      configuration.label
        .frame(minWidth: kind == .icon ? PanelLayout.row : nil,
               maxWidth: row ? .infinity : nil, minHeight: PanelLayout.row, alignment: row ? .leading : .center)
        .padding(.horizontal, inset)
        .padding(.vertical, primary ? PanelLayout.detail : 0)
        .foregroundStyle(primary ? Color.white : destructive ? Color.red : Color.primary)
        .background {
          if kind != .inline { PanelButtonFill(prominent: primary, destructive: destructive) }
        }
        .environment(\.panelButtonPhase, phase)
        .contentShape(Rectangle())
        .opacity(enabled ? 1 : 0.48)
        .onHover { hovering = $0 }
        .onDisappear { hovering = false }
        .padding(.horizontal, row ? -inset : 0)
    }
  }
}
