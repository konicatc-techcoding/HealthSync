import Foundation

/// 一輪上傳的結果。
public enum DriveUploadOutcome: Sendable, Hashable {
    /// 未連結 Google 帳號，整輪跳過；同步本身不受影響。
    case skippedNotLinked
    /// 跑過上傳。`needsRelink` 為 true 代表 refresh token 已失效、
    /// 本輪被中止，剩下的日期原封留在佇列。
    case finished(uploaded: [CalendarDate], failed: [CalendarDate], needsRelink: Bool)
}

/// 把 `pending_uploads` 消化到 Drive 的上傳協調者。
///
/// 是 actor：上傳跟在同步後面單線跑，兩輪上傳不該交錯改 file ID 快取。
/// Drive 結構是「我的雲端硬碟」下單層 `HealthSync/`，檔名 `YYYY-MM-DD.json`；
/// folder／file ID 快取在 `sync_state`，遺失以名稱搜尋重建，
/// 所以同一天永遠是更新既有檔案，Drive 不會出現同名第二份。
public actor DriveUploader {
    private let auth: GoogleAuthSession
    private let store: any HealthDataStoring
    private let transport: any HTTPTransporting

    public init(
        auth: GoogleAuthSession,
        store: any HealthDataStoring,
        transport: any HTTPTransporting
    ) {
        self.auth = auth
        self.store = store
        self.transport = transport
    }

    /// 由舊到新消化整個待上傳佇列。
    ///
    /// 單日粒度：每成功一天立刻 `markUploadCompleted`，某天失敗記錄後續傳
    /// 其他天——一天的網路失敗不該把整個佇列卡死。唯一的中止條件是
    /// token 判定需要重新連結（invalid_grant）：沒有身分，續傳只是重複失敗。
    public func uploadPendingDailyFiles() async -> DriveUploadOutcome {
        guard await auth.isLinked() else { return .skippedNotLinked }

        let pending = await store.loadSyncState().pendingUploads.sorted()
        var uploaded: [CalendarDate] = []
        var failed: [CalendarDate] = []

        for date in pending {
            do {
                if try await upload(date: date) == .uploaded {
                    uploaded.append(date)
                }
            } catch GoogleAuthError.reauthorizationRequired {
                // 授權死了：中止本輪，剩下的日期留在佇列等重新連結。
                return .finished(uploaded: uploaded, failed: failed, needsRelink: true)
            } catch {
                failed.append(date)
                await store.recordError(category: .upload, message: "\(date) 上傳失敗：\(error)")
            }
        }
        return .finished(uploaded: uploaded, failed: failed, needsRelink: false)
    }

    // MARK: - 單日上傳

    private enum DayResult {
        case uploaded
        /// 檔案缺席、只退出佇列——沒有東西真的上了 Drive，摘要不算它成功。
        case dequeuedMissingFile
    }

    private func upload(date: CalendarDate) async throws -> DayResult {
        guard let snapshot = try await store.readDailySnapshot(for: date) else {
            // 佇列先行、檔案缺席：排隊與寫檔之間被中斷過。這一天沒有東西可傳，
            // 退出佇列讓流程繼續；資料若真的存在，下一次重算會把它帶回來。
            await store.recordError(category: .upload, message: "\(date) 在佇列中但 daily 檔不存在，已退出佇列")
            try await store.markUploadCompleted(for: date)
            return .dequeuedMissingFile
        }
        let content = try HealthJSON.encode(snapshot)
        let fileName = "\(date).json"

        // 每一天都重新要一次 token：未過期時是純本地讀取，
        // 過期時剛好換新——長佇列傳到一半 token 過期不該讓後半全滅。
        let accessToken = try await auth.validAccessToken()
        let folderID = try await ensureFolderID(accessToken: accessToken)

        let fileID: String
        if let cached = await store.loadSyncState().driveFileIDs[date.description] {
            fileID = cached
        } else if let found = try await send(
            GoogleDriveEndpoints.fileSearchRequest(fileName: fileName, folderID: folderID, accessToken: accessToken),
            parse: GoogleDriveEndpoints.parseFirstSearchHit
        ) {
            fileID = found
        } else {
            let created = try await send(
                GoogleDriveEndpoints.fileCreateRequest(
                    fileName: fileName,
                    folderID: folderID,
                    content: content,
                    accessToken: accessToken
                ),
                parse: GoogleDriveEndpoints.parseFileID
            )
            try await finishUpload(date: date, fileID: created)
            return .uploaded
        }

        do {
            _ = try await send(
                GoogleDriveEndpoints.fileUpdateRequest(fileID: fileID, content: content, accessToken: accessToken),
                parse: GoogleDriveEndpoints.parseFileID
            )
            try await finishUpload(date: date, fileID: fileID)
        } catch GoogleDriveError.notFound {
            // 快取或搜尋到的 ID 已失效（檔案在 Drive 端被刪）：丟棄快取重建一份。
            try await store.updateSyncState { $0.driveFileIDs[date.description] = nil }
            let created = try await send(
                GoogleDriveEndpoints.fileCreateRequest(
                    fileName: fileName,
                    folderID: folderID,
                    content: content,
                    accessToken: accessToken
                ),
                parse: GoogleDriveEndpoints.parseFileID
            )
            try await finishUpload(date: date, fileID: created)
        }
        return .uploaded
    }

    /// 成功的收尾：快取 file ID、退出佇列。順序無所謂——兩者都冪等，
    /// 中間被中斷頂多讓那天再傳一次 update。
    private func finishUpload(date: CalendarDate, fileID: String) async throws {
        try await store.updateSyncState { $0.driveFileIDs[date.description] = fileID }
        try await store.markUploadCompleted(for: date)
    }

    /// 資料夾 ID：快取 → 名稱搜尋 → 建立，找到就回寫快取。
    private func ensureFolderID(accessToken: String) async throws -> String {
        if let cached = await store.loadSyncState().driveFolderID {
            return cached
        }
        let folderID: String
        if let found = try await send(
            GoogleDriveEndpoints.folderSearchRequest(accessToken: accessToken),
            parse: GoogleDriveEndpoints.parseFirstSearchHit
        ) {
            folderID = found
        } else {
            folderID = try await send(
                GoogleDriveEndpoints.folderCreateRequest(accessToken: accessToken),
                parse: GoogleDriveEndpoints.parseFileID
            )
        }
        try await store.updateSyncState { $0.driveFolderID = folderID }
        return folderID
    }

    private func send<Value>(
        _ request: URLRequest,
        parse: (Data, Int) throws -> Value
    ) async throws -> Value {
        let (data, statusCode) = try await transport.send(request)
        return try parse(data, statusCode)
    }
}
