import CryptoKit
import UserNotifications
import XCTest
@testable import Moonshot

@MainActor
final class BluelanderPhase2Tests: XCTestCase {
  // MARK: - #13 Unified NetworkMonitor

  func testNetworkMonitorIgnoresSecondaryFlapsAndDetectsRealHandovers() {
    XCTAssertEqual(
      NetworkMonitor.classifyPath(satisfied: false, usesEthernet: true, usesWiFi: true, usesCellular: true),
      .none
    )
    XCTAssertEqual(
      NetworkMonitor.classifyPath(satisfied: true, usesEthernet: true, usesWiFi: true, usesCellular: true),
      .eth
    )
    XCTAssertEqual(
      NetworkMonitor.classifyPath(satisfied: true, usesEthernet: false, usesWiFi: true, usesCellular: true),
      .wifi
    )
    XCTAssertEqual(
      NetworkMonitor.classifyPath(satisfied: true, usesEthernet: false, usesWiFi: false, usesCellular: true),
      .cell
    )
    XCTAssertEqual(
      NetworkMonitor.classifyPath(satisfied: true, usesEthernet: false, usesWiFi: false, usesCellular: false),
      .other
    )

    // 1. Initial baseline on Wi-Fi
    let initial = NetworkMonitor.evaluateTransition(
      previous: nil,
      satisfied: true,
      usesEthernet: false,
      usesWiFi: true,
      usesCellular: false
    )
    XCTAssertTrue(initial.isInitial)
    XCTAssertFalse(initial.transportChanged)
    XCTAssertFalse(initial.interfaceChanged)
    XCTAssertTrue(initial.snapshot.isAvailable)
    XCTAssertTrue(initial.snapshot.isOnWiFi)
    XCTAssertEqual(initial.snapshot.transport, .wifi)

    // 2. Secondary Wi-Fi Assist / VPN flap while Wi-Fi remains active must NOT fire interfaceChanged
    let wifiAssistFlap = NetworkMonitor.evaluateTransition(
      previous: initial.snapshot,
      satisfied: true,
      usesEthernet: false,
      usesWiFi: true,
      usesCellular: true
    )
    XCTAssertFalse(wifiAssistFlap.isInitial)
    XCTAssertFalse(wifiAssistFlap.transportChanged)
    XCTAssertFalse(wifiAssistFlap.interfaceChanged)
    XCTAssertEqual(wifiAssistFlap.snapshot.transport, .wifi)

    // 3. Real Wi-Fi -> Cellular handover
    let wifiToCell = NetworkMonitor.evaluateTransition(
      previous: wifiAssistFlap.snapshot,
      satisfied: true,
      usesEthernet: false,
      usesWiFi: false,
      usesCellular: true
    )
    XCTAssertTrue(wifiToCell.transportChanged)
    XCTAssertTrue(wifiToCell.interfaceChanged)
    XCTAssertTrue(wifiToCell.snapshot.isAvailable)
    XCTAssertFalse(wifiToCell.snapshot.isOnWiFi)
    XCTAssertEqual(wifiToCell.snapshot.transport, .cell)

    // 4. Real Cellular -> Wi-Fi handover
    let cellToWifi = NetworkMonitor.evaluateTransition(
      previous: wifiToCell.snapshot,
      satisfied: true,
      usesEthernet: false,
      usesWiFi: true,
      usesCellular: false
    )
    XCTAssertTrue(cellToWifi.transportChanged)
    XCTAssertTrue(cellToWifi.interfaceChanged)
    XCTAssertTrue(cellToWifi.snapshot.isOnWiFi)
    XCTAssertEqual(cellToWifi.snapshot.transport, .wifi)

    // 5. Online -> Offline -> Online (availability transitions, not interface handover)
    let offline = NetworkMonitor.evaluateTransition(
      previous: cellToWifi.snapshot,
      satisfied: false,
      usesEthernet: false,
      usesWiFi: false,
      usesCellular: false
    )
    XCTAssertTrue(offline.transportChanged)
    XCTAssertFalse(offline.interfaceChanged)
    XCTAssertFalse(offline.snapshot.isAvailable)
    XCTAssertFalse(offline.snapshot.isOnWiFi)

    let recovered = NetworkMonitor.evaluateTransition(
      previous: offline.snapshot,
      satisfied: true,
      usesEthernet: false,
      usesWiFi: false,
      usesCellular: true
    )
    XCTAssertTrue(recovered.transportChanged)
    XCTAssertFalse(recovered.interfaceChanged)
    XCTAssertTrue(recovered.snapshot.isAvailable)
    XCTAssertEqual(recovered.snapshot.transport, .cell)
  }

