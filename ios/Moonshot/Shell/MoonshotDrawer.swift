import SwiftUI

/// Insert above the tab view so the scrim also covers its navigation controls.
struct MoonshotDrawer<Content: View>: View {
  let title: String
  let subtitle: String
  let close: () -> Void
  private let content: Content
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.layoutDirection) private var direction
  @GestureState private var drag = Drag()
  @State private var workspaceFrames = DrawerWorkspaceFrames()

  init(title: String, subtitle: String, close: @escaping () -> Void,
       @ViewBuilder content: () -> Content) {
    self.title = title
    self.subtitle = subtitle
    self.close = close
    self.content = content()
  }

  var body: some View {
    Group {
      Color.black.opacity(0.29 * (1 - drag.progress))
        .ignoresSafeArea()
        .onTapGesture(perform: close)
        .accessibilityHidden(true)
        .transition(.opacity)

      GeometryReader { proxy in
        let width = min(380, proxy.size.width * 0.85)
        VStack(spacing: 0) {
          header(compact: proxy.size.height < 320)
          Divider()
          content.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        // The panel moves with the finger, so a button can otherwise still be under it at lift-off.
        .disabled(drag.horizontal == true)
        .frame(width: width)
        .background {
          UnevenRoundedRectangle(bottomTrailingRadius: 24, topTrailingRadius: 24)
            .fill(Color(uiColor: .systemBackground))
            .shadow(color: .black.opacity(0.12), radius: 16)
            .ignoresSafeArea(.container, edges: [.vertical, .leading])
        }
        .contentShape(Rectangle())
        .environment(\.drawerWorkspaceFrames, workspaceFrames)
        .simultaneousGesture(dismissGesture(width: width))
        .offset(x: -sign * width * drag.progress)
        .animation(reduceMotion || drag.progress > 0 ? nil : .snappy(duration: 0.22), value: drag.progress)
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape, close)
      }
      .transition(reduceMotion ? .opacity : .move(edge: .leading))
    }
  }

  private func header(compact: Bool) -> some View {
    HStack(spacing: 8) {
      VStack(alignment: .leading, spacing: 2) {
        Text(title).font(.headline).accessibilityAddTraits(.isHeader)
        if !compact && !subtitle.isEmpty {
          Text(subtitle).font(.caption).foregroundStyle(.secondary)
        }
      }
      .lineLimit(1)
      Spacer(minLength: 0)
      Button(action: close) {
        Image(systemName: "xmark")
          .font(.footnote.weight(.semibold))
          .frame(width: 30, height: 30)
          .background(Color.secondary.opacity(0.12), in: Circle())
          .frame(width: 44, height: 44)
          .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .accessibilityLabel("关闭抽屉")
      .accessibilityIdentifier("drawer.close")
    }
    .padding(.leading, 18)
    .padding(.trailing, 8)
    .padding(.vertical, compact ? 0 : 6)
  }

  private struct Drag {
    var horizontal: Bool?
    var progress: CGFloat = 0
  }

  private var sign: CGFloat { direction == .rightToLeft ? -1 : 1 }

  private func dismissGesture(width: CGFloat) -> some Gesture {
    DragGesture(minimumDistance: 14, coordinateSpace: .global)
      .updating($drag) { value, state, _ in
        // Lock the axis on first movement so a scrolling finger can drift sideways.
        let distance = -sign * value.translation.width
        if state.horizontal == nil {
          state.horizontal = distance > abs(value.translation.height) * 1.2
            && !workspaceFrames.contains(value.startLocation)
        }
        guard state.horizontal == true, width > 0 else { return }
        state.progress = min(1, max(0, distance / width))
      }
      .onEnded { value in
        let distance = -sign * value.translation.width
        guard !workspaceFrames.contains(value.startLocation) else { return }
        guard drag.horizontal ?? (distance > abs(value.translation.height) * 1.2) else { return }
        if distance > width * 0.3 || -sign * value.predictedEndTranslation.width > width * 0.5 {
          close()
        }
      }
  }
}

// List hosts rows separately, so row preferences do not reliably reach the
// panel. Track visible headings without publishing scroll updates to the drawer.
final class DrawerWorkspaceFrames: EnvironmentKey {
  static let defaultValue: DrawerWorkspaceFrames? = nil
  var headings: [String: CGRect] = [:]

  func contains(_ point: CGPoint) -> Bool {
    headings.values.contains { point.y >= $0.minY && point.y <= $0.maxY }
  }
}

extension EnvironmentValues {
  var drawerWorkspaceFrames: DrawerWorkspaceFrames? {
    get { self[DrawerWorkspaceFrames.self] }
    set { self[DrawerWorkspaceFrames.self] = newValue }
  }
}
