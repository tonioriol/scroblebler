import Foundation

extension URLSession {
    /// `data(for:)` with one log line per request. The query and body are left out: they can carry login keys.
    func loggedData(for request: URLRequest) async throws -> (Data, URLResponse) {
        let started = Date()
        let name = "\(request.httpMethod ?? "GET") \(request.url?.host ?? "")\(request.url?.path ?? "")"
        func elapsed() -> String { "\(Int(Date().timeIntervalSince(started) * 1000)) ms" }

        do {
            let (data, response) = try await data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            let line = "\(name): HTTP \(status), \(data.count) bytes, \(elapsed())"
            if status >= 400 {
                Logger.error(line, log: Logger.network)
            } else {
                Logger.debug(line, log: Logger.network)
            }
            return (data, response)
        } catch {
            let nsError = error as NSError
            Logger.error("\(name): \(nsError.domain) \(nsError.code), \(error.localizedDescription), \(elapsed())", log: Logger.network)
            throw error
        }
    }

    func loggedData(from url: URL) async throws -> (Data, URLResponse) {
        try await loggedData(for: URLRequest(url: url))
    }
}
