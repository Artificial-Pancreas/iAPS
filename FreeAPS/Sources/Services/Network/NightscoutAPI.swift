import CommonCrypto
import Foundation
import NightscoutKit

actor NightscoutAPI {
    private let url: URL
    private let secret: String?

    private let service = NetworkService()

    private let nightscoutClient: NightscoutClient

    init(url: URL, secret: String? = nil) {
        self.url = url
        self.secret = secret?.nonEmpty
        nightscoutClient = NightscoutClient(siteURL: url, apiSecret: secret)
    }

    private enum Config {
        static let uploadEntriesPath = "/api/v1/entries.json"
        static let treatmentsPath = "/api/v1/treatments.json"
        static let statusPath = "/api/v1/devicestatus.json"
        static let profilePath = "/api/v1/profile.json"
        /// the profile history: unlike `/profile`, it applies `find` (by `startDate`) and `count`
        static let profilesPath = "/api/v1/profiles.json"
        /// treatments per page of the insulin backfill (the server's default with a `find`)
        static let treatmentsPageSize = 1000
        /// profile documents per page of the insulin backfill
        static let profilesPageSize = 1000
        static let retryCount = 2
        static let timeout: TimeInterval = 60
    }
}

extension GlucoseEntry: @retroactive @unchecked Sendable {}

extension NightscoutAPI {
    func checkConnection() async throws {
        struct Check: Codable, Equatable {
            var eventType = "Note"
            var enteredBy = "iAPS"
            var notes = "iAPS connected"
        }

        if secret != nil {
            try await sendPostRequest(Config.treatmentsPath, payload: Check())
        } else {
            _ = try await sendGetRequest(Config.treatmentsPath)
        }
    }

