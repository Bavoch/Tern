import SwiftUI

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
