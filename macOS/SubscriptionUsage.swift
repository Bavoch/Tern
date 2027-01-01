import Foundation
import SwiftUI

struct SubscriptionUsage: Codable {
  let used: Double?
  let total: Double?
  let remaining: String?
  let sampled: Date
  let reset: Date?
  let cycle: String?

  init?(fields: [String: Int64], names: [String], sampled: Date) {
    self.sampled = sampled
    if let up = fields["upload"], let down = fields["download"], up >= 0, down >= 0 {
      used = Double(up) + Double(down)
    } else {
      used = nil
    }
    total = fields["total"].flatMap { $0 > 0 ? Double($0) : nil }
    func match(_ pattern: String) -> String? {
      for name in names {
        if let range = name.range(of: pattern, options: .regularExpression) {
          return String(name[range])
        }
      }
      return nil
    }
    remaining = match(#"^剩余流量[：:\s]+[0-9]+(?:\.[0-9]+)?\s*[KMGTPE]?i?B"#)?
      .replacingOccurrences(of: #"^剩余流量[：:\s]+"#, with: "", options: .regularExpression)
    cycle = match(#"每(?:月\s*(?:[12][0-9]|3[01]|[1-9])\s*[日号]|周[一二三四五六日天]|天|\s*\d+\s*天)(?=\s*重置)"#)
    if let timestamp = fields["reset"], (1_000_000_000...4_102_444_800).contains(timestamp) {
      reset = Date(timeIntervalSince1970: Double(timestamp))
    } else if let text = match(#"^距离下次(?:流量)?重置(?:剩余)?[：:\s]*[0-9]{1,4}\s*天"#),
      let days = Int(text.filter(\.isNumber))
    {
      reset = Calendar.current.date(byAdding: .day, value: days, to: sampled)
    } else {
      reset = nil
    }
    if used == nil && remaining == nil && reset == nil && cycle == nil { return nil }
  }

  var fraction: Double? {
    guard let used, let total else { return nil }
    return min(1, used / total)
  }

  var amount: String? {
    func size(_ bytes: Double) -> String {
      ByteCountFormatter.string(
        fromByteCount: Int64(min(bytes, Double(Int64.max).nextDown)),
        countStyle: .binary)
    }
    if let used { return "已用 " + size(used) + (total.map { " / " + size($0) } ?? "") }
    return remaining.map { "剩余 " + $0 }
  }

  func resetLabel(at now: Date) -> String? {
    guard let reset else { return cycle.map { $0 + "重置" } }
    let calendar = Calendar.current
    let days =
      calendar.dateComponents(
        [.day], from: calendar.startOfDay(for: now),
        to: calendar.startOfDay(for: reset)
      ).day ?? 0
    if days < 0 { return "请刷新订阅" }
    let countdown = days == 0 ? "今天重置" : "\(days) 天后重置"
    return cycle.map { $0 + " · " + countdown } ?? countdown
  }
}

extension Source {
  var cachedUsage: SubscriptionUsage? {
    guard let nodes = try? JSONSerialization.jsonObject(with: data) as? [Object] else { return nil }
    return SubscriptionUsage(
      fields: [:], names: nodes.compactMap { $0["name"] as? String }, sampled: updated)
  }
}

struct UsageBarStyle: ProgressViewStyle {
  static let height: CGFloat = 12

  private struct Stripes: Shape {
    func path(in rect: CGRect) -> Path {
      var path = Path()
      let pitch = rect.height
      guard pitch > 0 else { return path }
      for x in stride(from: rect.minX - pitch, to: rect.maxX, by: pitch) {
        path.move(to: CGPoint(x: x, y: rect.maxY))
        path.addLine(to: CGPoint(x: x + pitch, y: rect.minY))
        path.addLine(to: CGPoint(x: x + 1.5 * pitch, y: rect.minY))
        path.addLine(to: CGPoint(x: x + 0.5 * pitch, y: rect.maxY))
        path.closeSubpath()
      }
      return path
    }
  }

  func makeBody(configuration: Configuration) -> some View {
    GeometryReader { bounds in
      let fraction = configuration.fractionCompleted ?? 0
      Capsule().fill(Color.primary.opacity(0.10))
        .overlay(alignment: .leading) {
          if fraction > 0 {
            Color.accentColor.overlay(Stripes().fill(.white.opacity(0.28)))
              .frame(width: bounds.size.width * fraction)
              .clipShape(Capsule())
          }
        }.clipShape(Capsule())
    }.frame(height: Self.height)
  }
}

struct UsageSummary: View {
  let usage: SubscriptionUsage

  var body: some View {
    TimelineView(.periodic(from: .now, by: 60)) { context in
      VStack(alignment: .leading, spacing: PanelLayout.gap) {
        let reset = usage.resetLabel(at: context.date)
        ViewThatFits(in: .horizontal) {
          HStack {
            if let amount = usage.amount { Text(amount).foregroundStyle(.primary).fixedSize() }
            Spacer(minLength: 4)
            if let reset { Text(reset).foregroundStyle(.secondary).fixedSize() }
          }.fixedSize(horizontal: false, vertical: true)
          VStack(alignment: .leading) {
            if let amount = usage.amount { Text(amount) }
            if let reset { Text(reset).foregroundStyle(.secondary) }
          }
        }
        if let fraction = usage.fraction {
          ProgressView(value: fraction).progressViewStyle(UsageBarStyle())
            .accessibilityLabel("流量用量")
        }
      }.font(.callout).monospacedDigit()
    }
  }
}
