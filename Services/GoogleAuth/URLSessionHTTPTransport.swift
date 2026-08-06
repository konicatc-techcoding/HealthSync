import Foundation
import HealthSyncCore

/// `HTTPTransporting` 的 URLSession 實作。Core 組請求、這裡只負責送出。
struct URLSessionHTTPTransport: HTTPTransporting {
    func send(_ request: URLRequest) async throws -> (data: Data, statusCode: Int) {
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw URLError(.badServerResponse)
        }
        return (data, http.statusCode)
    }
}
