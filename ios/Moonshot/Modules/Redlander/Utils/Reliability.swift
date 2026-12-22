import Foundation
import ImageIO
import Network
import SwiftUI
import UIKit

// MARK: - Bounded LRU map

/// A small least-recently-used map. Writes and `value(forKey:)` mark a key as
/// most recent; plain subscript reads don't. Sized for tens of entries, so the
/// order list is a plain array.
struct LRUCache<Key: Hashable, Value> {
    let capacity: Int
    private var storage: [Key: Value] = [:]
    /// Least recently used first.
    private var order: [Key] = []

    init(capacity: Int) {
        self.capacity = max(1, capacity)
    }

    var count: Int { storage.count }
    var isEmpty: Bool { storage.isEmpty }
    /// Keys from least to most recently used.
    var keys: [Key] { order }

    subscript(key: Key) -> Value? {
        get { storage[key] }
        set {
            if let newValue {
                insert(newValue, forKey: key)
            } else {
                removeValue(forKey: key)
            }
        }
    }

    /// Returns the value and marks the key as most recently used.
    mutating func value(forKey key: Key) -> Value? {
        guard let value = storage[key] else { return nil }
        touch(key)
        return value
    }

    /// Inserts or replaces a value, then evicts the least recently used entries
    /// that `canEvict` allows until the map is back within capacity.
    @discardableResult
    mutating func insert(_ value: Value, forKey key: Key, canEvict: (Value) -> Bool = { _ in true }) -> [Key] {
        storage[key] = value
        touch(key)
        var evicted: [Key] = []
        var index = 0
        while storage.count > capacity, index < order.count {
            let candidate = order[index]
            if candidate != key, let existing = storage[candidate], canEvict(existing) {
                storage.removeValue(forKey: candidate)
                order.remove(at: index)
                evicted.append(candidate)
            } else {
                index += 1
            }
        }
        return evicted
    }

    @discardableResult
    mutating func removeValue(forKey key: Key) -> Value? {
        guard let value = storage.removeValue(forKey: key) else { return nil }
        order.removeAll { $0 == key }
        return value
    }

    mutating func removeAll(where shouldRemove: (Key, Value) -> Bool) {
        for key in order where storage[key].map({ shouldRemove(key, $0) }) == true {
            storage.removeValue(forKey: key)
        }
        order.removeAll { storage[$0] == nil }
    }

    mutating func removeAll() {
        storage.removeAll()
        order.removeAll()
    }

    private mutating func touch(_ key: Key) {
        if let idx = order.firstIndex(of: key) {
            order.remove(at: idx)
        }
        order.append(key)
    }
}

// MARK: - Memory pressure

/// Calls `handler` on the main actor whenever iOS posts a memory warning.
/// Unregisters itself when released.
final class MemoryPressureObserver {
    private var token: NSObjectProtocol?

    init(_ handler: @escaping @MainActor () -> Void) {
        token = NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil,
            queue: .main
        ) { _ in
            MainActor.assumeIsolated { handler() }
        }
    }

    deinit {
        if let token { NotificationCenter.default.removeObserver(token) }
    }
}

// MARK: - Background execution for user-initiated writes

/// Keeps the process alive for a short while if the user switches away right
/// after starting a send, approval, creation, upload or download.
/// Call `end()` when the work finishes (usually from a `defer`).
@MainActor
final class BackgroundTaskToken {
    private var id: UIBackgroundTaskIdentifier = .invalid

    init(_ name: String) {
        id = UIApplication.shared.beginBackgroundTask(withName: name) { [weak self] in
            MainActor.assumeIsolated { self?.end() }
        }
    }

    func end() {
        guard id != .invalid else { return }
        UIApplication.shared.endBackgroundTask(id)
        id = .invalid
    }
}

// MARK: - Chunked binary download (off the main actor)

enum ChunkedDownloadError: LocalizedError, Equatable {
    case offsetMismatch(expected: UInt64, got: UInt64)
    case shortChunk(offset: UInt64, expected: UInt64, got: UInt64)
    case sizeChanged(expected: UInt64, got: UInt64)
    case corrupt(String)

