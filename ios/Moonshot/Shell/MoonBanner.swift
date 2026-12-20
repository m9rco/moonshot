import SwiftUI

/// Compact rendering of the folded brand mark for the workbench and task center.
struct MoonBanner: View {
  let title: String
  let detail: String
  let label: String
  let icon: String
  let action: () -> Void
  @Environment(\.dynamicTypeSize) private var typeSize

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      Text(title).font(.title2.bold()).accessibilityAddTraits(.isHeader)
      Text(detail).font(.subheadline).foregroundStyle(Color(white: 0.91))
      Button(action: action) {
        Label(label, systemImage: icon)
          .font(.subheadline.bold())
          .padding(.horizontal, 16)
          .frame(minHeight: 44)
          .foregroundStyle(Color(red: 0.07, green: 0.12, blue: 0.27))
          .background(.white, in: Capsule())
      }
      .accessibilityIdentifier("workbench.primary")
      .buttonStyle(.plain)
      .padding(.top, 10)
    }
    .fixedSize(horizontal: false, vertical: true)
    .foregroundStyle(.white)
    .padding(.horizontal, 22)
    .padding(.vertical, 16)
    .padding(.trailing, typeSize.isAccessibilitySize ? 0 : 92)
    .frame(maxWidth: .infinity, minHeight: 154, alignment: .leading)
    .background(alignment: .trailing) {
      if !typeSize.isAccessibilitySize {
        FoldedMark()
          .frame(width: 111, height: 86)
          .padding(.trailing, 14)
          .accessibilityHidden(true)
      }
    }
    .background(Color(red: 0.04, green: 0.06, blue: 0.14))
    .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
  }
}

private struct FoldedMark: View {
  var body: some View {
    Canvas { context, size in
      context.scaleBy(x: size.width / 244, y: size.height / 175)
      func facet(_ points: [(CGFloat, CGFloat)], _ color: Color) {
        var face = Path()
        for (index, point) in points.enumerated() {
          let target = CGPoint(x: point.0, y: point.1)
          if index == 0 { face.move(to: target) } else { face.addLine(to: target) }
        }
        face.closeSubpath()
        context.fill(face, with: .color(color))
      }
      let berry = Color(red: 0.58, green: 0.006, blue: 0.15)
      facet([(166,51), (200,31), (244,175), (196,175)], berry)
      facet([(53,64), (100,64), (136,143), (103,175)], berry)
      facet([(74,120), (114,152), (103,175)], Color(red: 1, green: 0.95, blue: 0.83))
      facet([(0,175), (53,64), (100,64), (50,175)], Color(red: 0.99, green: 0.29, blue: 0.21))
      facet([(103,175), (166,51), (238,0), (157,175)], Color(red: 1, green: 0.26, blue: 0.015))
    }
  }
}
