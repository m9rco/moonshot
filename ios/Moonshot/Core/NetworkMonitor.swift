import Foundation
import Network

final class NetworkMonitorObserverToken {
  private let id: UUID
  init(_ id: UUID) { self.id = id }
  deinit { NetworkMonitor.shared.removeObserver(id) }
}

extension Notification.Name {
  static let moonshotNetworkPathChanged = Notification.Name("moonshot.networkPathChanged")
  static let tmuxLinkNetworkPathChanged = Notification.Name("moonshot.bluelander.networkPathChanged")
}

/// Unified app-wide network path monitor backed by a single `NWPathMonitor`.
///
/// Tracks primary transport class (`eth` / `wifi` / `cell` / `other` / `none`) so
/// background VPN (`utun`) or secondary Wi-Fi Assist flaps never trigger spurious
/// `interfaceChanged` transitions or tear down live terminal tunnels.
final class NetworkMonitor: @unchecked Sendable {
  static let shared = NetworkMonitor()

  enum Transport: String, Equatable, Sendable {
    case eth, wifi, cell, other, none

    var isWiFiOrWired: Bool {
      self == .wifi || self == .eth
    }
  }

  struct Snapshot: Equatable, Sendable {
    let isAvailable: Bool
    let isOnWiFi: Bool
    let transport: Transport
  }

  struct Transition: Equatable, Sendable {
    let snapshot: Snapshot
    let isInitial: Bool
    let transportChanged: Bool
    let interfaceChanged: Bool
  }

  private let lock = NSLock()
  private let queue = DispatchQueue(label: "moonshot.network.monitor", qos: .utility)
  private var monitor: NWPathMonitor?
  private var lastSnapshot: Snapshot?
  private var observers: [UUID: @Sendable (Transition) -> Void] = [:]

  private init() {}

  var isAvailable: Bool {
    lock.lock()
    let value = lastSnapshot?.isAvailable ?? true
    lock.unlock()
    return value
  }

  var isOnWiFi: Bool {
    lock.lock()
    let value = lastSnapshot?.isOnWiFi ?? true
    lock.unlock()
    return value
  }

  var primaryTransport: Transport {
    lock.lock()
    let value = lastSnapshot?.transport ?? .other
    lock.unlock()
    return value
  }

  var currentSnapshot: Snapshot? {
    lock.lock()
    let value = lastSnapshot
    lock.unlock()
    return value
  }

  func start() {
    lock.lock()
    guard monitor == nil else {
      lock.unlock()
      return
    }
    let mon = NWPathMonitor()
    mon.pathUpdateHandler = { [weak self] path in
      self?.handle(path)
    }
    monitor = mon
    lock.unlock()
    mon.start(queue: queue)
  }

  @discardableResult
  func addObserver(
    deliverCurrentIfAvailable: Bool = false,
    _ handler: @escaping @Sendable (Transition) -> Void
  ) -> UUID {
    let id = UUID()
    lock.lock()
    observers[id] = handler
    let existing = deliverCurrentIfAvailable ? lastSnapshot : nil
    lock.unlock()
    if let existing {
      handler(Transition(snapshot: existing, isInitial: true, transportChanged: false, interfaceChanged: false))
    }
    return id
  }

  func removeObserver(_ id: UUID) {
    lock.lock()
    observers.removeValue(forKey: id)
    lock.unlock()
  }

  static func classifyPath(
    satisfied: Bool,
    usesEthernet: Bool,
    usesWiFi: Bool,
    usesCellular: Bool
  ) -> Transport {
    guard satisfied else { return .none }
    if usesEthernet { return .eth }
    if usesWiFi { return .wifi }
    if usesCellular { return .cell }
    return .other
  }

  static func classifyPath(_ path: NWPath) -> Transport {
    classifyPath(
      satisfied: path.status == .satisfied,
      usesEthernet: path.usesInterfaceType(.wiredEthernet),
      usesWiFi: path.usesInterfaceType(.wifi),
      usesCellular: path.usesInterfaceType(.cellular)
    )
  }

  static func evaluateTransition(
    previous: Snapshot?,
    satisfied: Bool,
    usesEthernet: Bool,
    usesWiFi: Bool,
    usesCellular: Bool
  ) -> Transition {
    let transport = classifyPath(
      satisfied: satisfied,
      usesEthernet: usesEthernet,
      usesWiFi: usesWiFi,
      usesCellular: usesCellular
    )
    let snapshot = Snapshot(
      isAvailable: satisfied,
      isOnWiFi: satisfied && (usesWiFi || usesEthernet),
      transport: transport
    )
    guard let previous else {
      return Transition(
        snapshot: snapshot,
        isInitial: true,
        transportChanged: false,
        interfaceChanged: false
      )
    }
    let changed = previous.isAvailable != snapshot.isAvailable || previous.transport != snapshot.transport
    let interfaceChanged = satisfied && previous.transport != .none && previous.transport != transport
    return Transition(
      snapshot: snapshot,
      isInitial: false,
      transportChanged: changed,
      interfaceChanged: interfaceChanged
    )
  }

  private func handle(_ path: NWPath) {
    let satisfied = path.status == .satisfied
    let usesEthernet = path.usesInterfaceType(.wiredEthernet)
    let usesWiFi = path.usesInterfaceType(.wifi)
    let usesCellular = path.usesInterfaceType(.cellular)

    lock.lock()
    let transition = Self.evaluateTransition(
      previous: lastSnapshot,
      satisfied: satisfied,
      usesEthernet: usesEthernet,
      usesWiFi: usesWiFi,
      usesCellular: usesCellular
    )
    lastSnapshot = transition.snapshot
    let handlers = (transition.isInitial || transition.transportChanged) ? Array(observers.values) : []
    lock.unlock()

    guard transition.isInitial || transition.transportChanged else { return }
    for handler in handlers {
      handler(transition)
    }

    if !transition.isInitial && transition.transportChanged {
      let info: [String: Any] = [
        "isSatisfied": transition.snapshot.isAvailable,
        "satisfied": transition.snapshot.isAvailable,
        "isOnWiFi": transition.snapshot.isOnWiFi,
        "interfaceChanged": transition.interfaceChanged,
      ]
      DispatchQueue.main.async {
        NotificationCenter.default.post(name: .moonshotNetworkPathChanged, object: nil, userInfo: info)
      }
    }
  }
}