    var errorDescription: String? {
        switch self {
        case let .offsetMismatch(expected, got):
            return "下载数据错位（期望偏移 \(expected)，收到 \(got)），已中止以免文件损坏。"
        case let .shortChunk(offset, expected, got):
            return "下载数据不完整（偏移 \(offset) 处期望 \(expected) 字节，收到 \(got) 字节），已中止以免文件损坏。"
        case let .sizeChanged(expected, got):
            return "文件在下载过程中发生变化（\(expected) → \(got) 字节），请重试。"
        case let .corrupt(name):
            return "Corrupt base64 chunk while downloading \(name)"
        }
    }
}

enum ChunkedDownload {
    static let chunkSize = 2 * 1024 * 1024
    static let maxInFlight = 3

    /// Decodes one chunk and checks it lines up with what was requested.
    /// A non-EOF chunk shorter than requested throws instead of silently
    /// leaving a hole in the file. Bytes beyond the requested length are
    /// dropped (the host rounds tiny requests up to 4 KiB).
    static func validatedData(
        _ chunk: FileChunkResult,
        expectedOffset: UInt64,
        requestedLength: Int,
        totalSize: UInt64
    ) throws -> Data {
        guard chunk.offset == expectedOffset else {
            throw ChunkedDownloadError.offsetMismatch(expected: expectedOffset, got: chunk.offset)
        }
        guard chunk.totalSize == totalSize else {
            throw ChunkedDownloadError.sizeChanged(expected: totalSize, got: chunk.totalSize)
        }
        var data = Data()
        if !chunk.dataBase64.isEmpty {
            guard let decoded = Data(base64Encoded: chunk.dataBase64) else {
                throw ChunkedDownloadError.corrupt(chunk.filename)
            }
            data = decoded
        }
        let requested = UInt64(max(0, requestedLength))
        if UInt64(data.count) > requested {
            data = data.prefix(Int(requested))
        }
        let remaining = totalSize > expectedOffset ? totalSize - expectedOffset : 0
        let expected = min(requested, remaining)
        if UInt64(data.count) < expected, !chunk.eof {
            throw ChunkedDownloadError.shortChunk(offset: expectedOffset, expected: expected, got: UInt64(data.count))
        }
        return data
    }

    /// Streams a remote file into `partURL`. Runs on the global executor so
    /// base64 decoding and disk writes never block the UI; `onChunk` hops to
    /// the main actor after every chunk and may throw to abort.
    static func download(
        to partURL: URL,
        fetch: @escaping @Sendable (UInt64, Int) async throws -> FileChunkResult,
        onChunk: @escaping @MainActor (Int64, Int64) throws -> Void
    ) async throws {
        FileManager.default.createFile(
            atPath: partURL.path,
            contents: nil,
            attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication]
        )
        let handle = try FileHandle(forWritingTo: partURL)
        defer { try? handle.close() }

        try Task.checkCancellation()
        let first = try await fetch(0, chunkSize)
        let totalSize = first.totalSize
        let firstData = try validatedData(first, expectedOffset: 0, requestedLength: chunkSize, totalSize: totalSize)
        if !firstData.isEmpty { try handle.write(contentsOf: firstData) }
        var written = UInt64(firstData.count)
        try await onChunk(Int64(written), Int64(totalSize))
        guard !first.eof, written < totalSize else {
            try handle.close()
            return
        }

        // Pipeline a few chunk fetches in strict offset order.
        var nextOffset = written
        var inFlight: [(offset: UInt64, length: Int, task: Task<FileChunkResult, Error>)] = []
        defer { inFlight.forEach { $0.task.cancel() } }

        func enqueueMore() {
            while inFlight.count < maxInFlight, nextOffset < totalSize {
                let offset = nextOffset
                let length = Int(min(UInt64(chunkSize), totalSize - offset))
                nextOffset += UInt64(length)
                inFlight.append((offset, length, Task { try await fetch(offset, length) }))
            }
        }

        enqueueMore()
        while !inFlight.isEmpty {
            try Task.checkCancellation()
            let head = inFlight.removeFirst()
            let chunk = try await head.task.value
            let data = try validatedData(chunk, expectedOffset: head.offset,
                                         requestedLength: head.length, totalSize: totalSize)
            if !data.isEmpty { try handle.write(contentsOf: data) }
            written += UInt64(data.count)
            try await onChunk(Int64(written), Int64(totalSize))
            if chunk.eof || written >= totalSize { break }
            enqueueMore()
        }
        try handle.close()
    }
}

