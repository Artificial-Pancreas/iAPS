import Foundation
import OrefModels

package extension Oref0 {
    /// A stretch of time the pump was suspended for.
    struct PumpSuspension: Equatable, Sendable {
        /// Start, milliseconds since 1970.
        package var date: Double
        /// Minutes until the pump resumed or was suspended again; nil when no resume follows.
        package var duration: Double?

        package init(date: Double, duration: Double?) {
            self.date = date
            self.duration = duration
        }
    }

    /// When the pump was suspended, from the suspend and resume events of the pump history (oref0
    /// `lib/iob/history.js`).
    struct PumpSuspensions: Equatable, Sendable {
        /// Oldest first, each longer than nothing. Only the last can be without duration: the one that starts
        /// at `currentSuspensionStart`.
        package var suspensions: [PumpSuspension]
        /// The first resume, when no suspend comes before it: the pump was suspended from before the history
        /// until then.
        package var priorSuspensionEnd: Double?
        /// The first suspend no resume follows: the pump is taken as suspended from then on.
        package var currentSuspensionStart: Double?

        package static let none = PumpSuspensions(suspensions: [])

        package init(suspensions: [PumpSuspension], priorSuspensionEnd: Double? = nil, currentSuspensionStart: Double? = nil) {
            self.suspensions = suspensions
            self.priorSuspensionEnd = priorSuspensionEnd
            self.currentSuspensionStart = currentSuspensionStart
        }

        /// From the suspends and resumes of the history up to `now` (milliseconds since 1970), in any order;
        /// those after it are left out.
        package init(pumpHistory: [PumpHistoryEvent], now: Double) {
            var suspends: [Double] = []
            var resumes: [Double] = []
            for event in pumpHistory where event.type == .pumpSuspend || event.type == .pumpResume {
                let time = event.timestamp.millisecondsAsEncoded
                guard time <= now else { continue }
                if event.type == .pumpSuspend {
                    suspends.append(time)
                } else {
                    resumes.append(time)
                }
            }
            self.init(suspends: suspends, resumes: resumes)
        }

        /// From the instants of the suspends and of the resumes (milliseconds since 1970), in any order.
        ///
        /// A suspend lasts until the first resume not before it, or until the next suspend when that comes
        /// first. A resume at the suspend's own instant makes a suspension of no length, which is left out.
        package init(suspends: [Double], resumes: [Double]) {
            var suspends = suspends.sorted()
            // a suspend repeated at the same instant is one suspend
            suspends = suspends.enumerated().filter { $0.offset == 0 || $0.element != suspends[$0.offset - 1] }.map(\.element)
            let resumes = resumes.sorted()

            self.init(suspensions: [])
            if let firstResume = resumes.first, suspends.first.map({ firstResume < $0 }) ?? true {
                priorSuspensionEnd = firstResume
            }

            // the resume a suspend is matched with; it only moves forward
            var next = 0
            for (index, suspend) in suspends.enumerated() {
                while next < resumes.count, resumes[next] < suspend {
                    next += 1
                }
                guard next < resumes.count else {
                    // oref0: the suspends after this one are dropped
                    currentSuspensionStart = suspend
                    suspensions.append(PumpSuspension(date: suspend, duration: nil))
                    break
                }
                var end = resumes[next]
                if index + 1 < suspends.count, suspends[index + 1] < end {
                    end = suspends[index + 1]
                }
                suspensions.append(PumpSuspension(date: suspend, duration: (end - suspend) / 60 / 1000))
            }
            suspensions.removeAll { $0.duration == 0 }
        }
    }
}
