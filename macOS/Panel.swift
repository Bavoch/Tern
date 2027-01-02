import Combine
import SwiftUI

enum PanelLayout {
  static let width: CGFloat = 360
  static let bar: CGFloat = 48
  static let connection: CGFloat = 52
  static let rates: CGFloat = 70
  static let footer: CGFloat = 40
  static let icon: CGFloat = 20
  static let pin: CGFloat = 18
  static let logo: CGFloat = 22
  static let actionIcon = Font.system(size: 16, weight: .medium)
  static let rowTitle = Font.system(size: 14, weight: .medium)
  static let rateNumber = Font.system(size: 22, weight: .semibold, design: .rounded)
  static let inset: CGFloat = 12
  static let cardRadius: CGFloat = 12
  static let hoverRadius: CGFloat = 8
  static let cardVertical: CGFloat = 10
  static let row: CGFloat = 28
  static let gap: CGFloat = 8
  static let detail: CGFloat = 4
  static let statusDot: CGFloat = 6
}

enum PanelTint {
  static let download = Color(nsColor: .systemMint)
  static let upload = Color(nsColor: .systemBlue)
  static let route = Color(nsColor: .systemBlue)
}

private struct PanelCard<Content: View>: View {
  @Environment(\.colorScheme) private var scheme
  var height: CGFloat? = nil
  var scrolling = false
  @ViewBuilder let content: Content

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: PanelLayout.cardRadius, style: .continuous)
    let padded = VStack(alignment: .leading, spacing: PanelLayout.inset) { content }
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(.horizontal, PanelLayout.inset)
      .padding(.vertical, PanelLayout.cardVertical)
    Group {
      if scrolling {
        ScrollView { padded }.clipShape(shape)
      } else {
        padded
      }
    }
    .frame(height: height)
    .background(Color.primary.opacity(scheme == .dark ? 0.08 : 0.055), in: shape)
  }
}

private struct PanelField<Content: View>: View {
  @Environment(\.colorScheme) private var scheme
  let title: String
  var focused = false
  @ViewBuilder let content: Content

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: PanelLayout.hoverRadius, style: .continuous)
    VStack(alignment: .leading, spacing: PanelLayout.detail) {
      Text(title).font(.body).foregroundStyle(.secondary)
      content
        .textFieldStyle(.plain)
        .font(.body)
        .padding(.horizontal, PanelLayout.gap)
        .frame(height: 32)
        .contentShape(shape)
        .overlay(
          shape.stroke(
            focused ? Color.accentColor : Color.primary.opacity(scheme == .dark ? 0.14 : 0.10),
            lineWidth: focused ? 1.5 : 1
          )
        )
    }
  }
}

private struct RefreshButton: View {
  let title: String
  let refreshing: Bool
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      Image(systemName: "arrow.clockwise")
        .opacity(refreshing ? 0 : 1)
        .overlay {
          if refreshing { ProgressView().controlSize(.small) }
        }
    }
    .panelIconButton(title)
    .accessibilityValue(refreshing ? "正在刷新" : "")
    .disabled(refreshing)
  }
}

struct NodeStatus: View {
  let delay: Int?
  let testing: Bool
  var selected = false

  var color: Color {
    guard let delay else { return .secondary }
    return delay > 0 ? .green : .red
  }

  var body: some View {
    HStack(spacing: PanelLayout.gap) {
      Group {
        if let delay {
          NodeLatency(milliseconds: delay)
        } else {
          Text(testing ? "测速中" : "未测").font(.callout)
        }
      }.foregroundStyle(selected ? Color.primary.opacity(0.85) : Color.secondary)
      Circle().fill(color)
        .frame(width: PanelLayout.statusDot, height: PanelLayout.statusDot)
        .accessibilityHidden(true)
    }.fixedSize()
  }
}

private struct NodeLatency: View {
  let milliseconds: Int

