import Foundation

struct MiddlewareInput: Codable {
    let middleware_fn: String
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
        case middleware_fn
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