  // MARK: - #10 MachineLinkStore + Unified Workbench Card + Direct TerminalLauncher

  func testMachineLinkStoreEnforcesOneToOnePersistenceAndPrune() throws {
    let suite = "BluelanderPhase2.MachineLinks.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }

    let ai1 = UUID(), ai2 = UUID()
    let term1 = UUID(), term2 = UUID()
    let store = MachineLinkStore(defaults: defaults)

    store.link(aiHostID: ai1, terminalID: term1)
    XCTAssertEqual(store.linkedTerminalID(for: ai1), term1)
    XCTAssertEqual(store.linkedAIHostID(for: term1), ai1)

    // Re-linking term1 to ai2 maintains 1:1 uniqueness by unlinking ai1.
    store.link(aiHostID: ai2, terminalID: term1)
    XCTAssertNil(store.linkedTerminalID(for: ai1))
    XCTAssertEqual(store.linkedTerminalID(for: ai2), term1)
    XCTAssertEqual(store.linkedAIHostID(for: term1), ai2)

    store.link(aiHostID: ai1, terminalID: term2)
    let reloaded = MachineLinkStore(defaults: defaults)
    XCTAssertEqual(reloaded.linkedTerminalID(for: ai1), term2)
    XCTAssertEqual(reloaded.linkedTerminalID(for: ai2), term1)

    reloaded.unlinkTerminal(term2)
    XCTAssertNil(reloaded.linkedTerminalID(for: ai1))
    XCTAssertEqual(reloaded.linkedTerminalID(for: ai2), term1)

    reloaded.prune(validAI: [ai1], validTerminals: [term1, term2])
    XCTAssertTrue(reloaded.links.isEmpty)
    XCTAssertTrue(MachineLinkStore(defaults: defaults).links.isEmpty)
  }

  func testMachineLinkSmartSuggestionAndAmbiguityHandling() {
    let aiByName = HostProfile(
      name: "Work Mac",
      user: "alice",
      pin: "SHA256:a",
      mode: .center(host: "relay.example.com", port: 443, hostId: "h1", insecureWS: false)
    )
    let termSameName = ClientProfile(name: "  work mac ", host: "other.example.com", user: "bob")
    let termOther = ClientProfile(name: "Linux Box", host: "other.example.com", user: "root")
    XCTAssertEqual(
      MachineLinkStore.suggestedTerminal(for: aiByName, among: [termOther, termSameName], excluding: [])?.id,
      termSameName.id
    )
    // Excluded linked terminals are skipped.
    XCTAssertNil(
      MachineLinkStore.suggestedTerminal(for: aiByName, among: [termOther, termSameName], excluding: [termSameName.id])
    )

    // Matching by identical non-empty user + relayHost when names differ.
    let aiByRelay = HostProfile(
      name: "Studio AI",
      user: "marco",
      pin: "SHA256:b",
      mode: .center(host: "relay.example.com", port: 443, hostId: "h2", insecureWS: false)
    )
    let termSameRelay = ClientProfile(name: "Studio Terminal", host: "wss://relay.example.com/tmux-link/studio", user: "Marco")
    XCTAssertEqual(
      MachineLinkStore.suggestedTerminal(for: aiByRelay, among: [termOther, termSameRelay], excluding: [])?.id,
      termSameRelay.id
    )

    // Ambiguous user + relay match returns nil instead of guessing.
    let termSameRelay2 = ClientProfile(name: "Studio Terminal 2", host: "relay.example.com", user: "marco")
    XCTAssertNil(
      MachineLinkStore.suggestedTerminal(for: aiByRelay, among: [termSameRelay, termSameRelay2], excluding: [])
    )
  }