  var body: some View {
    Text(verbatim: milliseconds > 0 ? "\(milliseconds) ms" : "超时")
      .font(.callout).monospacedDigit().fixedSize()
  }
}

private struct NodePin: Shape {
  func path(in rect: CGRect) -> Path {
    var pin = Path()
    pin.move(to: CGPoint(x: 12, y: 23))
    pin.addCurve(to: CGPoint(x: 3, y: 10), control1: CGPoint(x: 10, y: 23), control2: CGPoint(x: 3, y: 14))
    pin.addCurve(to: CGPoint(x: 21, y: 10), control1: CGPoint(x: 3, y: -2), control2: CGPoint(x: 21, y: -2))
    pin.addQuadCurve(to: CGPoint(x: 12, y: 23), control: CGPoint(x: 21, y: 15))
    pin.closeSubpath()
    pin.addEllipse(in: CGRect(x: 8.4, y: 6.4, width: 7.2, height: 7.2))
    let scale = min(rect.width, rect.height) / 24
    return pin.applying(CGAffineTransform(translationX: rect.midX - 12 * scale, y: rect.midY - 12 * scale)
      .scaledBy(x: scale, y: scale))
  }
}

struct ConnectionRow: View {
  let name: String
  @Binding var online: Bool
  var available = true
  var changing = false
  var recover: (() -> Void)? = nil
  let select: () -> Void
  var body: some View {
    PanelCard(height: PanelLayout.connection) {
      HStack(spacing: PanelLayout.inset) {
        HStack(spacing: 0) {
          NodePin().fill(.secondary, style: FillStyle(eoFill: true))
            .frame(width: PanelLayout.pin, height: PanelLayout.pin)
            .frame(width: PanelLayout.icon, height: PanelLayout.icon, alignment: .bottom)
            .accessibilityHidden(true)
          Button(action: select) {
            HStack(spacing: PanelLayout.gap) {
              Text(name).font(PanelLayout.rowTitle).lineLimit(1).truncationMode(.middle)
              Image(systemName: "chevron.right").font(.callout.weight(.semibold))
                .foregroundStyle(.secondary).accessibilityHidden(true)
            }
          }.buttonStyle(PanelButtonStyle(.text))
          Spacer(minLength: 0)
        }
        if let recover {
          Button(changing ? "恢复中…" : "恢复系统代理", action: recover)
            .buttonStyle(PanelButtonStyle(.text)).fixedSize()
        } else {
          if changing { ProgressView().controlSize(.small) }
          Toggle("开启代理", isOn: $online)
            .labelsHidden().toggleStyle(.switch).controlSize(.small).tint(PanelTint.route)
            .fixedSize().disabled(changing || (!online && !available))
        }
      }
    }
  }
}

enum TrafficReading: Equatable {
  case waiting, retrying, sample(TrafficRate)

  static func home(connected: Bool, reading: Self) -> Self {
    connected ? reading : .sample(TrafficRate(up: 0, down: 0))
  }

  func display(_ key: KeyPath<TrafficRate, UInt64>) -> (number: String, unit: String) {
    switch self {
    case .waiting: return TrafficRate.display(0)
    case .retrying: return ("重连中…", "")
    case .sample(let rate): return TrafficRate.display(rate[keyPath: key])
    }
  }
}

struct TrafficCards: View {
  let reading: TrafficReading

  var body: some View {
    HStack(spacing: PanelLayout.gap) {
      card("下载", icon: "arrow.down.circle.fill", color: PanelTint.download, bytes: \.down)
      card("上传", icon: "arrow.up.circle.fill", color: PanelTint.upload, bytes: \.up)
    }
  }

