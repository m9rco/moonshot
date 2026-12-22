import Foundation

/// Persists 1:1 links between AI hosts (`HostProfile.id`) and terminal hosts (`ClientProfile.id`)
/// so the same physical machine can appear as a single unified card in Workbench and launch
/// terminals directly from AI session directories without a picker.
@MainActor
final class MachineLinkStore: ObservableObject {
  static let shared = MachineLinkStore()
  static let storageKey = "moonshot.machineLinks.v1"

  @Published private(set) var links: [UUID: UUID]
  private let defaults: UserDefaults

  init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
    let raw = defaults.data(forKey: Self.storageKey)
      .flatMap { try? JSONDecoder().decode([String: String].self, from: $0) } ?? [:]
    var loaded: [UUID: UUID] = [:]
    var usedTerminals = Set<UUID>()
    for (aiKey, termValue) in raw.sorted(by: { $0.key < $1.key }) {
      guard let aiID = UUID(uuidString: aiKey),
            let termID = UUID(uuidString: termValue),
            usedTerminals.insert(termID).inserted else { continue }
      loaded[aiID] = termID
    }
    links = loaded
  }

  func linkedTerminalID(for aiHostID: UUID) -> UUID? {
    links[aiHostID]
  }

  func linkedAIHostID(for terminalID: UUID) -> UUID? {
    links.first { $0.value == terminalID }?.key
  }

  func link(aiHostID: UUID, terminalID: UUID) {
    var updated = links
    for (existingAI, existingTerm) in links where existingTerm == terminalID && existingAI != aiHostID {
      updated.removeValue(forKey: existingAI)
    }
    updated[aiHostID] = terminalID
    guard updated != links else { return }
    links = updated
    persist()
  }

  func unlink(aiHostID: UUID) {
    guard links.removeValue(forKey: aiHostID) != nil else { return }
    persist()
  }

  func unlinkTerminal(_ terminalID: UUID) {
    guard let aiHostID = linkedAIHostID(for: terminalID) else { return }
    links.removeValue(forKey: aiHostID)
    persist()
  }

  func prune(validAI: Set<UUID>, validTerminals: Set<UUID>) {
    let filtered = links.filter { validAI.contains($0.key) && validTerminals.contains($0.value) }
    guard filtered != links else { return }
    links = filtered
    persist()
  }

  /// Suggests a single unambiguous unlinked terminal host that appears to be the same machine
  /// (exact normalized lowercase name match, or exact same non-empty user + relay host).
  func suggestedTerminal(
    for host: HostProfile,
    among clients: [ClientProfile],
    excluding linkedTerminals: Set<UUID>? = nil
  ) -> ClientProfile? {
    Self.suggestedTerminal(for: host, among: clients, excluding: linkedTerminals ?? Set(links.values))
  }

  static func suggestedTerminal(
    for host: HostProfile,
    among clients: [ClientProfile],
    excluding linkedTerminals: Set<UUID> = []
  ) -> ClientProfile? {
    let available = clients.filter { !linkedTerminals.contains($0.id) }
    guard !available.isEmpty else { return nil }

    let hostName = host.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    if !hostName.isEmpty {
      let nameMatches = available.filter {
        $0.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == hostName
      }
      if nameMatches.count == 1 { return nameMatches[0] }
    }

    let hostUser = host.user.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    let hostRelay = Self.relayHost(for: host)
    if !hostUser.isEmpty && !hostRelay.isEmpty {
      let relayMatches = available.filter {
        $0.user.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == hostUser
          && $0.relayHost == hostRelay
      }
      if relayMatches.count == 1 { return relayMatches[0] }
    }

    return nil
  }

  private static func relayHost(for host: HostProfile) -> String {
    switch host.mode {
    case let .center(relay, _, _, _):
      return relay.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    case .lan:
      return ""
    }
  }

  private func persist() {
    if links.isEmpty {
      defaults.removeObject(forKey: Self.storageKey)
      return
    }
    let encoded = Dictionary(uniqueKeysWithValues: links.map { ($0.key.uuidString, $0.value.uuidString) })
    defaults.set(try? JSONEncoder().encode(encoded), forKey: Self.storageKey)
  }
}
