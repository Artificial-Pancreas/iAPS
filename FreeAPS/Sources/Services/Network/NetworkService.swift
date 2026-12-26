import Combine
import Foundation

enum NetworkError: Error, LocalizedError {
    case badStatusCode(HTTPResponseStatus, String?)
    case networkError

    var errorDescription: String? {
        switch self {
        case let .badStatusCode(code, _):
            return code.reasonPhrase
        case .networkError:
            return "Network error"
        }
    }

    var errorBody: String? {
        switch self {
        case let .badStatusCode(_, body):
            return body
        case .networkError:
            return nil
        }
    }
}

struct NetworkService {
    func run(_ request: URLRequest) -> AnyPublisher<Data, Error> {
        //    debug(.nightscout, "\(request.httpMethod!)  ***\(request.url!.path)\(request.url!.query.map { "?" + $0 } ?? "")")
        URLSession.shared
            .dataTaskPublisher(for: request)
            .tryMap { data, response in
                let code = (response as! HTTPURLResponse).statusCode
                guard 200 ..< 300 ~= code else {
                    let body = String(data: data, encoding: .utf8)
                    if let body = body {
                        debug(
                            .service,
                            "network client error response for \(request.httpMethod!) \(request.url?.path ?? "--") - " +
                                "status: \(code), body: \(Self.logExcerpt(body))"
                        )
                    }
                    throw NetworkError.badStatusCode(.init(statusCode: code), body)
                }
                return data
            }
            .eraseToAnyPublisher()
    }

    private func withRetry<T>(count: Int, _ operation: () async throws -> T) async throws -> T {
        var lastError: Error?
        for _ in 0 ... count {
            do { return try await operation() } catch { lastError = error }
        }
        throw lastError!
    }

    func runAsync(_ request: URLRequest, retries: Int = 1) async throws -> Data {
        let span = Signpost.begin("network", "\(request.httpMethod ?? "?") \(request.url?.path ?? "?")")
        defer { span.end() }
        let (data, response) = try await withRetry(count: retries) {
            try await URLSession.shared.data(for: request)
        }
        guard let code = (response as? HTTPURLResponse)?.statusCode else {
            throw NetworkError.networkError
        }
        guard 200 ..< 300 ~= code else {
            let body = String(data: data, encoding: .utf8)
            if let body = body {
                debug(
                    .service,
                    "network client error response for \(request.httpMethod!) \(request.url?.path ?? "--") - " +
                        "status: \(code), body: \(Self.logExcerpt(body))"
                )
            }
            throw NetworkError.badStatusCode(.init(statusCode: code), body)
        }
        return data
    }

    /// Longest part of a failed response's body that goes into the log.
    static let logExcerptLength = 500

    /// What the log keeps of a failed response's body. The thrown error still carries the whole body.
    ///
    /// A server that is down, unpaid or misconfigured answers every request with the same HTML error page,
    /// and writing it out in full on each retry fills the log (hundreds of MB on some days). An HTML page
    /// is reduced to its title; any other body (JSON, plain text) is cut to its first `logExcerptLength`
    /// characters, on one line.
    static func logExcerpt(_ body: String) -> String {
        let top = String(body.prefix(4000))
        let lowered = top.lowercased()
        if lowered.contains("<html") || lowered.contains("<!doctype") {
            var title = ""
            if let open = top.range(of: "<title", options: .caseInsensitive),
               let start = top.range(of: ">", range: open.upperBound ..< top.endIndex),
               let end = top.range(of: "</title", options: .caseInsensitive, range: start.upperBound ..< top.endIndex)
            {
                title = oneLine(String(top[start.upperBound ..< end.lowerBound].prefix(150)))
            }
            return "HTML page" + (title.isEmpty ? "" : " \"\(title)\"") + " (\(body.utf8.count) bytes not logged)"
        }
        let excerpt = oneLine(String(body.prefix(logExcerptLength)))
        let rest = body.count - logExcerptLength
        return rest > 0 ? excerpt + " … (\(rest) more characters not logged)" : excerpt
    }

    private static func oneLine(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}