  private func card(_ title: String, icon: String, color: Color, bytes: KeyPath<TrafficRate, UInt64>) -> some View {
    let value = reading.display(bytes)
    return PanelCard(height: PanelLayout.rates) {
      VStack(alignment: .leading, spacing: PanelLayout.detail) {
        HStack(spacing: PanelLayout.detail) {
          Image(systemName: icon).font(PanelLayout.actionIcon)
            .foregroundStyle(color).accessibilityHidden(true)
          Text(title).fontWeight(.medium).foregroundStyle(.secondary)
        }
        HStack(alignment: .firstTextBaseline, spacing: PanelLayout.detail) {
          Text(value.number)
            .font(value.unit.isEmpty ? PanelLayout.rowTitle : PanelLayout.rateNumber)
            .monospacedDigit().lineLimit(1).minimumScaleFactor(0.65)
          Text(value.unit).foregroundStyle(.secondary).fixedSize()
          Spacer(minLength: 0)
        }.frame(height: PanelLayout.row, alignment: .leading)
      }.font(.callout).frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
  }
}

// The popover retains its root panel while the visible view's traffic task is cancelled.
@MainActor final class PanelTraffic: ObservableObject {
  @Published private(set) var reading: TrafficReading = .waiting
  private var lastSample: TrafficRate?
  private var connection: AnyCancellable?

  init(_ model: Model) {
    connection = model.$port.removeDuplicates().dropFirst().sink { [weak self] _ in
      self?.lastSample = nil
      self?.reading = .waiting
    }
  }

  func receive(_ rate: TrafficRate?) {
    if let rate { lastSample = rate }
    reading = rate.map(TrafficReading.sample) ?? .retrying
  }

  func pause() {
    if reading == .retrying { reading = lastSample.map(TrafficReading.sample) ?? .waiting }
  }
}

private struct SubscriptionRow: View {
  @Environment(\.colorScheme) private var scheme
  let name: String
  let subtitle: String
  let failed: Bool
  let refreshing: Bool
  let edit: () -> Void
  let refresh: () -> Void
  @State private var hovering = false

