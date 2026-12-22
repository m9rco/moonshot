import XCTest
@testable import Moonshot

final class ReliabilityTests: XCTestCase {
    // MARK: LRU

    func testLRUEvictsLeastRecentlyUsedAndTouchesOnRead() {
        var cache = LRUCache<String, Int>(capacity: 2)
        cache["a"] = 1
        cache["b"] = 2
        XCTAssertEqual(cache.value(forKey: "a"), 1) // a is now most recent
        cache["c"] = 3
        XCTAssertNil(cache["b"])
        XCTAssertEqual(cache["a"], 1)
        XCTAssertEqual(cache["c"], 3)
        XCTAssertEqual(cache.keys, ["a", "c"])
        cache["a"] = nil
        XCTAssertEqual(cache.count, 1)
    }

    func testLRUSkipsPinnedValuesWhenEvicting() {
        var cache = LRUCache<String, Int>(capacity: 2)
        cache["pinned"] = -1
        cache["b"] = 2
        let evicted = cache.insert(3, forKey: "c") { $0 >= 0 }
        XCTAssertEqual(evicted, ["b"])
        XCTAssertEqual(cache["pinned"], -1)
        cache.removeAll { key, _ in key != "c" }
        XCTAssertEqual(cache.keys, ["c"])
    }

    // MARK: Chunk validation

    private func chunk(offset: UInt64, bytes: Int, total: UInt64, eof: Bool, base64: String? = nil) -> FileChunkResult {
        FileChunkResult(path: "/p", filename: "f.bin", mimeType: "application/octet-stream", offset: offset,
                        totalSize: total, eof: eof,
                        dataBase64: base64 ?? Data(repeating: 7, count: bytes).base64EncodedString())
    }

    func testChunkValidationRejectsOffsetMismatchShortChunkAndSizeChange() {
        XCTAssertThrowsError(try ChunkedDownload.validatedData(
            chunk(offset: 4, bytes: 4, total: 12, eof: false), expectedOffset: 0, requestedLength: 4, totalSize: 12
        )) { XCTAssertEqual($0 as? ChunkedDownloadError, .offsetMismatch(expected: 0, got: 4)) }
        XCTAssertThrowsError(try ChunkedDownload.validatedData(
            chunk(offset: 4, bytes: 2, total: 12, eof: false), expectedOffset: 4, requestedLength: 4, totalSize: 12
        )) { XCTAssertEqual($0 as? ChunkedDownloadError, .shortChunk(offset: 4, expected: 4, got: 2)) }
        XCTAssertThrowsError(try ChunkedDownload.validatedData(
            chunk(offset: 4, bytes: 4, total: 20, eof: false), expectedOffset: 4, requestedLength: 4, totalSize: 12
        )) { XCTAssertEqual($0 as? ChunkedDownloadError, .sizeChanged(expected: 12, got: 20)) }
        XCTAssertThrowsError(try ChunkedDownload.validatedData(
            chunk(offset: 0, bytes: 0, total: 12, eof: false, base64: "@@@"), expectedOffset: 0, requestedLength: 4, totalSize: 12
        ))
    }

    func testChunkValidationAcceptsTailAndTrimsOverlongChunk() throws {
        let tail = try ChunkedDownload.validatedData(
            chunk(offset: 8, bytes: 4, total: 12, eof: true), expectedOffset: 8, requestedLength: 4, totalSize: 12)
        XCTAssertEqual(tail.count, 4)
        // The host rounds tiny requests up to 4 KiB; extra bytes must not be written.
        let trimmed = try ChunkedDownload.validatedData(
            chunk(offset: 8, bytes: 6, total: 14, eof: true), expectedOffset: 8, requestedLength: 4, totalSize: 14)
        XCTAssertEqual(trimmed.count, 4)
    }

    func testDownloadWritesChunksInOrderAndAbortsOnShortChunk() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("rel-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let size = ChunkedDownload.chunkSize * 2 + 10
        let source = Data((0..<size).map { UInt8($0 % 251) })
        let total = UInt64(size)

        let good = dir.appendingPathComponent("good.part")
        var progress: [Int64] = []
        try await ChunkedDownload.download(to: good, fetch: { offset, length in
            let end = min(Int(offset) + length, size)
            let slice = source.subdata(in: Int(offset)..<end)
            return FileChunkResult(path: "/p", filename: "f", mimeType: "x", offset: offset, totalSize: total,
                                   eof: end >= size, dataBase64: slice.base64EncodedString())
        }, onChunk: { received, _ in progress.append(received) })
        XCTAssertEqual(try Data(contentsOf: good), source)
        XCTAssertEqual(progress.last, Int64(size))

        let bad = dir.appendingPathComponent("bad.part")
        do {
            try await ChunkedDownload.download(to: bad, fetch: { offset, length in
                // Every chunk after the first comes back one byte short without EOF.
                let take = offset == 0 ? length : length - 1
                let slice = source.subdata(in: Int(offset)..<min(Int(offset) + take, size))
                return FileChunkResult(path: "/p", filename: "f", mimeType: "x", offset: offset, totalSize: total,
                                       eof: false, dataBase64: slice.base64EncodedString())
            }, onChunk: { _, _ in })
            XCTFail("A short chunk must abort the download")
        } catch let error as ChunkedDownloadError {
            guard case .shortChunk = error else { return XCTFail("Unexpected \(error)") }
        }
    }

