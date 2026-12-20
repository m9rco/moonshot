import SwiftUI

@MainActor
final class SessionListModel: ObservableObject {
  enum Activity: Equatable {
    case running, waiting
    var title: String { self == .running ? "运行中" : "等待输入" }
  }
  private struct Sample {
    let instance: String
    let value: String
  }
  enum Phase: Equatable { case reading, ready, failed }
  @Published private(set) var sessions: [RemoteSession] = []
  @Published private(set) var indicators: [Int64: Activity] = [:]
  @Published private(set) var failure: String?
  @Published private(set) var loading = true
  @Published private(set) var lastSynced: Date?
  @Published private(set) var syncMilliseconds: UInt32?
  private var revision = 0
  private var fetching = false
  // Creation can finish before an older directory read. Keep its result for that read only.
  private var createdDuringRefresh: [Int64: RemoteSession] = [:]
  private var samples: [Int64: Sample] = [:]
  private let fetch: (ClientProfile) async throws -> [RemoteSession]

  init(fetch: @escaping (ClientProfile) async throws -> [RemoteSession] = SessionDirectory.fetch) {
    self.fetch = fetch
  }

  var phase: Phase {
    if failure != nil { return .failed }
    return loading ? .reading : .ready
  }

  func refresh(_ client: ClientProfile, quietly: Bool = false) async -> [RemoteSession]? {
    if quietly && fetching { return nil }
    revision &+= 1
    let request = revision
    let started = ContinuousClock.now
    fetching = true
    createdDuringRefresh.removeAll()
    if !quietly && !loading { loading = true }
    defer {
      if request == revision {
        fetching = false
        createdDuringRefresh.removeAll()
        if loading { loading = false }
      }
    }
    do {
      let items: [RemoteSession]
      do {
        items = try await fetch(client)
      } catch {
        guard !quietly, sessions.isEmpty, request == revision, !Task.isCancelled,
              Self.shouldAutoRetry(error) else { throw error }
        try await Task.sleep(for: .milliseconds(700))
        guard request == revision, !Task.isCancelled else { return nil }
        items = try await fetch(client)
      }
      guard request == revision, !Task.isCancelled else { return nil }
      var combined = items
      if !createdDuringRefresh.isEmpty {
        combined.removeAll { createdDuringRefresh[$0.id] != nil }
        combined.append(contentsOf: createdDuringRefresh.values)
      }
      recordActivity(combined)
      // Samples are transient. Publishing a new list for every changing token
      // would redraw rows even while their visible running state stays the same.
      var sorted = combined.map { item -> RemoteSession in
        var row = item
        row.activitySample = nil
        return row
      }
      sorted.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
      if sessions != sorted { sessions = sorted }
      if failure != nil { failure = nil }
      lastSynced = Date()
      syncMilliseconds = Self.milliseconds(since: started)
      return sessions
    } catch {
      if request == revision, !Task.isCancelled {
        clearActivity()
        failure = error.localizedDescription
        syncMilliseconds = nil
      }
      return nil
    }
  }

  static func milliseconds(since started: ContinuousClock.Instant) -> UInt32 {
    let (seconds, attoseconds) = started.duration(to: .now).components
    let value = seconds * 1_000 + attoseconds / 1_000_000_000_000_000
    return UInt32(clamping: max(0, value))
  }

  private static func shouldAutoRetry(_ error: Error) -> Bool {
    if error is CancellationError { return false }
    let text = error.localizedDescription.lowercased()
    for permanent in ["rejected", "fingerprint", "host key", "证书", "私钥", "公钥", "无效"] {
      if text.contains(permanent) { return false }
    }
    return true
  }

  func clearActivity() {
    samples.removeAll()
    if !indicators.isEmpty { indicators = [:] }
  }