    /// One page of glucose entries, newest first: at most 500, the newest ones in the interval.
    func fetchGlucose(dateInterval: DateInterval) async throws -> [GlucoseEntry] {
        try await withCheckedThrowingContinuation { continuation in
            nightscoutClient.fetchGlucose(dateInterval: dateInterval, maxCount: 500) { result in
                switch result {
                case let .success(entries):
                    continuation.resume(returning: entries)
                case let .failure(error):
                    warning(.nightscout, "Glucose fetching error: \(error.localizedDescription)")
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    func fetchCarbs(sinceDate: Date? = nil) async -> [CarbsEntry] {
        var queryItems = [
            URLQueryItem(name: "find[carbs][$exists]", value: "true"),
            URLQueryItem(
                name: "find[enteredBy][$ne]",
                value: CarbsEntry.manual.addingPercentEncoding(withAllowedCharacters: .urlHostAllowed)
            ),
            URLQueryItem(
                name: "find[enteredBy][$ne]",
                value: CarbsEntry.watch.addingPercentEncoding(withAllowedCharacters: .urlHostAllowed)
            ),
            URLQueryItem(
                name: "find[enteredBy][$ne]",
                value: CarbsEntry.shortcut.addingPercentEncoding(withAllowedCharacters: .urlHostAllowed)
            ),
            URLQueryItem(
                name: "find[enteredBy][$ne]",
                value: NigtscoutTreatment.local.addingPercentEncoding(withAllowedCharacters: .urlHostAllowed)
            ),
            URLQueryItem(
                name: "find[enteredBy][$ne]",
                value: NigtscoutTreatment.trio.addingPercentEncoding(withAllowedCharacters: .urlHostAllowed)
            )
        ]
        if let date = sinceDate {
            let dateItem = URLQueryItem(
                name: "find[created_at][$gt]",
                value: date.formatted(.iso8601WithFractionalSeconds)
            )
            queryItems.append(dateItem)
        }

        do {
            let downloaded = try await sendGetRequest(
                Config.treatmentsPath,
                query: queryItems,
                as: [LossyCarbsEntry].self,
                allowsConstrainedNetworkAccess: false
            )
            let carbs = downloaded.compactMap(\.entry)
            if carbs.count < downloaded.count {
                warning(.nightscout, "Carbs fetching: \(downloaded.count - carbs.count) treatments could not be read")
            }
            return carbs
        } catch {
            warning(.nightscout, "Carbs fetching error: \(error.localizedDescription)")
            return []
        }
    }

    func deleteManualGlucose(at date: Date) async throws {
        let queryItems = [
            URLQueryItem(name: "find[type][$eq]", value: "mbg"),
            URLQueryItem(
                name: "find[dateString][$eq]",
                value: date.truncatedToSecond.formatted(.iso8601WithFractionalSeconds)
            )
        ]

        try await sendDeleteRequest(Config.uploadEntriesPath, query: queryItems, allowsConstrainedNetworkAccess: false)
    }

    func deleteInsulin(at date: Date) async throws {
        let queryItems = [
            URLQueryItem(name: "find[bolus][$exists]", value: "true"),
            URLQueryItem(
                name: "find[created_at][$eq]",
                value: date.truncatedToSecond.formatted(.iso8601WithFractionalSeconds)
            )
        ]

        try await sendDeleteRequest(Config.treatmentsPath, query: queryItems, allowsConstrainedNetworkAccess: false)
    }

    func deleteTreatment(_ treatment: NigtscoutTreatment) async throws {
        try await deleteTreatment(eventType: treatment.eventType, at: treatment.createdAt)
    }

    func deleteTreatment(eventType: EventType, at createdAt: Date) async throws {
        let queryItems = [
            URLQueryItem(name: "find[eventType][$eq]", value: eventType.rawValue),
            URLQueryItem(
                name: "find[created_at][$eq]",
                value: createdAt.truncatedToSecond.formatted(.iso8601WithFractionalSeconds)
            )
        ]
        try await sendDeleteRequest(Config.treatmentsPath, query: queryItems, allowsConstrainedNetworkAccess: false)
    }

    func fetchTempTargets(sinceDate: Date? = nil) async -> [TempTarget] {
        var queryItems = [
            URLQueryItem(name: "find[eventType]", value: "Temporary+Target"),
            URLQueryItem(
                name: "find[enteredBy][$ne]",
                value: TempTarget.manual.addingPercentEncoding(withAllowedCharacters: .urlHostAllowed)
            ),
            URLQueryItem(
                name: "find[enteredBy][$ne]",
                value: NigtscoutTreatment.local.addingPercentEncoding(withAllowedCharacters: .urlHostAllowed)
            ),
            URLQueryItem(name: "find[duration][$exists]", value: "true")
        ]
        if let date = sinceDate {
            let dateItem = URLQueryItem(
                name: "find[created_at][$gt]",
                value: date.formatted(.iso8601WithFractionalSeconds)
            )
            queryItems.append(dateItem)
        }

        do {
            return try await sendGetRequest(
                Config.treatmentsPath,
                query: queryItems,
                as: [TempTarget].self,
                allowsConstrainedNetworkAccess: false
            )
        } catch {
            warning(.nightscout, "TempTarget fetching error: \(error.localizedDescription)")
            return []
        }
    }

    func fetchAnnouncement(sinceDate: Date? = nil) async -> [Announcement] {
        var queryItems = [
            URLQueryItem(name: "find[eventType]", value: "Announcement"),
            URLQueryItem(
                name: "find[enteredBy]",
                value: Announcement.remote.addingPercentEncoding(withAllowedCharacters: .urlHostAllowed)
            )
        ]
        if let date = sinceDate {
            let dateItem = URLQueryItem(
                name: "find[created_at][$gte]",
                value: date.formatted(.iso8601WithFractionalSeconds)
            )
            queryItems.append(dateItem)
        }

        do {
            return try await sendGetRequest(
                Config.treatmentsPath,
                query: queryItems,
                as: [Announcement].self,
                allowsConstrainedNetworkAccess: false
            )
        } catch {
            warning(.nightscout, "Announcement fetching error: \(error.localizedDescription)")
            return []
        }
    }

    func deleteAnnouncements() async throws {
        let queryItems = [
            URLQueryItem(name: "find[eventType]", value: "Announcement"),
            URLQueryItem(
                name: "find[created_at][$gte]",
                value: Date.now.formatted(.iso8601WithFractionalSeconds)
            )
        ]

        try await sendDeleteRequest(Config.treatmentsPath, query: queryItems, allowsConstrainedNetworkAccess: false)
    }

    func deleteNSoverride() async throws {
        let queryItems = [
            URLQueryItem(name: "find[eventType]", value: "Exercise"),
            URLQueryItem(name: "count", value: "\(1)"), // Delete latest
            URLQueryItem(name: "find[enteredBy]", value: "iAPS") // Don't delete entries created in NS
        ]

        try await sendDeleteRequest(Config.treatmentsPath, query: queryItems, allowsConstrainedNetworkAccess: false)
    }

    /// Deletes the iAPS override entry created at `date` (override dates are uploaded truncated to seconds; NS
    /// normalizes `created_at` the same way when storing and when querying).
    func deleteOverride(at date: Date) async throws {
        let queryItems = [
            URLQueryItem(name: "find[eventType]", value: EventType.nsExercise.rawValue),
            URLQueryItem(name: "find[enteredBy]", value: NigtscoutExercise.local),
            URLQueryItem(
                name: "find[created_at][$eq]",
                value: date.truncatedToSecond.formatted(.iso8601WithFractionalSeconds)
            )
        ]
        try await sendDeleteRequest(Config.treatmentsPath, query: queryItems, allowsConstrainedNetworkAccess: false)
    }

    // Dev work. Delete all exercise events
    func deleteAllNSoverrrides() async throws {
        let queryItems = [
            URLQueryItem(name: "find[eventType]", value: "Exercise")
        ]
        try await sendDeleteRequest(Config.treatmentsPath, query: queryItems, allowsConstrainedNetworkAccess: false)
    }

    func uploadTreatments(_ treatments: [NigtscoutTreatment]) async throws {
        try await sendPostRequest(Config.treatmentsPath, payload: treatments)
    }

    func uploadEcercises(_ override: [NigtscoutExercise]) async throws {
        try await sendPostRequest(Config.treatmentsPath, payload: override)
    }

    func uploadGlucose(_ glucose: [GlucoseEntry]) async throws -> Bool {
        debug(.nightscout, "NS Client: uploading \(glucose.count) glucose entries")
        return try await withCheckedThrowingContinuation { continuation in
            nightscoutClient.uploadEntries(glucose) { result in
                switch result {
                case let .success(res):
                    continuation.resume(returning: res)
                case let .failure(error):
                    warning(.nightscout, "Glucose upload error: \(error.localizedDescription)")
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    func uploadStatus(_ status: NightscoutStatus) async throws {
        try await sendPostRequest(Config.statusPath, payload: status)
    }

    func uploadProfile(_ profile: NightscoutProfileStore) async throws {
        try await sendPostRequest(Config.profilePath, payload: profile)
    }

    func uploadPreferences(_ preferences: Preferences) async throws {
        try await sendPostRequest(Config.profilePath, payload: preferences)
    }

    func fetchProfile() async throws -> [FetchedNightscoutProfileStore] {
        try await sendGetRequest(
            Config.profilePath,
            query: [URLQueryItem(name: "count", value: "1")],
            as: [FetchedNightscoutProfileStore].self,
            allowsConstrainedNetworkAccess: false
        )
    }
}

// MARK: - Insulin, CGM and meals backfill (read-only, on demand)

extension NightscoutAPI {
    /// One page of the treatments of one insulin query, newest first: at most `treatmentsPageSize`, the newest ones
    /// with `created_at` in the interval (both ends included). An entry that can't be read is dropped, not the page.
    func fetchInsulinTreatments(
        _ query: NightscoutInsulinQuery,
        dateInterval: DateInterval
    ) async throws -> [NightscoutInsulinTreatment] {
        let items = query.queryItems + [
            URLQueryItem(name: "find[created_at][$gte]", value: dateInterval.start.formatted(.iso8601WithFractionalSeconds)),
            URLQueryItem(name: "find[created_at][$lte]", value: dateInterval.end.formatted(.iso8601WithFractionalSeconds)),
            URLQueryItem(name: "count", value: "\(Config.treatmentsPageSize)")
        ]
        return try await fetchLossy(Config.treatmentsPath, query: items, as: NightscoutInsulinTreatment.self)
    }

    /// The newest treatments of the query before `date` (the ones in effect when a range starts), at most `count`.
    func fetchInsulinTreatments(
        _ query: NightscoutInsulinQuery,
        before date: Date,
        count: Int
    ) async throws -> [NightscoutInsulinTreatment] {
        let items = query.queryItems + [
            URLQueryItem(name: "find[created_at][$lt]", value: date.formatted(.iso8601WithFractionalSeconds)),
            URLQueryItem(name: "count", value: "\(count)")
        ]
        return try await fetchLossy(Config.treatmentsPath, query: items, as: NightscoutInsulinTreatment.self)
    }

    /// One page of the CGM backfill's Sensor Start or Sensor Change treatments, newest first: at most
    /// `treatmentsPageSize`, the newest ones with `created_at` in the interval (both ends included). Read leniently as
    /// the insulin treatments are (`NightscoutInsulinTreatment`: the event type and the date are what is used).
    func fetchCGMTreatments(
        _ query: NightscoutCGMQuery,
        dateInterval: DateInterval
    ) async throws -> [NightscoutInsulinTreatment] {
        let items = query.queryItems + [
            URLQueryItem(name: "find[created_at][$gte]", value: dateInterval.start.formatted(.iso8601WithFractionalSeconds)),
            URLQueryItem(name: "find[created_at][$lte]", value: dateInterval.end.formatted(.iso8601WithFractionalSeconds)),
            URLQueryItem(name: "count", value: "\(Config.treatmentsPageSize)")
        ]
        return try await fetchLossy(Config.treatmentsPath, query: items, as: NightscoutInsulinTreatment.self)
    }

    /// One page of the meals backfill's treatments, newest first: at most `treatmentsPageSize`, the newest ones with
    /// `created_at` in the interval (both ends included).
    func fetchMealTreatments(
        _ query: NightscoutMealQuery,
        dateInterval: DateInterval
    ) async throws -> [NightscoutMealTreatment] {
        let items = query.queryItems + [
            URLQueryItem(name: "find[created_at][$gte]", value: dateInterval.start.formatted(.iso8601WithFractionalSeconds)),
            URLQueryItem(name: "find[created_at][$lte]", value: dateInterval.end.formatted(.iso8601WithFractionalSeconds)),
            URLQueryItem(name: "count", value: "\(Config.treatmentsPageSize)")
        ]
        return try await fetchLossy(Config.treatmentsPath, query: items, as: NightscoutMealTreatment.self)
    }

    /// One page of profile documents, newest first: at most `profilesPageSize`, the newest ones with `startDate` in
    /// the interval (both ends included). Nightscout compares `startDate` as stored (a string): documents dated in
    /// another format than ISO UTC can fall outside.
    func fetchProfileDocuments(dateInterval: DateInterval) async throws -> [NightscoutProfileDocument] {
        let items = [
            URLQueryItem(name: "find[startDate][$gte]", value: dateInterval.start.formatted(.iso8601WithFractionalSeconds)),
            URLQueryItem(name: "find[startDate][$lte]", value: dateInterval.end.formatted(.iso8601WithFractionalSeconds)),
            URLQueryItem(name: "count", value: "\(Config.profilesPageSize)")
        ]
        return try await fetchLossy(Config.profilesPath, query: items, as: NightscoutProfileDocument.self)
    }

    /// The newest profile document before `date`: the one in effect when a range starts, if any.
    func fetchProfileDocument(before date: Date) async throws -> NightscoutProfileDocument? {
        let items = [
            URLQueryItem(name: "find[startDate][$lt]", value: date.formatted(.iso8601WithFractionalSeconds)),
            URLQueryItem(name: "count", value: "1")
        ]
        return try await fetchLossy(Config.profilesPath, query: items, as: NightscoutProfileDocument.self).first
    }

    /// A user-started fetch: allowed in Low Data Mode, as the glucose backfill (NightscoutKit) is.
    private func fetchLossy<Element: Decodable & Sendable>(
        _ path: String,
        query: [URLQueryItem],
        as _: Element.Type
    ) async throws -> [Element] {
        let downloaded = try await sendGetRequest(
            path,
            query: query,
            as: [LossyElement<Element>].self,
            allowsConstrainedNetworkAccess: true
        )
        let elements = downloaded.compactMap(\.element)
        if elements.count < downloaded.count {
            warning(.nightscout, "Backfill: \(downloaded.count - elements.count) documents could not be read")
        }
        return elements
    }
}

/// An array element that is dropped (nil) when it can't be decoded, instead of failing the array.
private struct LossyElement<Element: Decodable>: Decodable {
    let element: Element?

    init(from decoder: Decoder) throws {
        element = try? Element(from: decoder)
    }
}

extension NightscoutAPI {
    private func makeRequest(
        _ path: String,
        query: [URLQueryItem]? = nil,
        allowsConstrainedNetworkAccess: Bool = false
    ) -> URLRequest {
        var components = URLComponents()
        components.scheme = url.scheme
        components.host = url.host
        components.port = url.port
        components.path = path
        components.queryItems = query

        var request = URLRequest(url: components.url!)
        request.timeoutInterval = Config.timeout
        request.allowsConstrainedNetworkAccess = allowsConstrainedNetworkAccess

        if let secret = secret {
            request.addValue(secret.sha1(), forHTTPHeaderField: "api-secret")
        }

        return request
    }

    private func makeRequest<Req>(
        _ path: String,
        query: [URLQueryItem]? = nil,
        payload req: Req,
        allowsConstrainedNetworkAccess: Bool = false
    ) -> URLRequest where Req: Encodable {
        var request = makeRequest(path, query: query, allowsConstrainedNetworkAccess: allowsConstrainedNetworkAccess)
        request.httpMethod = "POST"
        request.addValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try! JSONCoding.encoder.encode(req)

        return request
    }

    private func sendGetRequest<Resp: Decodable>(
        _ path: String,
        query: [URLQueryItem]? = nil,
        as type: Resp.Type,
        allowsConstrainedNetworkAccess: Bool = false
    ) async throws -> Resp {
        let request = makeRequest(path, query: query, allowsConstrainedNetworkAccess: allowsConstrainedNetworkAccess)
        let data = try await service.runAsync(request, retries: Config.retryCount)
        return try JSONCoding.decoder.decode(type, from: data)
    }

    private func sendGetRequest(
        _ path: String,
        query: [URLQueryItem]? = nil,
        allowsConstrainedNetworkAccess: Bool = false
    ) async throws -> Data {
        let request = makeRequest(path, query: query, allowsConstrainedNetworkAccess: allowsConstrainedNetworkAccess)
        let data = try await service.runAsync(request, retries: Config.retryCount)
        return data
    }

    private func sendDeleteRequest(
        _ path: String,
        query: [URLQueryItem]? = nil,
        allowsConstrainedNetworkAccess: Bool = false
    ) async throws {
        var request = makeRequest(path, query: query, allowsConstrainedNetworkAccess: allowsConstrainedNetworkAccess)
        request.httpMethod = "DELETE"
        _ = try await service.runAsync(request, retries: Config.retryCount)
    }

    private func sendPostRequest<Req: Encodable, Resp: Decodable>(
        _ path: String,
        query: [URLQueryItem]? = nil,
        payload req: Req,
        as type: Resp.Type,
        allowsConstrainedNetworkAccess: Bool = false
    ) async throws -> Resp {
        let request = makeRequest(
            path,
            query: query,
            payload: req,
            allowsConstrainedNetworkAccess: allowsConstrainedNetworkAccess
        )
        let data = try await service.runAsync(request, retries: Config.retryCount)
        return try JSONCoding.decoder.decode(type, from: data)
    }

    private func sendPostRequest<Req: Encodable>(
        _ path: String,
        query: [URLQueryItem]? = nil,
        payload req: Req,
    ) async throws {
        let request = makeRequest(path, query: query, payload: req)
        _ = try await service.runAsync(request, retries: Config.retryCount)
    }
}

private extension String {
    func sha1() -> String {
        let data = Data(utf8)
        var digest = [UInt8](repeating: 0, count: Int(CC_SHA1_DIGEST_LENGTH))
        data.withUnsafeBytes {
            _ = CC_SHA1($0.baseAddress, CC_LONG(data.count), &digest)
        }
        let hexBytes = digest.map { String(format: "%02hhx", $0) }
        return hexBytes.joined()
    }
}