    // MARK: Media cache

    func testDiskTrimRemovesOldestFilesFirstAndKeepsFreshPartFiles() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("trim-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let now = Date()
        func make(_ name: String, age: TimeInterval) throws {
            let url = dir.appendingPathComponent(name)
            try Data(repeating: 1, count: 100).write(to: url)
            try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-age)], ofItemAtPath: url.path)
        }
        try make("old.mp4", age: 300)
        try make("mid.mp4", age: 200)
        try make("new.mp4", age: 100)
        try make("x.mp4.part-1", age: 10)
        RemoteMediaCache.trimDisk(at: dir, limit: 200, now: now)
        let left = Set(try FileManager.default.contentsOfDirectory(atPath: dir.path))
        XCTAssertEqual(left, ["mid.mp4", "new.mp4", "x.mp4.part-1"])
    }

    func testDiskCacheKeyChangesWithRemoteSize() {
        let cache = RemoteMediaCache.shared
        XCTAssertNotEqual(cache.diskURL(hostScope: "h", path: "/a.mp4", ext: "mp4", size: 10),
                          cache.diskURL(hostScope: "h", path: "/a.mp4", ext: "mp4", size: 11))
    }

    // MARK: Transport

    func testPlaintextWarningOnlyForPublicHTTPHosts() {
        let warn = { TransportSecurity.isPlaintextToPublicHost(URL(string: $0)) }
        XCTAssertTrue(warn("http://center.example.com/magpie-api"))
        XCTAssertTrue(warn("http://8.8.8.8:8080"))
        XCTAssertFalse(warn("https://center.example.com/magpie-api"))
        XCTAssertFalse(warn("http://192.168.1.20:8080"))
        XCTAssertFalse(warn("http://10.0.0.2"))
        XCTAssertFalse(warn("http://172.20.1.1"))
        XCTAssertFalse(warn("http://100.101.102.103"))
        XCTAssertFalse(warn("http://studio.local:8080"))
        XCTAssertFalse(warn("http://localhost:3000"))
        XCTAssertFalse(warn("http://[fd00::1]:8080"))
        XCTAssertTrue(warn("http://172.32.0.1"))
    }

    func testMagpiePathSegmentEncodesSeparators() throws {
        XCTAssertEqual(try MagpieClient.pathSegment("abc_DEF-123"), "abc_DEF-123")
        XCTAssertEqual(try MagpieClient.pathSegment("../x?y#z"), "..%2Fx%3Fy%23z")
        XCTAssertThrowsError(try MagpieClient.pathSegment(".."))
        XCTAssertThrowsError(try MagpieClient.pathSegment(""))
    }

    // MARK: Attachments

    func testAttachmentBudgetRejectsOversizedMessage() throws {
        let half = PendingAttachment(filename: "a.bin", mimeType: "application/octet-stream",
                                     data: Data(count: AttachmentLoader.maxTotalBytes / 2), thumbnail: nil)
        var files: [PendingAttachment] = []
        try AttachmentLoader.append(half, to: &files)
        try AttachmentLoader.append(half, to: &files)
        XCTAssertNil(AttachmentLoader.budgetError(for: files))
        XCTAssertThrowsError(try AttachmentLoader.append(half, to: &files))
        XCTAssertEqual(files.count, 2)
        XCTAssertNotNil(AttachmentLoader.budgetError(for: files + [half]))
    }

    // MARK: Streaming

    @MainActor
    func testStreamingDeltasAreCoalescedAndFinalTextIsFlushed() async throws {
        let store = AppStore(prepareDevice: false)
        store.appendStreamDelta("Hel")
        XCTAssertEqual(store.streamingBuffer, "Hel") // leading edge publishes immediately
        store.appendStreamDelta("lo")
        store.appendStreamDelta(" world")
        XCTAssertEqual(store.streamingBuffer, "Hel")
        XCTAssertEqual(store.pendingStreamText, "Hello world")
        try await Task.sleep(nanoseconds: UInt64(AppStore.streamFlushInterval * 3 * 1_000_000_000))
        XCTAssertEqual(store.streamingBuffer, "Hello world")
    }
}
