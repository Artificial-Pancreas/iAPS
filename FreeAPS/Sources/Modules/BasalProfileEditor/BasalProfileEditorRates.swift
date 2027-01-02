import Foundation
import OrefCore

extension BasalProfileEditor {
    /// Which rates the editor offers, and where a stored rate stands among them.
    enum Rates {
        /// The pump's rates without those a schedule may not have (under `ProfileLookup.minimumBasalRate`),
        /// whatever the pump lists.
        static func offered(from supported: [Decimal]) -> [Decimal] {
            supported.filter(ProfileLookup.isSupportedBasalRate)
        }

        /// Where a stored rate is shown among the offered ones. A rate a schedule may not have is shown at the
        /// lowest offered rate and reported as replaced; any other rate that is not offered goes to the nearest.
        static func position(of stored: Decimal, in offered: [Decimal]) -> (index: Int, replaced: Bool) {
            if let index = offered.firstIndex(of: stored) {
                return (index, false)
            }
            guard !ProfileLookup.isSupportedBasalRate(stored) else {
                return (BasalProfileEditor.rateIndex(for: stored, in: offered), false)
            }
            let lowest = offered.indices.min { offered[$0] < offered[$1] } ?? 0
            return (lowest, true)
        }
    }
}
