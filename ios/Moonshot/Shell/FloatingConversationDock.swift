import SwiftUI

@MainActor
struct FloatingConversationDock: View {
  let items: [HostTask]
  let restoring: HostTaskID?
  let restore: (HostTask) -> Void
  let remove: (HostTask) -> Void

  @AppStorage("moonshot.float.left") private var onLeft = false
  @AppStorage("moonshot.float.height") private var heightFraction = 0.83
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
  @ScaledMetric(relativeTo: .footnote) private var scale: CGFloat = 1
  @GestureState private var drag: CGSize = .zero
  @State private var showingList = false
  @State private var pendingID: HostTaskID?

  var body: some View {
    if let first = items.first {
      GeometryReader { proxy in
        let size = CGSize(width: (items.count == 1 ? 126 : 76) * min(1.22, max(1, scale)),
                          height: min(56, max(44, 44 * scale)))
        let bounds = travel(in: proxy, size: size)
        capsule(first)
          .frame(width: size.width, height: size.height)
          .background(reduceTransparency ? AnyShapeStyle(Color(uiColor: .secondarySystemBackground))
                      : AnyShapeStyle(.regularMaterial), in: Capsule())
          .overlay { Capsule().strokeBorder(.primary.opacity(0.12), lineWidth: 0.75) }
          .shadow(color: .black.opacity(0.15), radius: 7, y: 3)
          .contentShape(Capsule())
          .gesture(interaction(in: bounds))
          .contextMenu { options(first) }
          .accessibilityElement(children: .ignore)
          .accessibilityAddTraits(.isButton)
          .accessibilityLabel(items.count == 1 ? "恢复会话，\(first.floatingTitle)，\(first.host.name)，\(first.floatingStatus)"
                              : "浮窗中的会话，\(items.count) 个")
          .accessibilityHint(items.count == 1 ? "长按可移出浮窗" : "轻点选择要恢复的会话")
          .accessibilityIdentifier("float.dock")
          .accessibilityAction { activate() }
          .accessibilityActions { options(first) }
          .position(position(in: bounds, offset: drag))
          .animation(reduceMotion || drag != .zero ? nil : .snappy(duration: 0.25), value: drag)
      }
      .sheet(isPresented: $showingList, onDismiss: resumeSelection) {
        picker
      }
    }
  }

  @ViewBuilder
  private func options(_ first: HostTask) -> some View {
    if items.count == 1 {
      Button { remove(first) } label: { Label("移出浮窗", systemImage: "xmark") }
    }
    Button { onLeft.toggle() } label: {
      Label(onLeft ? "移到右侧" : "移到左侧", systemImage: onLeft ? "arrow.right" : "arrow.left")
    }
  }

  private func capsule(_ first: HostTask) -> some View {
    HStack(spacing: 6) {
      if restoring != nil {
        ProgressView().controlSize(.small)
        Text("连接中").font(.caption)
      } else if items.count == 1 {
        floatingIcon(for: first, size: 18)
        VStack(alignment: .leading, spacing: 1) {
          Text(first.floatingTitle).font(.caption.weight(.semibold))
          Text("\(first.host.name) · \(first.session.brand.shortBadge)")
            .font(.caption2).foregroundStyle(.secondary)
        }
        .privacySensitive()
      } else {
        Image(systemName: "bubble.left.and.bubble.right.fill")
          .foregroundStyle(Color(uiColor: .systemIndigo))
        Text(items.count.formatted()).monospacedDigit()
      }
    }
    .font(.footnote.weight(.semibold))
    .foregroundStyle(.primary)
    .lineLimit(1)
    .minimumScaleFactor(0.7)
    .padding(.horizontal, 9)
  }

  // Keep the dock inside the current safe area, including when the keyboard resizes the tab.
  private func travel(in proxy: GeometryProxy, size: CGSize) -> CGRect {
    let safe = proxy.safeAreaInsets
    let inset = size.width / 2 + 12
    let top = safe.top + 54 + size.height / 2
    let bottom = proxy.size.height - safe.bottom - 126 - size.height / 2
    return CGRect(x: safe.leading + inset, y: min(top, max(safe.top + size.height / 2, bottom)),
                  width: max(0, proxy.size.width - safe.leading - safe.trailing - inset * 2),
                  height: max(0, bottom - top))
  }