  func testWorkbenchUnifiedMachineGroupingAndPinning() {
    var linkedAI = HostProfile(
      name: "Mac Studio",
      user: "dev",
      pin: "SHA256:a",
      mode: .lan(wsBaseURL: "ws://example.invalid")
    )
    linkedAI.lastConnectedAt = Date(timeIntervalSince1970: 100)
    var soloAI = HostProfile(
      name: "Office Mac",
      user: "dev",
      pin: "SHA256:b",
      mode: .lan(wsBaseURL: "ws://example.invalid")
    )
    soloAI.lastConnectedAt = Date(timeIntervalSince1970: 250)

    let linkedTerm = ClientProfile(name: "Mac Studio Term", user: "dev")
    let soloTerm = ClientProfile(name: "Linux GPU", user: "ubuntu")
    let recents: [UUID: Date] = [
      linkedTerm.id: Date(timeIntervalSince1970: 400),
      soloTerm.id: Date(timeIntervalSince1970: 150),
    ]
    let links = [linkedAI.id: linkedTerm.id]

    let board = Workbench(
      hosts: [linkedAI, soloAI],
      clients: [linkedTerm, soloTerm],
      pins: "",
      recents: recents,
      links: links
    )
    // Linked machine merges into ONE entry ordered by max(100, 400) = 400.
    XCTAssertEqual(board.entries, [
      .machine(ai: linkedAI, terminal: linkedTerm),
      .ai(soloAI),
      .terminal(soloTerm),
    ])
    XCTAssertEqual(board.entries.first?.id, "machine/\(linkedAI.id)")
    // Legacy targets remain untouched for backward compatibility.
    XCTAssertEqual(board.targets.count, 4)

    // Pinning the solo terminal moves it above the unified machine card.
    let pins = board.togglingEntry(.terminal(soloTerm))
    let pinnedBoard = Workbench(
      hosts: [linkedAI, soloAI],
      clients: [linkedTerm, soloTerm],
      pins: pins,
      recents: recents,
      links: links
    )
    XCTAssertEqual(pinnedBoard.entries.first, .terminal(soloTerm))
    XCTAssertEqual(pinnedBoard.pinnedEntries, ["terminal/\(soloTerm.id)"])
  }

  func testTerminalLauncherDirectlyUsesLinkedTerminalWithoutPicker() async throws {
    let suite = "BluelanderPhase2.Launcher.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }

    let links = MachineLinkStore(defaults: defaults)
    let aiHost = HostProfile(name: "Mac Studio", user: "dev", pin: "SHA256:a", mode: .lan(wsBaseURL: "ws://example.invalid"))
    let termA = ClientProfile(name: "Other Box", user: "dev")
    let termB = ClientProfile(name: "Mac Studio", user: "dev")
    links.link(aiHostID: aiHost.id, terminalID: termB.id)

    let router = MoonshotRouter()
    var launchedClientID: UUID?
    let created = RemoteSession(id: 42, name: "moonshot", directory: "/Users/dev/moonshot")
    TerminalLauncher.request(
      directory: "/Users/dev/moonshot",
      forAIHostID: aiHost.id,
      clients: [termA, termB],
      links: links,
      router: router
    ) { client, _, dir in
      launchedClientID = client.id
      XCTAssertEqual(dir, "/Users/dev/moonshot")
      return created
    }

    // Must NOT open the host picker dialog when a linked terminal exists.
    XCTAssertNil(router.terminalDirectoryRequest)
    XCTAssertTrue(router.terminalLaunching)
    for _ in 0..<50 where router.terminalLaunching { try await Task.sleep(for: .milliseconds(20)) }
    XCTAssertEqual(launchedClientID, termB.id)
    XCTAssertEqual(router.terminalRoutes.last, .session(termB, created))
    XCTAssertEqual(router.selectedTab, .bluelander)

    // Unlinked AI host with multiple terminals falls back to picker.
    let unlinkedAI = HostProfile(name: "Unlinked", user: "dev", pin: "SHA256:c", mode: .lan(wsBaseURL: "ws://example.invalid"))
    TerminalLauncher.request(
      directory: "/tmp/work",
      forAIHostID: unlinkedAI.id,
      clients: [termA, termB],
      links: links,
      router: router
    )
    XCTAssertEqual(router.terminalDirectoryRequest, "/tmp/work")
  }

  // MARK: - #7 Safe mTLS Fallback Validation

  func testMTLSFallbackValidatorRejectsInvalidDataWithoutMutatingKeychain() {
    let key = P256.Signing.PrivateKey()
    XCTAssertNil(
      RelayClientCertificateStore.validatedPrivateKeyDER(
        fromX963: key.x963Representation,
        matchingCertificateDER: Data("not-a-cert".utf8)
      )
    )
    XCTAssertNil(
      RelayClientCertificateStore.validatedPrivateKeyDER(
        fromX963: Data("bad-key".utf8),
        matchingCertificateDER: Data("not-a-cert".utf8)
      )
    )
    XCTAssertFalse(RelayIdentity.sharedFallbackHost(for: ""))
  }

  // MARK: - #8 TerminalTaskMonitor Filtering & Transition-Only Alerts

