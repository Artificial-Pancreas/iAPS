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
/// user, at most once a day, when it keeps doing so. Only answers from the configured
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

    private init() {
        let defaults = UserDefaults.standard
        host = defaults.string(forKey: Key.host)
        firstFailureAt = defaults.object(forKey: Key.firstFailureAt) as? Date
        lastFailureAt = defaults.object(forKey: Key.lastFailureAt) as? Date
        lastStatus = defaults.integer(forKey: Key.lastStatus)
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
            defaults.set(now, forKey: Key.lastFailureAt)
            defaults.set(statusCode, forKey: Key.lastStatus)
        }
    }

    /// Non-nil when the site has refused everything for long enough (see streakLength), still did so within the
    /// last 2 hours, and no notice was shown in the last 24 hours.
    func dueNotice(now: Date = Date()) -> Notice? {
        lock.lock()
        defer { lock.unlock() }
        guard let first = firstFailureAt, let last = lastFailureAt,
              now.timeIntervalSince(first) >= Self.streakLength(status: lastStatus),
              now.timeIntervalSince(last) <= Self.stillFailingWithin
        else { return nil }
        if let shown = defaults.object(forKey: Key.lastNoticeAt) as? Date,
           now.timeIntervalSince(shown) < Self.noticeInterval
        {
            return nil
        }
        return Notice(status: lastStatus, failingSince: first)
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
                            "network client error response for \(request.httpMethod!) \(request.url?.path ?? "--") - status: \(code), body: \(body)"
                        )
                    }
                    throw NetworkError.badStatusCode(.init(statusCode: code), body)
                }
                return data
            }
            .eraseToAnyPublisher()
    }
}
