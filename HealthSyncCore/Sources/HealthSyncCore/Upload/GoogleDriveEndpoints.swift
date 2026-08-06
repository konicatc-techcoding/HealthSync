import Foundation

/// Google Drive v3 端點的請求組裝與回應解析。全部是純函式，CI 可測。
///
/// 只涵蓋上傳流程需要的最小集合：資料夾與檔案的名稱搜尋、建立資料夾、
/// multipart 建檔、media 更新。不做下載與雙向同步。
public enum GoogleDriveEndpoints {
    static let filesEndpoint = URL(string: "https://www.googleapis.com/drive/v3/files")!
    static let uploadEndpoint = URL(string: "https://www.googleapis.com/upload/drive/v3/files")!

    /// Drive 上的資料夾名稱：「我的雲端硬碟」下單層。
    public static let folderName = "HealthSync"
    static let folderMIMEType = "application/vnd.google-apps.folder"
    /// multipart 的分隔字串。固定值：它只需要不出現在內容裡，不需要不可預測。
    static let boundary = "healthsync-multipart-boundary"

    // MARK: - 請求組裝

    /// 在「我的雲端硬碟」根層搜尋同名資料夾。
    public static func folderSearchRequest(accessToken: String) -> URLRequest {
        searchRequest(
            query: "name = '\(folderName)' and mimeType = '\(folderMIMEType)' and 'root' in parents and trashed = false",
            accessToken: accessToken
        )
    }

    /// 建立資料夾。
    public static func folderCreateRequest(accessToken: String) -> URLRequest {
        var request = URLRequest(url: filesEndpoint.appending(queryItems: [URLQueryItem(name: "fields", value: "id")]))
        request.httpMethod = "POST"
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json; charset=UTF-8", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: [
            "name": folderName,
            "mimeType": folderMIMEType,
            "parents": ["root"]
        ])
        return request
    }

    /// 在資料夾內以檔名搜尋 daily 檔。
    public static func fileSearchRequest(fileName: String, folderID: String, accessToken: String) -> URLRequest {
        searchRequest(
            query: "name = '\(fileName)' and '\(folderID)' in parents and trashed = false",
            accessToken: accessToken
        )
    }

    /// multipart 建檔：metadata 與內容一次送出。
    public static func fileCreateRequest(
        fileName: String,
        folderID: String,
        content: Data,
        accessToken: String
    ) -> URLRequest {
        var request = URLRequest(url: uploadEndpoint.appending(queryItems: [
            URLQueryItem(name: "uploadType", value: "multipart"),
            URLQueryItem(name: "fields", value: "id")
        ]))
        request.httpMethod = "POST"
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("multipart/related; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")

        let metadata = (try? JSONSerialization.data(withJSONObject: [
            "name": fileName,
            "parents": [folderID]
        ])) ?? Data()

        var body = Data()
        body.append(Data("--\(boundary)\r\nContent-Type: application/json; charset=UTF-8\r\n\r\n".utf8))
        body.append(metadata)
        body.append(Data("\r\n--\(boundary)\r\nContent-Type: application/json\r\n\r\n".utf8))
        body.append(content)
        body.append(Data("\r\n--\(boundary)--".utf8))
        request.httpBody = body
        return request
    }

    /// media 更新：內容整份覆寫既有檔案，檔名與位置不動。
    public static func fileUpdateRequest(fileID: String, content: Data, accessToken: String) -> URLRequest {
        var request = URLRequest(
            url: URL(string: "\(uploadEndpoint.absoluteString)/\(fileID)")!
                .appending(queryItems: [
                    URLQueryItem(name: "uploadType", value: "media"),
                    URLQueryItem(name: "fields", value: "id")
                ])
        )
        request.httpMethod = "PATCH"
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = content
        return request
    }

    // MARK: - 回應解析

    /// 建立／更新回應的 file ID。
    public static func parseFileID(data: Data, statusCode: Int) throws -> String {
        try ensureSuccess(statusCode: statusCode, data: data)
        guard let body = try? JSONDecoder().decode(FileBody.self, from: data) else {
            throw GoogleDriveError.malformedResponse("回應缺 id：\(String(decoding: data, as: UTF8.self))")
        }
        return body.id
    }

    /// 搜尋回應的第一個 file ID；沒有命中時為 `nil`。
    public static func parseFirstSearchHit(data: Data, statusCode: Int) throws -> String? {
        try ensureSuccess(statusCode: statusCode, data: data)
        guard let body = try? JSONDecoder().decode(SearchBody.self, from: data) else {
            throw GoogleDriveError.malformedResponse("搜尋回應無法解碼：\(String(decoding: data, as: UTF8.self))")
        }
        return body.files.first?.id
    }

    private static func ensureSuccess(statusCode: Int, data: Data) throws {
        switch statusCode {
        case 200...299:
            return
        case 404:
            // 快取的 ID 指向已被刪掉的東西：呼叫端據此丟棄快取、走搜尋→建立回復。
            throw GoogleDriveError.notFound
        default:
            throw GoogleDriveError.requestFailed(
                statusCode: statusCode,
                message: String(decoding: data, as: UTF8.self)
            )
        }
    }

    private static func searchRequest(query: String, accessToken: String) -> URLRequest {
        var request = URLRequest(url: filesEndpoint.appending(queryItems: [
            URLQueryItem(name: "q", value: query),
            URLQueryItem(name: "fields", value: "files(id, name)")
        ]))
        request.httpMethod = "GET"
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        return request
    }

    private struct FileBody: Decodable {
        let id: String
    }

    private struct SearchBody: Decodable {
        struct File: Decodable {
            let id: String
        }

        let files: [File]
    }
}

/// Drive 請求的錯誤。
public enum GoogleDriveError: Error, Equatable {
    /// 快取的 folder／file ID 已失效（404）。
    case notFound
    /// 其他非預期的錯誤狀態。
    case requestFailed(statusCode: Int, message: String)
    case malformedResponse(String)
}
