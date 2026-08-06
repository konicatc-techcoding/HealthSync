import Foundation
import XCTest
@testable import HealthSyncCore

/// 記憶體版 token 保存。
private final class InMemoryTokenStore: GoogleTokenStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var tokens: GoogleTokens?

    init(tokens: GoogleTokens? = nil) {
        self.tokens = tokens
    }

    func load() throws -> GoogleTokens? { lock.withLock { tokens } }
    func save(_ new: GoogleTokens) throws { lock.withLock { tokens = new } }
    func clear() throws { lock.withLock { tokens = nil } }
}

/// 依序回放劇本的假傳輸，token 端點與 Drive 端點共用。
private actor ScriptedTransport: HTTPTransporting {
    struct Response {
        let statusCode: Int
        let body: String
    }

    private var responses: [Response]
    private(set) var requests: [URLRequest] = []

    init(responses: [Response] = []) {
        self.responses = responses
    }

    func send(_ request: URLRequest) async throws -> (data: Data, statusCode: Int) {
        requests.append(request)
        guard !responses.isEmpty else { throw URLError(.badServerResponse) }
        let response = responses.removeFirst()
        return (Data(response.body.utf8), response.statusCode)
    }
}

/// 什麼都讀不到的來源，供「同步後接上傳」的整合測試。
private struct EmptySource: HealthSampleSource {
    func requestReadAuthorization() async throws {}
    func hasCompletedAuthorizationRequest() async throws -> Bool { true }

    func readBatch(
        type: HealthSampleTypeIdentifier,
        since startDate: CalendarDate,
        until endDate: CalendarDate?,
        anchor: HealthQueryAnchor?,
        limit: Int
    ) async throws -> HealthSourceBatch {
        HealthSourceBatch(payload: .quantity([]), rawCount: 0, anchor: nil, hasMore: false)
    }
}

final class DriveUploaderTests: XCTestCase {
    private let taipei = SampleBuilder.taipei
    private let now = SampleBuilder.instant("2026-08-05T12:00:00+08:00")
    private var root: URL!
    private var store: FileHealthDataStore!

