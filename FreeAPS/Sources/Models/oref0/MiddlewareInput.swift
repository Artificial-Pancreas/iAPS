import Foundation

/// What the user's middleware function is given (`MiddlewareScriptRunner`), as JSON.
struct MiddlewareInput: Codable {
    let glucose: [OrefGlucoseRecord]
    let current_temp: TempBasal
    let iob: [IOBEntry]
    let profile: Profile
    let autosens: Autosens?
    let meal: RecentCarbs
    let microbolus_allowed: Bool
    let reservoir: Decimal
    let clock: Date
}

extension MiddlewareInput {
    enum CodingKeys: String, CodingKey {
        case glucose
        case current_temp
        case iob
        case profile
        case autosens
        case meal
        case microbolus_allowed
        case reservoir
        case clock
    }
}

extension MiddlewareInput {
    /// As the app encodes it for JavaScript.
    func jsonText() throws -> String {
        String(decoding: try JSONCoding.encoder.encode(self), as: UTF8.self)
    }
}
