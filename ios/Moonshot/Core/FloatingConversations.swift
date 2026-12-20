import Foundation

/// Reading state stays in memory alongside drafts. A matching message may have
/// fallen outside the server's transcript window, so restoration is best effort.
struct ConversationPosition: Equatable {
  var anchor: String?
  var entryLimit = 150
  var expandedTools = false
}

/// Only opaque references survive launch. We match them against the paired
/// host's next session list without storing titles, prompts or attachments.
struct FloatingConversations {
  private struct Reference: Codable, Hashable {
    let hostID: UUID
    let fingerprint: String

    init(_ id: HostTaskID) {
      hostID = id.hostID
      fingerprint = id.fingerprint
    }
  }

  private static let preference = "moonshot.floatingConversations.v1"
  private let defaults: UserDefaults
  private var order: [Reference]
  private var snapshots: [Reference: AgentSession] = [:]
  private var positions: [Reference: ConversationPosition] = [:]

  init(defaults: UserDefaults) {
    self.defaults = defaults
    order = defaults.data(forKey: Self.preference).flatMap {
      try? JSONDecoder().decode([Reference].self, from: $0)
    } ?? []
  }

  var isEmpty: Bool { order.isEmpty }

  func contains(_ id: HostTaskID) -> Bool { order.contains(Reference(id)) }

  @discardableResult
  mutating func park(_ session: AgentSession, on hostID: UUID,
                     position: ConversationPosition = .init()) -> Bool {
    guard !session.archived, !session.id.isEmpty, !session.id.hasPrefix("pending-") else { return false }
    let key = Reference(HostTaskID(hostID: hostID, session: session))
    order.removeAll { $0 == key }
    order.insert(key, at: 0)
    snapshots[key] = session
    positions[key] = position
    save()
    return true
  }

  mutating func take(_ id: HostTaskID) -> ConversationPosition? {
    let key = Reference(id)
    guard order.contains(key) else { return nil }
    let position = positions[key] ?? ConversationPosition()
    discard([key])
    return position
  }

  mutating func retainHosts(_ ids: Set<UUID>) {
    discard(Set(order.filter { !ids.contains($0.hostID) }))
  }

  mutating func forgetHost(_ id: UUID) {
    discard(Set(order.filter { $0.hostID == id }))
  }

  /// Updates only from this host. A list is paginated; absence isn't deletion.
  mutating func reconcile(_ sessions: [AgentSession], on hostID: UUID) {
    let keys = Set(order.filter { $0.hostID == hostID })
    guard !keys.isEmpty else { return }
    var archived = Set<Reference>()
    for session in sessions {
      let key = Reference(HostTaskID(hostID: hostID, session: session))
      guard keys.contains(key) else { continue }
      if session.archived { archived.insert(key) }
      else { snapshots[key] = session }
    }
    discard(archived)
  }

  func rows(hosts: [HostProfile], online: (UUID) -> Bool) -> [HostTask] {
    order.compactMap { key in
      guard let session = snapshots[key],
            let host = hosts.first(where: { $0.id == key.hostID }) else { return nil }
      return HostTask(host: host, session: session, online: online(host.id))
    }
  }

  private mutating func discard(_ keys: Set<Reference>) {
    guard !keys.isEmpty else { return }
    order.removeAll { keys.contains($0) }
    for key in keys {
      snapshots[key] = nil
      positions[key] = nil
    }
    save()
  }

  private func save() {
    if order.isEmpty { defaults.removeObject(forKey: Self.preference) }
    else { defaults.set(try? JSONEncoder().encode(order), forKey: Self.preference) }
  }
}