  private func position(in bounds: CGRect, offset: CGSize) -> CGPoint {
    let x = (onLeft ? bounds.minX : bounds.maxX) + offset.width
    let y = bounds.minY + bounds.height * CGFloat(heightFraction) + offset.height
    return CGPoint(x: max(bounds.minX, min(bounds.maxX, x)), y: max(bounds.minY, min(bounds.maxY, y)))
  }

  private func interaction(in bounds: CGRect) -> some Gesture {
    DragGesture(minimumDistance: 7, coordinateSpace: .global)
      .updating($drag) { value, offset, _ in offset = value.translation }
      .onEnded { value in
        let end = position(in: bounds, offset: value.translation)
        if bounds.width > 0 { onLeft = end.x < bounds.midX }
        if bounds.height > 0 { heightFraction = Double((end.y - bounds.minY) / bounds.height) }
        Haptics.selection()
      }
      .exclusively(before: TapGesture().onEnded { activate() })
  }

  private func activate() {
    guard restoring == nil, let first = items.first else { return }
    Haptics.selection()
    if items.count == 1 { restore(first) }
    else { showingList = true }
  }

  private func resumeSelection() {
    // The sheet and navigation stack must not transition together. Check the current host list again.
    defer { pendingID = nil }
    guard let pendingID, let row = items.first(where: { $0.id == pendingID }) else { return }
    restore(row)
  }

  private var picker: some View {
    NavigationStack {
      List {
        Section {
          ForEach(items) { row in
            HStack(spacing: 6) {
              Button {
                pendingID = row.id
                showingList = false
              } label: {
                HStack(spacing: 10) {
                  floatingIcon(for: row, size: 20)
                    .frame(width: 22, height: 22)
                  VStack(alignment: .leading, spacing: 4) {
                    Text(row.floatingTitle).font(.subheadline.weight(.medium)).lineLimit(2)
                    Text("\(row.host.name) · \(row.session.brand.shortBadge) · \(row.floatingStatus)")
                      .font(.caption).foregroundStyle(.secondary).lineLimit(2)
                  }
                  .privacySensitive()
                }
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
              }
              .accessibilityLabel("\(row.floatingTitle)，\(row.host.name)，\(row.session.brand.shortBadge)，\(row.floatingStatus)")
              .accessibilityIdentifier("float.open." + row.floatingID)
              Button {
                if items.count == 1 { showingList = false }
                remove(row)
              } label: {
                Image(systemName: "xmark.circle.fill")
                  .foregroundStyle(.secondary)
                  .frame(width: 44, height: 44)
                  .contentShape(Rectangle())
              }
              .accessibilityLabel("移出浮窗，\(row.floatingTitle)")
              .accessibilityIdentifier("float.remove." + row.floatingID)
            }
            .buttonStyle(.plain)
          }
        } footer: {
          Text("移出浮窗不会停止远端任务。")
        }
      }
      .navigationTitle("会话浮窗")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .confirmationAction) {
          Button("完成") { showingList = false }
        }
      }
    }
    .presentationDetents([.medium, .large])
    .presentationDragIndicator(.visible)
  }
  @ViewBuilder
  private func floatingIcon(for task: HostTask, size: CGFloat) -> some View {
    if let symbol = task.floatingStatusSymbol {
      Image(systemName: symbol)
        .foregroundStyle(task.floatingTint)
    } else {
      AgentIcon(task.session, size: size)
    }
  }
}

private extension HostTask {
  var floatingID: String { host.id.uuidString + "." + session.sessionListID }
  var floatingTitle: String { session.title.isEmpty ? session.brand.displayName : session.title }
  var floatingStatus: String { online ? status : "离线" }
  var floatingStatusSymbol: String? {
    guard online else { return "wifi.slash" }
    switch scope {
    case .attention: return "hand.raised.fill"
    case .failures: return "exclamationmark.triangle.fill"
    case .active: return session.status == .running ? "waveform.path.ecg" : "clock"
    default: return nil
    }
  }

  var floatingTint: Color {
    guard online else { return .secondary }
    switch scope {
    case .attention: return .orange
    case .failures: return .red
    default: return session.brand.tint
    }
  }
}