  private func recordActivity(_ sessions: [RemoteSession]) {
    var observed: [Int64: Sample] = [:]
    var next: [Int64: Activity] = [:]
    for session in sessions {
      switch session.activitySignal {
      case .running: next[session.id] = .running
      case .waiting: next[session.id] = .waiting
      case .observing:
        guard let instance = session.managedInstance, !instance.isEmpty,
              let sample = session.activitySample, !sample.isEmpty else { continue }
        observed[session.id] = Sample(instance: instance, value: sample)
        if let previous = samples[session.id], previous.instance == instance, previous.value != sample {
          next[session.id] = .running
        }
      case .idle, nil: break
      }
    }
    samples = observed
    if indicators != next { indicators = next }
  }

  var activityPollInterval: Duration? {
    guard sessions.contains(where: { $0.activitySignal != nil })
    else { return nil }
    if failure != nil { return .seconds(20) }
    return sessions.contains(where: { $0.activitySignal == .observing || $0.activitySignal == .running }) ? .seconds(4) : .seconds(8)
  }

  func insert(_ session: RemoteSession) {
    var row = session
    row.activitySample = nil
    if fetching { createdDuringRefresh[row.id] = row }
    if loading && !fetching { loading = false }
    var next = sessions.filter { $0.id != row.id }
    next.append(row)
    next.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    sessions = next
    if failure != nil { failure = nil }
    lastSynced = Date()
  }

  func matching(_ query: String) -> [RemoteSession] {
    let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !term.isEmpty else { return sessions }
    return sessions.filter {
      $0.name.localizedCaseInsensitiveContains(term) || $0.directory?.localizedCaseInsensitiveContains(term) == true
    }
  }
}

