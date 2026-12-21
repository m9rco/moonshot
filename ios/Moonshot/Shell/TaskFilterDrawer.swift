import SwiftUI

struct TaskFilterDrawer: View {
  @EnvironmentObject private var center: TaskCenter
  @ObservedObject var router: MoonshotRouter
  let scope: TaskScope
  let query: String
  @State private var selection: TaskFilter

  init(router: MoonshotRouter, scope: TaskScope, query: String) {
    self.router = router
    self.scope = scope
    self.query = query.trimmingCharacters(in: .whitespacesAndNewlines)
    _selection = State(initialValue: router.taskFilter)
  }

  var body: some View {
    let rows = center.rows.filter { (scope == .all || $0.scope == scope) && $0.matches(query) }
    let byHost = rows.filter { selection.brand == nil || $0.session.brand == selection.brand }
    let byAgent = rows.filter { selection.hostID == nil || $0.host.id == selection.hostID }
    let total = rows.filter(selection.matches).count
    let online = center.monitored.filter { center.online($0.id) }.count
    MoonshotDrawer(title: "筛选任务", subtitle: "\(scope.rawValue) · \(online)/\(center.selected.count) 台主机在线",
                   close: { router.drawer = nil }) {
      VStack(spacing: 0) {
        ScrollView {
          VStack(alignment: .leading, spacing: 3) {
            heading("主机")
            choice("全部主机", icon: "square.stack", count: byHost.count, selected: selection.hostID == nil) {
              selection.hostID = nil
            }.accessibilityIdentifier("tasks.host.all")
            ForEach(center.monitored) { host in
              let live = center.online(host.id)
              choice(host.name, icon: live ? "desktopcomputer" : "wifi.slash", tint: live ? .secondary : .orange,
                     count: byHost.filter { $0.host.id == host.id }.count,
                     selected: selection.hostID == host.id, offline: !live) {
                selection.hostID = host.id
              }.accessibilityIdentifier("tasks.host.\(host.id.uuidString)")
            }
            Divider().padding(.vertical, 10)
            heading("助手")
            choice("全部助手", icon: "square.grid.2x2", count: byAgent.count, selected: selection.brand == nil) {
              selection.brand = nil
            }.accessibilityIdentifier("tasks.agent.all")
            ForEach(AgentBrand.allCases) { brand in
              choice(brand.displayName, count: byAgent.filter { $0.session.brand == brand }.count,
                     selected: selection.brand == brand, icon: {
                AgentIcon(brand, size: 18).frame(width: 20, height: 20)
              }) {
                selection.brand = brand
              }.accessibilityIdentifier("tasks.agent.\(brand.rawValue)")
            }
          }
          .padding(12)
        }
        Divider()
        HStack(spacing: 14) {
          Button("重置") { selection = TaskFilter() }
            .foregroundStyle(.primary)
            .frame(minWidth: 52, minHeight: 44)
            .accessibilityIdentifier("tasks.filters.reset")
          Button {
            if let id = selection.hostID, !center.selected.contains(id) { selection.hostID = nil }
            router.taskFilter = selection
            router.drawer = nil
          } label: {
            Text("显示 \(total) 项任务").frame(maxWidth: .infinity, minHeight: 32)
          }
          .buttonStyle(.borderedProminent)
          .buttonBorderShape(.capsule)
          .tint(.indigo)
          .accessibilityIdentifier("tasks.filters.apply")
        }
        .font(.subheadline.weight(.medium))
        .padding(.horizontal, 16).padding(.vertical, 10)
      }
    }
    .onChange(of: center.selected) { _, ids in
      if let id = selection.hostID, !ids.contains(id) { selection.hostID = nil }
    }
  }

  private func heading(_ title: String) -> some View {
    Text(title).font(.footnote.weight(.medium)).foregroundStyle(.secondary)
      .padding(.horizontal, 10).padding(.vertical, 4).accessibilityAddTraits(.isHeader)
  }

  private func choice(_ title: String, icon: String, tint: Color = .secondary,
                      count: Int, selected: Bool, offline: Bool = false,
                      action: @escaping () -> Void) -> some View {
    choice(title, count: count, selected: selected, offline: offline, icon: {
      Image(systemName: icon).frame(width: 20).foregroundStyle(selected ? Color.indigo : tint)
    }, action: action)
  }

  private func choice<Icon: View>(_ title: String, count: Int, selected: Bool, offline: Bool = false,
                                  @ViewBuilder icon: () -> Icon,
                                  action: @escaping () -> Void) -> some View {
    Button(action: action) {
      HStack(spacing: 10) {
        icon()
        Text(title).lineLimit(1)
        if offline { Text("离线").font(.caption2).foregroundStyle(.orange) }
        Spacer(minLength: 4)
        Text(count.formatted()).monospacedDigit().font(.footnote).foregroundStyle(.secondary)
        if selected { Image(systemName: "checkmark").font(.footnote.bold()).foregroundStyle(.indigo) }
      }
      .font(.subheadline.weight(selected ? .semibold : .regular))
      .padding(.horizontal, 11).frame(minHeight: 44)
      .background(selected ? Color.indigo.opacity(0.10) : .clear, in: RoundedRectangle(cornerRadius: 12))
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityAddTraits(selected ? .isSelected : [])
    .privacySensitive()
  }
}