    override func setUpWithError() throws {
        try super.setUpWithError()
        root = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("healthsync-upload-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let now = now
        store = FileHealthDataStore(containerDirectory: root, timeZone: taipei, now: { now })
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
        try super.tearDownWithError()
    }

    private func uploader(
        transport: ScriptedTransport,
        tokens: GoogleTokens?
    ) -> DriveUploader {
        let now = now
        let auth = GoogleAuthSession(
            configuration: GoogleOAuthConfiguration(clientID: "123-abc.apps.googleusercontent.com"),
            store: InMemoryTokenStore(tokens: tokens),
            transport: transport,
            now: { now }
        )
        return DriveUploader(auth: auth, store: store, transport: transport)
    }

    private var freshTokens: GoogleTokens {
        GoogleTokens(accessToken: "at-1", refreshToken: "rt-1", expiresAt: now.addingTimeInterval(3600), email: "user@example.com")
    }

    private func writeDay(_ raw: String) async throws {
        try await store.writeDailySnapshot(SnapshotFixtures.emptyDay(raw))
    }

    private func url(of request: URLRequest?) -> String {
        request?.url?.absoluteString ?? ""
    }

    private func body(of request: URLRequest?) -> String {
        request?.httpBody.map { String(decoding: $0, as: UTF8.self) } ?? ""
    }

    // MARK: - 未連結（AC-1）

    func testUploadIsSkippedWhenNotLinked() async throws {
        try await writeDay("2026-08-03")
        let transport = ScriptedTransport()

        let outcome = await uploader(transport: transport, tokens: nil).uploadPendingDailyFiles()

        XCTAssertEqual(outcome, .skippedNotLinked)
        let sent = await transport.requests
        XCTAssertTrue(sent.isEmpty, "未連結不打任何請求")
        let pending = await store.loadSyncState().pendingUploads
        XCTAssertEqual(pending.map(\.description), ["2026-08-03"], "佇列原封不動")
    }

    // MARK: - 首輪：建資料夾、由舊到新建檔（AC-2、AC-4）

    func testFirstUploadCreatesTheFolderAndFilesOldestFirst() async throws {
        try await writeDay("2026-08-04")
        try await writeDay("2026-08-03")
        let transport = ScriptedTransport(responses: [
            .init(statusCode: 200, body: #"{"files":[]}"#),
            .init(statusCode: 200, body: #"{"id":"folder-1"}"#),
            .init(statusCode: 200, body: #"{"files":[]}"#),
            .init(statusCode: 200, body: #"{"id":"f-83"}"#),
            .init(statusCode: 200, body: #"{"files":[]}"#),
            .init(statusCode: 200, body: #"{"id":"f-84"}"#)
        ])

        let outcome = await uploader(transport: transport, tokens: freshTokens).uploadPendingDailyFiles()

        XCTAssertEqual(
            outcome,
            .finished(
                uploaded: [SnapshotFixtures.date("2026-08-03"), SnapshotFixtures.date("2026-08-04")],
                failed: [],
                needsRelink: false
            ),
            "由舊到新"
        )

        let state = await store.loadSyncState()
        XCTAssertEqual(state.pendingUploads, [], "全部成功時佇列歸零")
        XCTAssertEqual(state.driveFolderID, "folder-1", "folder ID 進快取")
        XCTAssertEqual(state.driveFileIDs, ["2026-08-03": "f-83", "2026-08-04": "f-84"], "file ID 進快取")

        let sent = await transport.requests
        XCTAssertEqual(sent.count, 6)
        XCTAssertTrue(url(of: sent[0]).contains("name%20%3D%20'HealthSync'"), "先以名稱搜尋資料夾")
        XCTAssertEqual(sent[0].value(forHTTPHeaderField: "Authorization"), "Bearer at-1")
        XCTAssertTrue(body(of: sent[1]).contains("vnd.google-apps.folder"), "沒找到才建立資料夾")
        XCTAssertTrue(url(of: sent[2]).contains("2026-08-03.json"), "舊的先傳")
        XCTAssertEqual(sent[3].value(forHTTPHeaderField: "Content-Type"), "multipart/related; boundary=healthsync-multipart-boundary")
        let multipart = body(of: sent[3])
        XCTAssertTrue(multipart.contains(#""name":"2026-08-03.json""#) || multipart.contains(#""name" : "2026-08-03.json""#))
        XCTAssertTrue(multipart.contains("folder-1"), "建檔掛在 HealthSync 資料夾下")
        XCTAssertTrue(multipart.contains(#""schema_version""#), "內容就是 daily JSON")
        XCTAssertTrue(url(of: sent[4]).contains("2026-08-04.json"))
    }

    // MARK: - Upsert（AC-3）

    func testACachedFileIDGoesStraightToUpdate() async throws {
        try await store.updateSyncState {
            $0.driveFolderID = "folder-1"
            $0.driveFileIDs["2026-08-04"] = "f-84"
        }
        try await writeDay("2026-08-04")
        let transport = ScriptedTransport(responses: [
            .init(statusCode: 200, body: #"{"id":"f-84"}"#)
        ])

        let outcome = await uploader(transport: transport, tokens: freshTokens).uploadPendingDailyFiles()

        XCTAssertEqual(outcome, .finished(uploaded: [SnapshotFixtures.date("2026-08-04")], failed: [], needsRelink: false))
        let sent = await transport.requests
        XCTAssertEqual(sent.count, 1, "有快取就不搜尋、不建立")
        XCTAssertEqual(sent[0].httpMethod, "PATCH")
        XCTAssertTrue(url(of: sent[0]).contains("files/f-84"))
        XCTAssertTrue(url(of: sent[0]).contains("uploadType=media"))
    }

    func testAMissingFileIDIsRecoveredBySearchInsteadOfDuplicating() async throws {
        try await store.updateSyncState { $0.driveFolderID = "folder-1" }
        try await writeDay("2026-08-04")
        let transport = ScriptedTransport(responses: [
            .init(statusCode: 200, body: #"{"files":[{"id":"f-84","name":"2026-08-04.json"}]}"#),
            .init(statusCode: 200, body: #"{"id":"f-84"}"#)
        ])

        _ = await uploader(transport: transport, tokens: freshTokens).uploadPendingDailyFiles()

        let sent = await transport.requests
        XCTAssertEqual(sent.map(\.httpMethod), ["GET", "PATCH"], "搜尋命中走更新，Drive 不出現同名第二份")
        let state = await store.loadSyncState()
        XCTAssertEqual(state.driveFileIDs["2026-08-04"], "f-84", "搜尋結果回填快取")
    }

    func testAStaleFileIDFallsBackToCreate() async throws {
        try await store.updateSyncState {
            $0.driveFolderID = "folder-1"
            $0.driveFileIDs["2026-08-04"] = "f-dead"
        }
        try await writeDay("2026-08-04")
        let transport = ScriptedTransport(responses: [
            .init(statusCode: 404, body: #"{"error":{"code":404}}"#),
            .init(statusCode: 200, body: #"{"id":"f-new"}"#)
        ])

        let outcome = await uploader(transport: transport, tokens: freshTokens).uploadPendingDailyFiles()

        XCTAssertEqual(outcome, .finished(uploaded: [SnapshotFixtures.date("2026-08-04")], failed: [], needsRelink: false))
        let sent = await transport.requests
        XCTAssertEqual(sent.map(\.httpMethod), ["PATCH", "POST"], "404 代表檔案已被刪，重建一份")
        let state = await store.loadSyncState()
        XCTAssertEqual(state.driveFileIDs["2026-08-04"], "f-new", "快取換成新 ID")
    }

    // MARK: - 單日失敗續傳（AC-4）

    func testASingleDayFailureContinuesWithTheRest() async throws {
        try await store.updateSyncState { $0.driveFolderID = "folder-1" }
        try await writeDay("2026-08-03")
        try await writeDay("2026-08-04")
        let transport = ScriptedTransport(responses: [
            .init(statusCode: 200, body: #"{"files":[]}"#),
            .init(statusCode: 500, body: "boom"),
            .init(statusCode: 200, body: #"{"files":[]}"#),
            .init(statusCode: 200, body: #"{"id":"f-84"}"#)
        ])

        let outcome = await uploader(transport: transport, tokens: freshTokens).uploadPendingDailyFiles()

        XCTAssertEqual(
            outcome,
            .finished(uploaded: [SnapshotFixtures.date("2026-08-04")], failed: [SnapshotFixtures.date("2026-08-03")], needsRelink: false)
        )
        let state = await store.loadSyncState()
        XCTAssertEqual(state.pendingUploads.map(\.description), ["2026-08-03"], "失敗的留佇列，成功的已退出")
        let log = await store.loadErrorLog()
        XCTAssertTrue(log.contains { $0.category == .upload }, "失敗要記入 error log")
    }

    // MARK: - 需重新連結（AC-5）

    func testAnInvalidGrantAbortsTheRoundAndKeepsTheQueue() async throws {
        try await writeDay("2026-08-03")
        try await writeDay("2026-08-04")
        // token 已過期，refresh 被拒 → 整輪中止。
        let expired = GoogleTokens(accessToken: "at-1", refreshToken: "rt-dead", expiresAt: now.addingTimeInterval(-10))
        let transport = ScriptedTransport(responses: [
            .init(statusCode: 400, body: #"{"error":"invalid_grant"}"#)
        ])

        let outcome = await uploader(transport: transport, tokens: expired).uploadPendingDailyFiles()

        XCTAssertEqual(outcome, .finished(uploaded: [], failed: [], needsRelink: true))
        let pending = await store.loadSyncState().pendingUploads
        XCTAssertEqual(pending.map(\.description), ["2026-08-03", "2026-08-04"], "佇列保持原樣，等重新連結")
    }

    // MARK: - 佇列先行、檔案缺席

    func testAQueuedDateWithoutAFileIsDequeuedNotUploaded() async throws {
        // 只排隊、不寫檔：模擬排隊與寫檔之間被中斷。
        try await store.updateSyncState { $0.pendingUploads = [SnapshotFixtures.date("2026-08-05")] }
        let transport = ScriptedTransport()

        let outcome = await uploader(transport: transport, tokens: freshTokens).uploadPendingDailyFiles()

        XCTAssertEqual(outcome, .finished(uploaded: [], failed: [], needsRelink: false))
        let sent = await transport.requests
        XCTAssertTrue(sent.isEmpty, "沒有東西可傳就不打請求")
        let state = await store.loadSyncState()
        XCTAssertEqual(state.pendingUploads, [], "退出佇列讓流程繼續")
        let log = await store.loadErrorLog()
        XCTAssertTrue(log.contains { $0.category == .upload })
    }

    // MARK: - 同步後接上傳（AC-1、AC-6）

    func testSyncRunsTheUploadAfterASuccessfulPass() async throws {
        try await writeDay("2026-08-03")
        try await writeDay("2026-08-04")
        let transport = ScriptedTransport(responses: [
            .init(statusCode: 200, body: #"{"files":[]}"#),
            .init(statusCode: 200, body: #"{"id":"folder-1"}"#),
            .init(statusCode: 200, body: #"{"files":[]}"#),
            .init(statusCode: 200, body: #"{"id":"f-83"}"#),
            .init(statusCode: 200, body: #"{"files":[]}"#),
            .init(statusCode: 200, body: #"{"id":"f-84"}"#)
        ])
        let now = now
        let coordinator = SyncCoordinator(
            reader: HealthSampleReader(source: EmptySource(), timeZone: taipei, now: { now }),
            store: store,
            uploader: uploader(transport: transport, tokens: freshTokens),
            timeZone: taipei,
            now: { now }
        )

        let summary = try await coordinator.sync()

        XCTAssertEqual(
            summary.upload,
            .finished(
                uploaded: [SnapshotFixtures.date("2026-08-03"), SnapshotFixtures.date("2026-08-04")],
                failed: [],
                needsRelink: false
            )
        )
        XCTAssertEqual(summary.pendingUploadCount, 0, "摘要的佇列長度是上傳後的")
    }
}