struct TerminalSessionsView: View {
  @Environment(\.sessionListAvailable) private var workspaceAvailable
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.dynamicTypeSize) private var typeSize
  let client: ClientProfile
  @StateObject private var directory = SessionListModel()
  @State private var query = ""
  @State private var onScreen = false
  @State private var creatingSession = false
  @State private var createdSession: RemoteSession?

  private var observing: Bool {
    onScreen && workspaceAvailable
  }
  private var retrying: Bool { observing && directory.failure != nil }
  private var recentDirectories: [String] {
    var seen = Set<String>()
    var out: [String] = []
    for session in directory.sessions {
      guard let dir = session.directory?.trimmingCharacters(in: .whitespacesAndNewlines),
            !dir.isEmpty, seen.insert(dir).inserted else { continue }
      out.append(dir)
      if out.count >= 6 { break }
    }
    return out
  }

  var body: some View {
    let matches = directory.matching(query)
    List {
      if let reason = directory.failure {
        failureSection(reason)
      }
      if directory.sessions.isEmpty {
        if directory.loading {
          ProgressView("正在读取会话…").font(.footnote).frame(maxWidth: .infinity)
            .listRowBackground(Color.clear)
        } else if directory.failure == nil {
          emptyDirectory
        }
      } else if matches.isEmpty {
        VStack(spacing: 5) {
          Text("没找到匹配的会话").font(.subheadline.weight(.semibold))
          Text("换个会话名或工作目录试试。").font(.footnote).foregroundStyle(.secondary)
          Button { query = "" } label: {
            Text("清除搜索").font(.subheadline).frame(minHeight: 44)
          }
          .buttonStyle(.borderless)
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .listRowBackground(Color.clear)
      } else {
        Section("tmux 会话") {
          ForEach(matches) { session in sessionLink(session) }
        }
      }
    }
      .listStyle(.insetGrouped)
      .listSectionSpacing(12)
      .navigationTitle(client.name)
      .navigationBarTitleDisplayMode(.inline)
      .searchable(text: $query, prompt: "会话名或工作目录")
      .textInputAutocapitalization(.never)
      .autocorrectionDisabled()
      .refreshable { await refresh() }
      .toolbar {
        ToolbarItemGroup(placement: .navigationBarTrailing) {
          Button { creatingSession = true } label: {
            Image(systemName: "plus")
          }
          .accessibilityLabel("新建会话")
          .accessibilityIdentifier("sessions.create")
          Button { Task { await refresh() } } label: {
            Image(systemName: "arrow.clockwise")
          }.disabled(directory.loading).accessibilityLabel("刷新会话")
        }
      }
      .sheet(isPresented: $creatingSession) {
        BluelanderNewSessionSheet(client: client, recentDirectories: recentDirectories) { created, openNow in
          directory.insert(created)
          query = ""
          if openNow {
            createdSession = created
          }
        }
      }
      .navigationDestination(
        isPresented: Binding(
          get: { createdSession != nil },
          set: { if !$0 { createdSession = nil } }
        )
      ) {
        if let created = createdSession {
          TerminalView(client: client, session: created)
        }
      }
      .onAppear { onScreen = true }
      .onDisappear { onScreen = false }
      .task(id: observing) {
        directory.clearActivity()
        if observing { await refresh() }
      }
      // Retry quietly only after an error; avoid aggressive background list polling
      // that competes with terminal connections for host standby tunnels.
      .task(id: retrying) {
        guard retrying else { return }
        while !Task.isCancelled {
          do { try await Task.sleep(for: .seconds(5)) } catch { return }
          guard !Task.isCancelled, directory.failure != nil else { return }
          await refresh(quietly: true)
        }
      }
      .onReceive(NotificationCenter.default.publisher(for: .tmuxLinkNetworkPathChanged)) { note in
        guard observing, directory.failure != nil,
              (note.userInfo?["satisfied"] as? Bool) == true else { return }
        Task { await refresh(quietly: true) }
      }
  }

  private var emptyDirectory: some View {
    VStack(spacing: 6) {
      Text("还没有会话").font(.subheadline.weight(.semibold))
      Text("在「\(client.name)」上新建 tmux 会话，随时从手机接着工作。")
        .font(.footnote).foregroundStyle(.secondary)
      Button { creatingSession = true } label: {
        Label("新建 tmux 会话", systemImage: "plus")
          .font(.subheadline.weight(.medium))
          .frame(minHeight: 32)
      }
      .buttonStyle(.borderedProminent)
      .accessibilityIdentifier("sessions.create.empty")
    }
    .multilineTextAlignment(.center)
    .frame(maxWidth: .infinity)
    .listRowBackground(Color.clear)
  }

  private func failureSection(_ reason: String) -> some View {
    Section {
      VStack(alignment: .leading, spacing: 3) {
        Label(directory.sessions.isEmpty ? "无法读取会话" : "刷新失败，显示上次读取的会话",
              systemImage: "exclamationmark.triangle")
          .font(.subheadline.weight(.semibold))
        Text(reason).font(.footnote).foregroundStyle(.secondary).textSelection(.enabled)
      }
      Button { Task { await refresh() } } label: {
        Label("重新读取", systemImage: "arrow.clockwise").font(.subheadline)
      }
      .disabled(directory.loading)
      if directory.sessions.isEmpty {
        NavigationLink {
          TerminalView(client: client, session: nil)
        } label: {
          Text("打开兼容终端").font(.subheadline)
        }
      }
    }
  }

  private func sessionLink(_ session: RemoteSession) -> some View {
    let activity = observing ? directory.indicators[session.id] : nil
    return NavigationLink {
      TerminalView(client: client, session: session)
    } label: {
      Label {
        VStack(alignment: .leading, spacing: 2) {
          let name = Text(session.name).font(.subheadline.monospaced().weight(.medium))
          if let activity {
            let status = Text(activity.title).font(.caption.weight(.medium)).foregroundStyle(.tint)
            ViewThatFits(in: .horizontal) {
              HStack(spacing: 8) { name; status }
              VStack(alignment: .leading, spacing: 2) { name; status }
            }
          } else {
            name
          }
          if let path = session.directory, !path.isEmpty {
            Text(path).font(.caption.monospaced()).foregroundStyle(.secondary)
              .lineLimit(typeSize.isAccessibilitySize ? nil : 1).truncationMode(.middle)
          }
        }
      } icon: {
        sessionActivityIcon(activity).font(.subheadline)
      }
      .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
      .contentShape(Rectangle())
    }
    .listRowInsets(EdgeInsets(top: 2, leading: 16, bottom: 2, trailing: 16))
    .contextMenu {
      Button("复制会话名称") { UIPasteboard.general.string = session.name }
      if let path = session.directory, !path.isEmpty {
        Button("复制工作目录") { UIPasteboard.general.string = path }
      }
    }
  }

  @ViewBuilder
  private func sessionActivityIcon(_ activity: SessionListModel.Activity?) -> some View {
    Group {
      if activity == .running && !reduceMotion {
        ProgressView().progressViewStyle(.circular).controlSize(.small)
      } else {
        let iconName = activity == .running ? "hourglass" : (activity == .waiting ? "text.bubble" : "rectangle.split.2x1")
        Image(systemName: iconName)
          .foregroundStyle(.tint)
      }
    }
    .accessibilityHidden(true)
  }

  @MainActor private func refresh(quietly: Bool = false) async {
    _ = await directory.refresh(client, quietly: quietly)
  }
}

