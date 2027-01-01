import Combine
import Foundation

enum NetworkError: Error, LocalizedError {
    case badStatusCode(HTTPResponseStatus, String?)

    var errorDescription: String? {
        switch self {
        case let .badStatusCode(code, _):
            return code.reasonPhrase
        }
    }

    var errorBody: String? {
        switch self {
        case let .badStatusCode(_, body):
            return body
        }
    }
}

/// Remembers whether the user's Nightscout site has been refusing every request, so Home can tell the
/// user, at most once a day, when it keeps doing so. The notice names the status the site answered
/// with most often during the streak, and that status decides how long the streak must be; one stray
/// answer of another kind changes neither. Only answers from the configured
/// Nightscout host count; requests to other hosts (open-iaps.app statistics, logs, backups) are
/// ignored. Thread-safe: requests complete on background queues.
final class NightscoutHealth {
    static let shared = NightscoutHealth()

    struct Notice: Equatable {
        let status: Int
        let failingSince: Date
    }

    private enum Key {
        static let host = "iAPS.nightscoutHealth.host"
        static let firstFailureAt = "iAPS.nightscoutHealth.firstFailureAt"
        static let lastFailureAt = "iAPS.nightscoutHealth.lastFailureAt"
        static let lastStatus = "iAPS.nightscoutHealth.lastStatus"
        static let statusCounts = "iAPS.nightscoutHealth.statusCounts"
        static let lastNoticeAt = "iAPS.nightscoutHealth.lastNoticeAt"
    }

    /// How long the site must have refused everything before the user is told. A rejection that will
    /// not go away by itself (unpaid plan, wrong secret, wrong address) is reported after an hour; an
    /// error on the site's side (5xx, certificate or tunnel errors) may be an outage, so it gets longer.
    private static func streakLength(status: Int) -> TimeInterval {
        (400 ..< 500).contains(status) ? 60 * 60 : 6 * 60 * 60
    }

    private static let stillFailingWithin: TimeInterval = 2 * 60 * 60
    private static let noticeInterval: TimeInterval = 24 * 60 * 60

    private let lock = NSLock()
    private let defaults = UserDefaults.standard
    private var host: String?
    private var firstFailureAt: Date?
    private var lastFailureAt: Date?
    private var lastStatus = 0
    /// How often each status was answered during the current streak.
    private var statusCounts: [Int: Int] = [:]

    private init() {
        let defaults = UserDefaults.standard
        host = defaults.string(forKey: Key.host)
        firstFailureAt = defaults.object(forKey: Key.firstFailureAt) as? Date
        lastFailureAt = defaults.object(forKey: Key.lastFailureAt) as? Date
        lastStatus = defaults.integer(forKey: Key.lastStatus)
        if let stored = defaults.dictionary(forKey: Key.statusCounts) as? [String: Int] {
            for (status, count) in stored {
                if let status = Int(status) { statusCounts[status] = count }
            }
        }
    }

    /// The host of the Nightscout URL saved in iAPS, nil when none is saved. A removed or changed
    /// site clears the failure streak.
    func siteConfigured(host newHost: String?) {
        lock.lock()
        defer { lock.unlock() }
        guard newHost != host else { return }
        host = newHost
        if let newHost = newHost {
            defaults.set(newHost, forKey: Key.host)
        } else {
            defaults.removeObject(forKey: Key.host)
        }
        clearStreak()
    }

    /// An HTTP answer for a request to `requestHost`. 2xx clears the streak, 4xx/5xx opens or
    /// extends it; answers from any other host than the configured Nightscout site are ignored.
    func record(host requestHost: String?, statusCode: Int) {
        lock.lock()
        defer { lock.unlock() }
        guard let siteHost = host, let requestHost = requestHost,
              requestHost.caseInsensitiveCompare(siteHost) == .orderedSame
        else { return }
        if 200 ..< 300 ~= statusCode {
            if firstFailureAt != nil {
                clearStreak()
            }
        } else if statusCode >= 400 {
            let now = Date()
            if firstFailureAt == nil {
                firstFailureAt = now
                defaults.set(now, forKey: Key.firstFailureAt)
            }
            lastFailureAt = now
            lastStatus = statusCode
            statusCounts[statusCode, default: 0] += 1
            defaults.set(now, forKey: Key.lastFailureAt)
            defaults.set(statusCode, forKey: Key.lastStatus)
            defaults.set(
                Dictionary(uniqueKeysWithValues: statusCounts.map { (String($0.key), $0.value) }),
                forKey: Key.statusCounts
            )
        }
    }

    /// The status answered most often during the streak; the latest one wins a tie. Caller holds `lock`.
    private var dominantStatus: Int {
        guard let most = statusCounts.values.max() else { return lastStatus }
        if statusCounts[lastStatus] == most { return lastStatus }
        return statusCounts.filter { $0.value == most }.keys.min() ?? lastStatus
    }

    /// Non-nil when the site has refused everything for long enough (see streakLength, for the status it
    /// answered with most often), still did so within the last 2 hours, and no notice was shown in the
    /// last 24 hours.
    func dueNotice(now: Date = Date()) -> Notice? {
        lock.lock()
        defer { lock.unlock() }
        let status = dominantStatus
        guard let first = firstFailureAt, let last = lastFailureAt,
              now.timeIntervalSince(first) >= Self.streakLength(status: status),
              now.timeIntervalSince(last) <= Self.stillFailingWithin
        else { return nil }
        if let shown = defaults.object(forKey: Key.lastNoticeAt) as? Date,
           now.timeIntervalSince(shown) < Self.noticeInterval
        {
            return nil
        }
        return Notice(status: status, failingSince: first)
    }

    /// Either button of the notice: not again for 24 hours.
    func noticeAcknowledged() {
        defaults.set(Date(), forKey: Key.lastNoticeAt)
    }

    /// Caller holds `lock`.
    private func clearStreak() {
        firstFailureAt = nil
        lastFailureAt = nil
        lastStatus = 0
        statusCounts = [:]
        defaults.removeObject(forKey: Key.statusCounts)
        defaults.removeObject(forKey: Key.firstFailureAt)
        defaults.removeObject(forKey: Key.lastFailureAt)
        defaults.removeObject(forKey: Key.lastStatus)
    }
}

struct NetworkService {
    func run(_ request: URLRequest) -> AnyPublisher<Data, Error> {
        //    debug(.nightscout, "\(request.httpMethod!)  ***\(request.url!.path)\(request.url!.query.map { "?" + $0 } ?? "")")
        URLSession.shared
            .dataTaskPublisher(for: request)
            .tryMap { data, response in
                let code = (response as! HTTPURLResponse).statusCode
                // Every HTTP answer passes here; the tracker keeps only those from the user's own
                // Nightscout host. Transport errors (offline, timeout) never reach this closure.
                NightscoutHealth.shared.record(host: request.url?.host, statusCode: code)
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