  var body: some View {
    let showRefresh = hovering || refreshing
    let shape = RoundedRectangle(cornerRadius: PanelLayout.cardRadius, style: .continuous)
    HStack(spacing: PanelLayout.gap) {
      Button(action: edit) {
        VStack(alignment: .leading, spacing: 2) {
          Text(name)
            .font(PanelLayout.rowTitle)
            .lineLimit(1)
            .truncationMode(.middle)
          if !subtitle.isEmpty {
            Text(subtitle)
              .font(.caption)
              .foregroundStyle(failed ? Color.red : Color.secondary)
              .lineLimit(1)
              .truncationMode(.tail)
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.leading, PanelLayout.inset)
        .padding(.vertical, PanelLayout.cardVertical)
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .help("编辑订阅")
      RefreshButton(title: "刷新订阅", refreshing: refreshing, action: refresh)
        .opacity(showRefresh ? 1 : 0)
        .allowsHitTesting(showRefresh)
        .padding(.trailing, PanelLayout.inset)
    }
    .background(
      shape.fill(Color.primary.opacity(scheme == .dark ? 0.08 : 0.055))
        .overlay(
          shape.fill(
            Color.primary.opacity(
              hovering ? PanelButtonPhase.hover.opacity(dark: scheme == .dark) : 0
            )
          )
        )
    )
    .onHover { hovering = $0 }
    .onDisappear { hovering = false }
  }
}

private struct InfoTipAnchor: PreferenceKey {
  struct Entry: Equatable {
    let id: String
    let text: String
    let anchor: Anchor<CGRect>
  }
  static let defaultValue: [Entry] = []
  static func reduce(value: inout [Entry], nextValue: () -> [Entry]) {
    value.append(contentsOf: nextValue())
  }
}

private struct InfoTipIcon: View {
  let id: String
  let label: String
  let text: String
  let onHoverChange: (String, Bool) -> Void
  @State private var hovering = false

  var body: some View {
    Image(systemName: "info.circle")
      .font(.system(size: 13))
      .foregroundStyle(hovering ? Color.primary : Color.secondary)
      .frame(width: 18, height: 18)
      .contentShape(Rectangle())
      .anchorPreference(key: InfoTipAnchor.self, value: .bounds) {
        [InfoTipAnchor.Entry(id: id, text: text, anchor: $0)]
      }
      .onHover { inside in
        hovering = inside
        onHoverChange(id, inside)
      }
      .onDisappear {
        hovering = false
        onHoverChange(id, false)
      }
      .accessibilityLabel("\(label)说明")
      .accessibilityValue(text)
  }
}

struct Panel: View {
  @ObservedObject var m: Model
  let close: () -> Void
  @ObservedObject private var traffic: PanelTraffic

  init(m: Model, close: @escaping () -> Void = {}) {
    self.m = m
    self.close = close
    self.traffic = PanelTraffic(m)
  }

  @State private var confirm = false
  @State private var activeTip: String?
  @State private var tipTask: Task<Void, Never>?
  @State private var copiedAddress = false
  @State private var copiedTask: Task<Void, Never>?
  @State private var clickMonitor: Any?
  @FocusState private var focusedField: EditorField?

  private enum EditorField: Hashable { case name, address }
  private func updateTip(_ id: String, active: Bool) {
    tipTask?.cancel()
    tipTask = nil
    if active {
      if activeTip != nil {
        activeTip = id
      } else {
        tipTask = Task { @MainActor in
          do {
            try await Task.sleep(for: .milliseconds(220))
            activeTip = id
          } catch {}
        }
      }
    } else if activeTip == id {
      tipTask = Task { @MainActor in
        do {
          try await Task.sleep(for: .milliseconds(90))
          if activeTip == id { activeTip = nil }
        } catch {}
      }
    }
  }
  private func clearTip() {
    tipTask?.cancel()
    tipTask = nil
    activeTip = nil
  }
  private func copySharingAddress(_ value: String) {
    let pasteboard = NSPasteboard.general
    pasteboard.clearContents()
    pasteboard.setString(value, forType: .string)
    copiedTask?.cancel()
    copiedAddress = true
    copiedTask = Task { @MainActor in
      do {
        try await Task.sleep(for: .milliseconds(1200))
        copiedAddress = false
        copiedTask = nil
      } catch {}
    }
  }
  private func clearCopiedAddress() {
    copiedTask?.cancel()
    copiedTask = nil
    copiedAddress = false
  }
  private func dismissEditorFocus() {
    focusedField = nil
    NSApp.keyWindow?.makeFirstResponder(nil)
  }
  private func isEditableInput(_ view: NSView?) -> Bool {
    var current = view
    while let v = current {
      if v is NSTextView { return true }
      if let field = v as? NSTextField, field.isEditable { return true }
      current = v.superview
    }
    return false
  }
  private func installEditorClickMonitor() {
    removeEditorClickMonitor()
    clickMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { event in
      guard let window = event.window, window === NSApp.keyWindow else { return event }
      let hit = window.contentView?.hitTest(event.locationInWindow)
      if !isEditableInput(hit) {
        dismissEditorFocus()
      }
      return event
    }
  }
  private func removeEditorClickMonitor() {
    if let clickMonitor {
      NSEvent.removeMonitor(clickMonitor)
      self.clickMonitor = nil
    }
  }
  private func setting(
    _ title: String,
    tipId: String? = nil,
    description: String? = nil,
    isOn: Binding<Bool>
  ) -> some View {
    HStack(spacing: PanelLayout.detail) {
      Text(title)
      if let description {
        InfoTipIcon(
          id: tipId ?? title,
          label: title,
          text: description,
          onHoverChange: updateTip
        )
      }
      Spacer(minLength: PanelLayout.gap)
      Toggle(title, isOn: isOn)
        .labelsHidden()
        .toggleStyle(.switch)
    }
  }

  var body: some View {
    // Keep one traffic subscription across page changes, including the return from the node list.
    VStack(spacing: 0) { surface(reading: traffic.reading) }
      .task(id: m.port) {
        guard let port = m.port else { return }
        await m.watchTraffic(port: port) { rate in
          if m.port == port { traffic.receive(rate) }
        }
      }
      .onAppear { m.visible = true }
      .onDisappear { m.visible = false; traffic.pause() }
  }

  func surface(reading: TrafficReading) -> some View {
    Group {
      if m.screen == .home { home(reading: reading) } else { detail }
    }
    .frame(width: PanelLayout.width)
    .background(Color(nsColor: .windowBackgroundColor).opacity(0.8))
    .allowsHitTesting(m.busy.isEmpty)
  }

  private var detail: some View {
    VStack(alignment: .leading, spacing: PanelLayout.gap) {
      HStack {
        Button {
          guard m.busy.isEmpty else { return }
          m.screen = m.screen == .edit ? .sources : m.screen == .sources ? .settings : .home
          m.error = ""
          confirm = false
        } label: {
          Label("返回", systemImage: "chevron.left").labelStyle(.iconOnly)
        }.buttonStyle(PanelButtonStyle(.icon)).keyboardShortcut(.cancelAction)
        Text(
          m.screen == .settings
            ? "设置"
            : m.screen == .nodes
              ? "选择节点" : m.screen == .sources ? "订阅管理" : editing ? "编辑订阅" : "添加订阅"
        ).font(.headline)
        Spacer()
        if m.screen == .nodes {
          RefreshButton(title: "刷新节点延迟", refreshing: m.busy == "test" || m.panelProbe != nil) {
            m.run("test") { try await m.test() }
          }
        } else if m.screen == .sources && !m.sources.isEmpty {
          HStack(spacing: PanelLayout.detail) {
            if m.sources.count > 1 {
              RefreshButton(title: "刷新全部订阅", refreshing: m.busy == "refreshAll") {
                m.run("refreshAll") { try await m.refreshAll() }
              }
            }
            Button {
              openEditor(nil)
            } label: {
              Image(systemName: "plus")
            }
            .panelIconButton("添加订阅")
          }
        }
      }.padding(.horizontal, PanelLayout.detail)
      switch m.screen {
      case .home: EmptyView()
      case .settings:
        PanelCard {
          setting(
            m.busy == "login" ? "正在更新登录项…" : "登录时启动",
            isOn: Binding(get: { m.login }, set: { _ in m.run("login", m.changeLogin) })
          )
          Button {
            guard m.busy.isEmpty else { return }
            m.screen = .sources
          } label: {
            HStack {
              Text("订阅管理")
              Spacer()
              Text("\(m.sources.count)")
              Image(systemName: "chevron.right")
            }.contentShape(Rectangle())
          }.buttonStyle(PanelButtonStyle(.row))
        }
        PanelCard {
          HStack {
            Text(m.busy == "routing" ? "切换中…" : "分流")
            Spacer()
            Picker(
              "分流",
              selection: Binding(
                get: { m.routes.routing },
                set: { value in m.run("routing") { try await m.configure(routing: value) } }
              )
            ) {
              ForEach(Routing.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.labelsHidden()
          }
          if m.routes.routing == .subscription,
            m.routes.source(for: m.selection)?.unsupported == true
          {
            Text("部分规则不兼容，已使用国内直连").font(.caption).foregroundStyle(.secondary)
          }
          setting(
            "局域网共享",
            tipId: "sharing",
            description: "同一局域网的设备可免密使用本机代理。仅在可信网络中开启。",
            isOn: Binding(
              get: { m.routes.sharing },
              set: { value in
                guard m.busy.isEmpty else { return }
                m.run("sharing") { try await m.configure(sharing: value) }
              }
            )
          )
          if m.routes.sharing {
            if let port = m.port, let address = SystemProxy.localAddress {
              let endpoint = "\(address):\(String(port))"
              HStack(spacing: PanelLayout.detail) {
                Text("代理地址")
                InfoTipIcon(
                  id: "sharingAddress",
                  label: "代理地址",
                  text: "在其他设备的 Wi-Fi 或网络代理设置中，填入此 HTTP/SOCKS5 地址和端口即可共享代理。",
                  onHoverChange: updateTip
                )
                Spacer(minLength: PanelLayout.gap)
                Button {
                  copySharingAddress(endpoint)
                } label: {
                  Group {
                    if copiedAddress {
                      HStack(spacing: 4) {
                        Image(systemName: "checkmark").font(.caption2)
                        Text("已复制")
                      }
                    } else {
                      Text(endpoint).monospacedDigit()
                    }
                  }
                  .foregroundStyle(.secondary)
                }
                .buttonStyle(PanelButtonStyle(.text))
                .padding(.trailing, -PanelLayout.gap)
                .help("点击复制")
                .accessibilityLabel(copiedAddress ? "已复制代理地址" : "复制代理地址 \(endpoint)")
                .onDisappear(perform: clearCopiedAddress)
              }
            }
          }
          setting(
            m.busy == "mode" ? "切换中…" : "增强模式",
            tipId: "enhanced",
            description: "通过虚拟网卡，让不遵循系统代理设置的应用和游戏也能使用代理。可与局域网共享同时开启。",
            isOn: Binding(get: { m.enhanced }, set: { _ in m.run("mode", m.changeMode) })
          )
          if m.registered {
            Button(m.busy == "removeBridge" ? "卸载中…" : "卸载增强服务") {
              m.run("removeBridge", m.uninstall)
            }.buttonStyle(PanelButtonStyle(.text))
          }
        }
      case .nodes: nodes
      case .sources: subscriptions
      case .edit: editor
      }
      if !m.error.isEmpty {
        Text(m.error).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
      }
    }.padding(PanelLayout.inset)
      .overlayPreferenceValue(InfoTipAnchor.self) { entries in
        GeometryReader { proxy in
          if let activeTip, let entry = entries.first(where: { $0.id == activeTip }) {
            let rect = proxy[entry.anchor]
            let maxWidth = PanelLayout.width - 2 * PanelLayout.inset
            let shape = RoundedRectangle(cornerRadius: PanelLayout.hoverRadius, style: .continuous)
            Text(entry.text)
              .font(.body)
              .foregroundStyle(.primary)
              .multilineTextAlignment(.leading)
              .fixedSize(horizontal: false, vertical: true)
              .padding(.horizontal, PanelLayout.inset)
              .padding(.vertical, PanelLayout.gap)
              .background(.regularMaterial, in: shape)
              .overlay(shape.stroke(Color.primary.opacity(0.14), lineWidth: 1))
              .shadow(color: .black.opacity(0.18), radius: 8, y: 3)
              .frame(width: maxWidth, height: max(rect.minY - 6, 0), alignment: .bottomLeading)
              .offset(x: PanelLayout.inset, y: 0)
              .allowsHitTesting(false)
              .accessibilityHidden(true)
          }
        }
      }
      .onChange(of: m.screen) { _ in clearTip() }
      .onDisappear(perform: clearTip)
      .onExitCommand {
        if activeTip != nil { clearTip() } else { close() }
      }
  }
  var editing: Bool { m.sources.contains { $0.id == m.draft.id } }
  private func home(reading: TrafficReading) -> some View {
    VStack(spacing: 0) {
      HStack(spacing: PanelLayout.gap) {
        if let image = NSImage(contentsOf: root.appendingPathComponent("assets/title-48.png")) {
          Image(nsImage: image).resizable()
            .frame(width: PanelLayout.logo, height: PanelLayout.logo).accessibilityHidden(true)
        }
        Text("Tern").font(.title2.weight(.semibold))
        Spacer()
        Button {
          m.login = Login.enabled
          m.registered = bundled && Bridge.registered
          m.screen = .settings
        } label: {
          Image(systemName: "gearshape")
            .font(PanelLayout.actionIcon).frame(width: PanelLayout.row, height: PanelLayout.row)
            .contentShape(Rectangle())
        }.panelIconButton("设置")
      }.padding(.leading, PanelLayout.inset).padding(.trailing, PanelLayout.gap)
        .frame(height: PanelLayout.bar)
      VStack(spacing: PanelLayout.gap) {
        ConnectionRow(
          name: m.sources.isEmpty ? "添加订阅" : (m.actual ?? m.title),
          online: Binding(get: { m.online }, set: { _ in m.run("proxy", m.connect) }),
          available: !m.sources.isEmpty, changing: m.busy == "proxy",
          recover: m.recovery ? { m.run("proxy", m.disconnect) } : nil
        ) {
          if m.sources.isEmpty { m.screen = .sources } else { m.openNodes() }
        }
        TrafficCards(reading: .home(connected: m.online, reading: reading))
        if let usage = m.currentUsage {
          PanelCard { UsageSummary(usage: usage) }
        }
      }
      HStack {
        if !m.error.isEmpty {
          Text(m.error).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
        } else if let port = m.port {
          Text(verbatim: port == 7890 ? "127.0.0.1:7890" : "7890 已占用，当前端口 \(port)")
        }
        Spacer()
        Button {
          NSApp.terminate(nil)
        } label: {
          HStack(spacing: PanelLayout.detail) {
            Image(systemName: "rectangle.portrait.and.arrow.right").accessibilityHidden(true)
            Text(m.busy == "quit" ? "正在退出…" : "退出")
          }.frame(height: PanelLayout.row).contentShape(Rectangle())
        }.buttonStyle(PanelButtonStyle(.text)).fixedSize()
      }.padding(.horizontal, PanelLayout.inset).font(.callout).foregroundStyle(.secondary)
        .frame(minHeight: PanelLayout.footer)
    }.padding(.horizontal, PanelLayout.inset)
      .onExitCommand(perform: close)
  }
  private func openEditor(_ source: Source?) {
    m.draft = source ?? Source()
    confirm = false
    m.error = ""
    m.screen = .edit
  }

  var add: some View {
    Button {
      openEditor(nil)
    } label: {
      Label("添加订阅", systemImage: "plus").frame(maxWidth: .infinity)
    }.buttonStyle(PanelButtonStyle(.primary))
  }
  var subscriptions: some View {
    Group {
      if m.sources.isEmpty {
        PanelCard {
          Text("暂无订阅")
            .font(.callout)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(.vertical, PanelLayout.inset)
        }
        add
      } else {
        TimelineView(.periodic(from: .now, by: 60)) { context in
          ScrollView {
            VStack(spacing: PanelLayout.gap) {
              ForEach(m.sources) { source in
                let failed = m.failedSources.contains(source.id)
                let subtitle = failed ? "更新失败" : source.updatedLabel(at: context.date)
                SubscriptionRow(
                  name: source.name,
                  subtitle: subtitle,
                  failed: failed,
                  refreshing: m.busy == source.id.uuidString || m.busy == "refreshAll",
                  edit: { openEditor(source) },
                  refresh: {
                    m.run(source.id.uuidString) {
                      do { try await m.update(source) }
                      catch {
                        m.failedSources.insert(source.id)
                        throw error
                      }
                    }
                  }
                )
              }
            }
          }.frame(maxHeight: 320).fixedSize(horizontal: false, vertical: true)
        }
      }
    }
  }
  var editor: some View {
    let trimmedName = m.draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
    let trimmedAddress = m.draft.address.trimmingCharacters(in: .whitespacesAndNewlines)
    let canSave = !trimmedName.isEmpty && !trimmedAddress.isEmpty
    return Group {
      PanelCard {
        PanelField(title: "名称", focused: focusedField == .name) {
          TextField("例如：主力线路", text: $m.draft.name)
            .focused($focusedField, equals: .name)
        }
        PanelField(title: "订阅地址", focused: focusedField == .address) {
          TextField("https://", text: $m.draft.address)
            .focused($focusedField, equals: .address)
        }
        HStack {
          Text("自动更新")
          Spacer()
          Picker("自动更新", selection: $m.draft.hours) {
            Text("关闭").tag(0)
            ForEach([6, 12, 24], id: \.self) { Text("\($0) 小时").tag($0) }
          }.labelsHidden()
        }
      }
      HStack(spacing: PanelLayout.gap) {
        if editing {
          Button(role: .destructive) {
            if confirm {
              confirm = false
              m.run("delete") { try await m.update(m.draft, remove: true) }
            } else {
              confirm = true
            }
          } label: {
            HStack(spacing: PanelLayout.detail) {
              if m.busy == "delete" {
                ProgressView().controlSize(.small)
              } else if confirm {
                Image(systemName: "checkmark").font(.caption.weight(.semibold))
              }
              Text(m.busy == "delete" ? "删除中…" : confirm ? "再次点击删除" : "删除")
            }
          }
          .buttonStyle(PanelButtonStyle(.text))
          .background(
            confirm
              ? Color.red.opacity(0.14)
              : Color.clear,
            in: RoundedRectangle(cornerRadius: PanelLayout.hoverRadius, style: .continuous)
          )
        }
        Spacer()
        Button {
          confirm = false
          m.run("save") { try await m.update(m.draft) }
        } label: {
          Text("保存")
            .padding(.horizontal, PanelLayout.detail)
        }
        .buttonStyle(PanelButtonStyle(.primary))
        .keyboardShortcut(.defaultAction)
        .disabled(!canSave)
      }
    }
    .onChange(of: m.draft.name) { _ in confirm = false }
    .onChange(of: m.draft.address) { _ in confirm = false }
    .onChange(of: m.draft.hours) { _ in confirm = false }
    .onAppear {
      focusedField = editing ? nil : .name
      installEditorClickMonitor()
    }
    .onDisappear {
      confirm = false
      removeEditorClickMonitor()
    }
  }
  var nodes: some View {
    let names = m.nodeKeys
    return VStack(spacing: PanelLayout.gap) {
      if m.sources.count > 1 {
        PanelCard {
          Picker("订阅", selection: $m.group) {
            Text("全部").tag("Auto")
            ForEach(m.sources) { Text($0.name).tag($0.id.uuidString) }
          }
        }
      }
      if !names.isEmpty {
        let rowsHeight = CGFloat(min(10, names.count)) * (PanelLayout.row + PanelLayout.gap)
          - PanelLayout.gap
        PanelCard(height: rowsHeight + 2 * PanelLayout.cardVertical, scrolling: true) {
          LazyVStack(spacing: PanelLayout.gap) {
            ForEach(names, id: \.self) { row($0, $0 == m.group ? "自动优选" : $0) }
          }
        }
      }
    }
  }
  func row(_ key: String, _ name: String) -> some View {
    let selected = key == m.selection
    return Button {
      m.select(key)
    } label: {
      HStack(spacing: PanelLayout.gap) {
        ZStack {
          if m.busy == "select:" + key {
            ProgressView().controlSize(.small)
          } else if selected {
            Image(systemName: "checkmark").fontWeight(.bold).accessibilityHidden(true)
          }
        }.frame(width: PanelLayout.row / 2)
        Text(name).fontWeight(selected ? .semibold : nil).lineLimit(1).truncationMode(.middle)
        Spacer(minLength: 0)
        NodeStatus(delay: m.nodeDelay(key),
          testing: (m.busy == "test" || m.panelProbe != nil) && key != m.group, selected: selected)
      }.frame(height: PanelLayout.row).contentShape(Rectangle())
    }.buttonStyle(PanelButtonStyle(.row, selected: selected))
      .accessibilityAddTraits(selected ? .isSelected : [])
  }
}
