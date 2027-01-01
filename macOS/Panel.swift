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

private enum PanelTint {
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
    .buttonStyle(PanelButtonStyle(.icon))
    .accessibilityLabel(title)
    .accessibilityValue(refreshing ? "正在刷新" : "")
    .disabled(refreshing)
  }
}

struct NodeStatus: View {
  let delay: Int?
  let testing: Bool

  var color: Color {
    guard let delay else { return .secondary }
    return delay > 0 ? .green : .red
  }

  var body: some View {
    HStack(spacing: PanelLayout.gap) {
      if let delay {
        NodeLatency(milliseconds: delay)
      } else {
        Text(testing ? "测速中" : "未测").font(.callout).foregroundStyle(.secondary)
      }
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
      .font(.callout).monospacedDigit().foregroundStyle(.secondary).fixedSize()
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
        Button(action: select) {
          HStack(spacing: PanelLayout.gap) {
            NodePin().fill(.secondary, style: FillStyle(eoFill: true))
              .frame(width: PanelLayout.pin, height: PanelLayout.pin)
              .frame(width: PanelLayout.icon, height: PanelLayout.icon, alignment: .bottom)
              .accessibilityHidden(true)
            HStack(spacing: PanelLayout.gap) {
              Text(name).font(PanelLayout.rowTitle).lineLimit(1).truncationMode(.middle)
              Image(systemName: "chevron.right").font(.callout.weight(.semibold))
                .foregroundStyle(.secondary).accessibilityHidden(true)
            }
            .frame(height: PanelLayout.row)
            .background { PanelButtonFill().padding(.horizontal, -PanelLayout.gap) }
          }
          .frame(maxWidth: .infinity, minHeight: PanelLayout.row, alignment: .leading)
          .contentShape(Rectangle())
        }.buttonStyle(PanelButtonStyle(.inline))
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
    case .waiting: return ("采样中…", "")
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

struct Panel: View {
  @ObservedObject var m: Model
  var close: () -> Void = {}
  @State private var reading = TrafficReading.waiting
  @State private var confirm = false
  private func setting(_ title: String, isOn: Binding<Bool>) -> some View {
    Toggle(isOn: isOn) {
      Text(title).frame(maxWidth: .infinity, alignment: .leading)
    }.toggleStyle(.switch)
  }

  var body: some View {
    surface(reading: reading)
      .task(id: m.screen == .home ? m.port : nil) {
        reading = .waiting
        guard m.screen == .home, let port = m.port else { return }
        await m.watchTraffic(port: port) { reading = $0.map(TrafficReading.sample) ?? .retrying }
      }
      .onAppear { m.visible = true }
      .onDisappear { m.visible = false; reading = .waiting }
  }

  func surface(reading: TrafficReading) -> some View {
    Group {
      if m.screen == .home { home(reading: reading) } else { detail }
    }
    .frame(width: PanelLayout.width)
    .background(Color(nsColor: .windowBackgroundColor).opacity(0.8))
    .disabled(!m.busy.isEmpty)
  }

  private var detail: some View {
    VStack(alignment: .leading, spacing: PanelLayout.gap) {
      HStack {
        Button {
          m.screen = m.screen == .edit ? .sources : m.screen == .sources ? .settings : .home
          m.error = ""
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
            m.busy == "sharing" ? "切换中…" : "局域网共享",
            isOn: Binding(
              get: { m.routes.sharing },
              set: { value in m.run("sharing") { try await m.configure(sharing: value) } }
            )
          )
          if m.routes.sharing {
            if let port = m.port, let address = SystemProxy.localAddress {
              Text("\(address):\(String(port))").monospacedDigit().textSelection(.enabled)
            }
            Text("局域网设备可免密使用代理，仅在可信网络开启。").font(.caption).foregroundStyle(.secondary)
          }
          setting(
            m.busy == "mode" ? "切换中…" : "增强模式",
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
          Label("设置", systemImage: "gearshape").labelStyle(.iconOnly)
            .font(PanelLayout.actionIcon).frame(width: PanelLayout.row, height: PanelLayout.row)
            .contentShape(Rectangle())
        }.buttonStyle(PanelButtonStyle(.icon))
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
  var add: some View {
    Button {
      m.draft = Source()
      m.screen = .edit
    } label: {
      Label("添加订阅", systemImage: "plus").frame(maxWidth: .infinity)
    }.buttonStyle(PanelButtonStyle(.primary))
  }
  var subscriptions: some View {
    Group {
      if !m.sources.isEmpty {
        ScrollView {
          VStack(spacing: PanelLayout.gap) {
            ForEach(m.sources) { source in
              PanelCard {
                HStack(spacing: PanelLayout.inset) {
                  Button {
                    m.draft = source
                    m.draft.address = ""
                    m.screen = .edit
                  } label: {
                    HStack {
                      VStack(alignment: .leading) {
                        Text(source.name).lineLimit(1)
                        Text(source.updated, style: .relative).font(.caption).foregroundStyle(
                          .secondary)
                      }
                      Spacer()
                      Text("\(m.routes.lists[source.id.uuidString]?.count ?? 0) 个节点")
                        .foregroundStyle(
                          .secondary)
                    }.contentShape(Rectangle())
                  }.buttonStyle(PanelButtonStyle(.row))
                  RefreshButton(title: "刷新订阅", refreshing: m.busy == source.id.uuidString) {
                    m.run(source.id.uuidString) { try await m.update(source) }
                  }
                }
                if let usage = source.usage { UsageSummary(usage: usage) }
              }
            }
          }
        }.frame(maxHeight: 264).fixedSize(horizontal: false, vertical: true)
      }
      add
      if Source.vergeAvailable {
        Button(m.busy == "verge" ? "导入中…" : "从 Clash Verge 导入当前订阅") {
          m.run("verge", m.importVerge)
        }.buttonStyle(PanelButtonStyle(.text)).frame(maxWidth: .infinity)
      }
    }
  }
  var editor: some View {
    Group {
      PanelCard {
        TextField("名称", text: $m.draft.name)
        SecureField(editing ? "新地址（留空不变）" : "订阅地址（https://）", text: $m.draft.address)
        Picker("自动更新", selection: $m.draft.hours) {
          Text("关闭").tag(0)
          ForEach([6, 12, 24], id: \.self) { Text("\($0) 小时").tag($0) }
        }
      }
      HStack {
        if editing {
          Button(m.busy == "delete" ? "删除中…" : "删除", role: .destructive) { confirm = true }
            .buttonStyle(PanelButtonStyle(.text))
            .confirmationDialog("删除这条订阅？", isPresented: $confirm) {
              Button("删除订阅", role: .destructive) {
                m.run("delete") { try await m.update(m.draft, remove: true) }
              }
            }
        }
        Spacer()
        Button(m.busy == "save" ? "保存中…" : "保存") { m.run("save") { try await m.update(m.draft) } }
          .buttonStyle(PanelButtonStyle(.primary))
          .keyboardShortcut(.defaultAction).disabled(
            m.draft.name.isEmpty || (!editing && m.draft.address.isEmpty))
      }
    }.controlSize(.large)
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
    Button {
      m.select(key)
    } label: {
      HStack(spacing: PanelLayout.gap) {
        ZStack {
          if m.busy == "select:" + key {
            ProgressView().controlSize(.small)
          } else if key == m.selection {
            Image(systemName: "checkmark").foregroundStyle(Color.accentColor).accessibilityHidden(true)
          }
        }.frame(width: PanelLayout.row / 2)
        Text(name).lineLimit(1).truncationMode(.middle)
        Spacer(minLength: 0)
        NodeStatus(delay: m.nodeDelay(key), testing: (m.busy == "test" || m.panelProbe != nil) && key != m.group)
      }.frame(height: PanelLayout.row).contentShape(Rectangle())
    }.buttonStyle(PanelButtonStyle(.row))
      .accessibilityAddTraits(key == m.selection ? .isSelected : [])
  }
}