// MARK: - Image decoding

/// Decodes images with ImageIO, downsampled to a bounded pixel size and fully
/// decoded up front, so neither the full-resolution bitmap nor the lazy
/// first-draw decode land on the main thread.
enum ImageDownsampler {
    static let defaultMaxPixel: CGFloat = 2048

    static func image(data: Data, maxPixel: CGFloat = defaultMaxPixel) -> UIImage? {
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, options) else { return nil }
        return image(source: source, maxPixel: maxPixel)
    }

    static func image(url: URL, maxPixel: CGFloat = defaultMaxPixel) -> UIImage? {
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(url as CFURL, options) else { return nil }
        return image(source: source, maxPixel: maxPixel)
    }

    private static func image(source: CGImageSource, maxPixel: CGFloat) -> UIImage? {
        guard CGImageSourceGetCount(source) > 0 else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: max(1, maxPixel),
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return UIImage(cgImage: cg)
    }

    static func decode(data: Data, maxPixel: CGFloat = defaultMaxPixel) async -> UIImage? {
        await Task.detached(priority: .userInitiated) { image(data: data, maxPixel: maxPixel) }.value
    }

    static func decode(base64: String, maxPixel: CGFloat = defaultMaxPixel) async -> UIImage? {
        await Task.detached(priority: .userInitiated) {
            guard let data = Data(base64Encoded: base64) else { return nil }
            return image(data: data, maxPixel: maxPixel)
        }.value
    }

    static func decode(url: URL, maxPixel: CGFloat = defaultMaxPixel) async -> UIImage? {
        await Task.detached(priority: .userInitiated) { image(url: url, maxPixel: maxPixel) }.value
    }
}

// MARK: - Plaintext transport warning

enum TransportSecurity {
    /// True when `url` is plain `http` to a host that isn't loopback, a LAN
    /// name (`.local`, single label) or a private / link-local / CGNAT address.
    static func isPlaintextToPublicHost(_ url: URL?) -> Bool {
        guard let url, url.scheme?.lowercased() == "http", let host = url.host, !host.isEmpty else { return false }
        return !isLocalHost(host)
    }

    static func isLocalHost(_ rawHost: String) -> Bool {
        let host = rawHost.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]."))
        if host.isEmpty { return false }
        if host == "localhost" || host.hasSuffix(".local") || host.hasSuffix(".lan")
            || host.hasSuffix(".home.arpa") || host.hasSuffix(".internal") {
            return true
        }
        if let v4 = IPv4Address(host) {
            let b = [UInt8](v4.rawValue)
            guard b.count == 4 else { return false }
            return b[0] == 10 || b[0] == 127
                || (b[0] == 172 && (16...31).contains(b[1]))
                || (b[0] == 192 && b[1] == 168)
                || (b[0] == 169 && b[1] == 254)
                || (b[0] == 100 && (64...127).contains(b[1]))
        }
        if let v6 = IPv6Address(host) {
            if v6 == .loopback { return true }
            let b = [UInt8](v6.rawValue)
            guard b.count == 16 else { return false }
            return (b[0] & 0xFE) == 0xFC || (b[0] == 0xFE && (b[1] & 0xC0) == 0x80)
        }
        // A dotted name that isn't an IP literal is a DNS name; a single label is a LAN name.
        return !host.contains(".") && !host.contains(":")
    }
}

/// A visible (non-blocking) warning shown when a gateway URL would send the
/// admin key in cleartext over the internet.
struct PlaintextTransportWarning: View {
    let url: String

    var body: some View {
        if TransportSecurity.isPlaintextToPublicHost(URL(string: url)) {
            Section {
                Label("明文传输：该地址使用 http 且不在局域网内，网关密钥和数据可能被网络中的其他人截获。建议改用 https。",
                      systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote)
                    .foregroundStyle(.orange)
                    .accessibilityIdentifier("transport.plaintext.warning")
            }
        }
    }
}
