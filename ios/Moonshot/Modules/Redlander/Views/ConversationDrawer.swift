import SwiftUI

enum ConversationChoice: Equatable {
  case create
  case select(String)
}

struct ConversationDrawer: View {
  @ObservedObject var router: MoonshotRouter
  @ObservedObject var worker: AppStore
  let reader: ConversationReading
  @AppStorage("moonshot.sessions.groupByWorkspace") private var grouped = true
  @State private var query = ""

  var body: some View {
    let snapshot = SessionListSnapshot(sessions: worker.sessions, search: query, groupByWorkspace: grouped)
    MoonshotDrawer(title: "切换会话", subtitle: worker.activeHost?.name ?? "当前主机",
                   close: { router.drawer = nil }) {
      VStack(spacing: 0) {
        HStack(spacing: 8) {
          Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
          TextField("搜索会话、助手或路径", text: $query)
            .textInputAutocapitalization(.never).autocorrectionDisabled().submitLabel(.search)
            .accessibilityIdentifier("sessions.drawer.search")
          if !query.isEmpty {
            Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }
              .accessibilityLabel("清除搜索").foregroundStyle(.secondary)
          }
        }
        .padding(.horizontal, 12).frame(minHeight: 40)
        .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
        .padding(14)
        List {
            if !snapshot.attention.isEmpty {
              section("进行中与待处理", sessions: snapshot.attention)
            }
            if grouped, let hostID = worker.hostBinding {
              ForEach(snapshot.groups) { group in
                WorkspaceSessionSection(group, hostID: hostID, searching: snapshot.hasSearch, location: .drawer) {
                  rows(group.sessions)
                }
              }
            } else if !snapshot.remaining.isEmpty {
              section("最近会话", sessions: snapshot.remaining)
            }
            if snapshot.isEmpty {
              Text(snapshot.hasSearch ? "没有匹配的会话" : "暂无可切换的会话")
                .foregroundStyle(.secondary).frame(maxWidth: .infinity).padding(.top, 24)
            }
        }
        .listStyle(.plain)
        .listSectionSpacing(4)
        .environment(\.defaultMinListRowHeight, 0)
        .modifier(WorkspaceControls(worker, location: .drawer))
        .scrollDismissesKeyboard(.interactively)
        Divider()
        Button { choose(.create) } label: {
          Label("在当前目录新建会话", systemImage: "square.and.pencil")
            .fontWeight(.medium).frame(maxWidth: .infinity, minHeight: 52)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("sessions.drawer.create")
        .disabled(!worker.connectionState.isConnected)
      }
      .font(.subheadline)
    }
  }

  @ViewBuilder private func section(_ title: String, sessions: [AgentSession]) -> some View {
    Text(title).font(.caption.weight(.medium)).foregroundStyle(.secondary)
      .lineLimit(1).truncationMode(.middle)
      .padding(.horizontal, 10).padding(.top, 10).padding(.bottom, 4)
      .accessibilityAddTraits(.isHeader)
      .listRowInsets(EdgeInsets(top: 0, leading: 10, bottom: 0, trailing: 10))
      .listRowSeparator(.hidden)
    rows(sessions)
  }

  @ViewBuilder private func rows(_ sessions: [AgentSession]) -> some View {
    ForEach(sessions, id: \.sessionListID) { target in
      let current = target.sessionListID == worker.activeSession?.sessionListID
      Button { choose(.select(target.sessionListID)) } label: {
        HStack(spacing: 10) {
          Image(systemName: target.agent.iconName).foregroundStyle(target.agent.tint).frame(width: 18)
          VStack(alignment: .leading, spacing: 3) {
            Text(target.title.isEmpty ? target.agent.displayName : target.title)
              .fontWeight(current ? .semibold : .regular).lineLimit(1)
            if let host = worker.activeHost {
              let row = HostTask(host: host, session: target, online: worker.connectionState.isConnected)
              Text("\(target.agent.shortBadge) · \(row.online ? row.status : "离线")")
                .font(.caption).foregroundStyle(.secondary)
            }
          }
          Spacer(minLength: 0)
          if current {
            Image(systemName: "checkmark").font(.footnote.bold())
          } else {
            let today = Calendar.current.isDateInToday(target.updatedDate)
            Text(target.updatedDate, format: today ? .dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits)
                  : .dateTime.month(.twoDigits).day(.twoDigits))
              .font(.caption2.monospacedDigit()).foregroundStyle(.secondary).fixedSize()
          }
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .frame(minHeight: 46)
        .background(current ? Color.primary.opacity(0.065) : .clear, in: RoundedRectangle(cornerRadius: 12))
        .contentShape(Rectangle())
        .modifier(WorkspaceDrag(session: target, hostID: worker.hostBinding,
                                enabled: grouped && worker.connectionState.isConnected))
      }
      .buttonStyle(.plain)
      .listRowInsets(EdgeInsets(top: 1, leading: 10, bottom: 1, trailing: 10))
      .listRowSeparator(.hidden)
      .accessibilityIdentifier("sessions.drawer.item." + target.sessionListID)
      .accessibilityAddTraits(current ? .isSelected : [])
      .privacySensitive()
    }
  }

  private func choose(_ choice: ConversationChoice) {
    guard case let .sessions(id, owner) = router.drawer, worker.hostBinding == id,
          reader.owner == owner, worker.conversationOwner == owner else { return }
    router.drawer = nil
    reader.choice = choice
  }
}