  func testTerminalTaskMonitorFilteringAndTransitionAlertDeduplication() async throws {
    let suite = "BluelanderPhase2.TaskMonitor.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }

    let client = ClientProfile(name: "Studio Mac", host: "relay.example.com", user: "marco")
    var delivered: [UNNotificationRequest] = []
    var pollCount = 0
    var simulatedOnline = true
    var currentSessions: [RemoteSession] = [
      RemoteSession(id: 1, name: "codex-work", directory: "/work/app", activity: "running", activitySample: "Running tests..."),
      RemoteSession(id: 2, name: "shell-idle", directory: "/work", activity: "idle"),
      RemoteSession(id: 3, name: "watch-log", directory: "/var/log", activity: "observing", activitySample: "tail -f"),
      RemoteSession(id: 4, name: "plain", directory: "/tmp", activity: nil),
    ]

    let monitor = TerminalTaskMonitor(
      defaults: defaults,
      fetch: { _ in
        pollCount += 1
        return currentSessions
      },
      alertsEnabled: { true },
      deliverNotification: { req in
        await MainActor.run { delivered.append(req) }
      },
      isOnline: { simulatedOnline },
      pollInterval: .seconds(60),
      timeoutSeconds: 5,
      alertCooldown: 60
    )

    monitor.setSelection([client.id], clients: [client])
    // Selection persists cleanly.
    XCTAssertEqual(TerminalTaskMonitor(defaults: defaults).selected, [client.id])

    let t0 = Date(timeIntervalSince1970: 1_000)
    await monitor.refreshAll(clients: [client], observedAt: t0)
    XCTAssertEqual(pollCount, 1)
    // Only .running (id 1) is surfaced; .idle, .observing, nil are excluded.
    XCTAssertEqual(monitor.items.map(\.session.id), [1])
    XCTAssertEqual(monitor.filteredItems(scope: .active).map(\.session.id), [1])
    XCTAssertTrue(monitor.filteredItems(scope: .attention).isEmpty)
    XCTAssertTrue(monitor.filteredItems(scope: .failures).isEmpty)
    XCTAssertTrue(monitor.filteredItems(scope: .results).isEmpty)
    XCTAssertTrue(delivered.isEmpty)

    // Transition session 1: .running -> .waiting fires 1 notification.
    currentSessions[0].activity = "waiting"
    currentSessions[0].activitySample = "Approve git push? [y/N]"
    await monitor.refreshAll(clients: [client], observedAt: t0.addingTimeInterval(25))
    XCTAssertEqual(monitor.filteredItems(scope: .attention).map(\.session.id), [1])
    XCTAssertTrue(monitor.filteredItems(scope: .active).isEmpty)
    XCTAssertEqual(monitor.filteredItems(scope: .all, query: "approve").map(\.session.id), [1])
    XCTAssertEqual(delivered.count, 1)
    XCTAssertEqual(delivered.first?.content.title, "终端等待输入 · Studio Mac")
    XCTAssertEqual(delivered.first?.content.body, "codex-work")

    // Consecutive poll staying .waiting must NOT fire duplicate alert.
    await monitor.refreshAll(clients: [client], observedAt: t0.addingTimeInterval(50))
    XCTAssertEqual(delivered.count, 1)

    // Transition .waiting -> .running -> .waiting inside cooldown is throttled.
    currentSessions[0].activity = "running"
    await monitor.refreshAll(clients: [client], observedAt: t0.addingTimeInterval(60))
    currentSessions[0].activity = "waiting"
    await monitor.refreshAll(clients: [client], observedAt: t0.addingTimeInterval(70))
    XCTAssertEqual(delivered.count, 1)

    // After cooldown expires and transitioning from .idle -> .waiting, fires again.
    currentSessions[0].activity = "idle"
    await monitor.refreshAll(clients: [client], observedAt: t0.addingTimeInterval(150))
    XCTAssertTrue(monitor.items.isEmpty)
    currentSessions[0].activity = "waiting"
    await monitor.refreshAll(clients: [client], observedAt: t0.addingTimeInterval(180))
    XCTAssertEqual(delivered.count, 2)

    // Zero tunnel contention: skips polling when terminal is in foreground or offline.
    let countBeforeSkip = pollCount
    monitor.setTerminalInForeground(true)
    await monitor.refreshAll(clients: [client], observedAt: t0.addingTimeInterval(200))
    XCTAssertEqual(pollCount, countBeforeSkip)

    monitor.setTerminalInForeground(false)
    simulatedOnline = false
    await monitor.refreshAll(clients: [client], observedAt: t0.addingTimeInterval(220))
    XCTAssertEqual(pollCount, countBeforeSkip)
  }
}