private struct BluelanderNewSessionSheet: View {
  @Environment(\.dismiss) private var dismiss
  @Environment(\.dynamicTypeSize) private var typeSize
  let client: ClientProfile
  let recentDirectories: [String]
  let onCreated: (RemoteSession, Bool) -> Void

  @State private var name = ""
  @State private var directory = ""
  @State private var openImmediately = true
  @State private var submitting = false
  @State private var errorMessage: String?

  var body: some View {
    NavigationStack {
      Form {
        Section {
          TextField("会话名称", text: $name)
            .font(.subheadline.monospaced())
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .disabled(submitting)
          TextField("工作目录，如 ~/work", text: $directory)
            .font(.subheadline.monospaced())
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .disabled(submitting)
          Toggle("创建后立即打开终端", isOn: $openImmediately)
            .font(.subheadline)
            .disabled(submitting)
        } footer: {
          Text("名称不能包含冒号或英文句点。留空时由 tmux 自动编号，目录默认使用主目录。")
            .font(.caption)
        }

        if !recentDirectories.isEmpty {
          Section("快速选择已有目录") {
            ForEach(recentDirectories, id: \.self) { dir in
              Button {
                directory = dir
                errorMessage = nil
              } label: {
                HStack(spacing: 6) {
                  Image(systemName: directory == dir ? "checkmark.circle.fill" : "folder")
                    .font(.footnote)
                    .foregroundStyle(.tint)
                  Text(dir)
                    .font(.caption.monospaced())
                    .foregroundStyle(.primary)
                    .lineLimit(typeSize.isAccessibilitySize ? nil : 1)
                    .truncationMode(.middle)
                }
              }
              .disabled(submitting)
            }
          }
        }

        if let errorMessage {
          Section {
            Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
              .font(.footnote)
              .foregroundStyle(.orange)
          }
        }
      }
      .listSectionSpacing(12)
      .navigationTitle("新建会话")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("取消") { dismiss() }
            .disabled(submitting)
        }
        ToolbarItem(placement: .confirmationAction) {
          if submitting {
            ProgressView()
          } else {
            Button("创建") {
              Task { await submit() }
            }
            .fontWeight(.semibold)
            .accessibilityIdentifier("sessions.create.confirm")
          }
        }
      }
    }
    .interactiveDismissDisabled(submitting)
  }

  @MainActor
  private func submit() async {
    errorMessage = nil
    let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
    let trimmedDirectory = directory.trimmingCharacters(in: .whitespacesAndNewlines)
    if !trimmedName.isEmpty {
      if trimmedName.utf8.count > 64 || trimmedName.contains(":") || trimmedName.contains(".")
        || trimmedName.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
      {
        errorMessage = "会话名称无效（不能包含 :、. 或控制字符，且不超过 64 字节）。"
        return
      }
    }
    submitting = true
    defer { submitting = false }
    do {
      let created = try await SessionDirectory.create(
        client,
        name: trimmedName.isEmpty ? nil : trimmedName,
        directory: trimmedDirectory.isEmpty ? nil : trimmedDirectory
      )
      dismiss()
      onCreated(created, openImmediately)
    } catch is CancellationError {
      return
    } catch {
      errorMessage = error.localizedDescription
    }
  }
}
