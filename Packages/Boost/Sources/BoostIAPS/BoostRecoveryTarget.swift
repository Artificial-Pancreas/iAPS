import BoostCore
import Foundation
import OrefModels

/// Boost's own post-exercise recovery temp target (AAPS 6.4.0). When a recovery window opens, Boost asks for a temp
/// target at the recovery target for the window, unless a temp target or an override is running. While it runs it
/// keeps Boost on (`BoostGate.highTargetClosesBoost`), allows SMBs while the gate is open, holds every SMB to the
/// Standard dose cap times the recovery scale and the part of a temp basal above the current basal to the scale, and
/// keeps the inactivity raise closed. A temp target set later replaces it, and an override set later cancels it.
public enum BoostRecoveryTarget {
    /// Its name and reason: how it shows wherever temp targets show, and half of how Boost knows it.
    public static let name = "Boost recovery"
    /// How old the previous cycle may be for a window opening to set one: after the app was stopped mid-exercise,
    /// the first cycle hours later reads the exercise as just ended.
    static let freshCycleMs = 30 * 60000.0

    /// A temp target Boost asks the app to set.
    public struct Request: Equatable, Sendable {
        public let start: Date
        public let durationMin: Decimal
        public let targetMgdl: Decimal

        /// The temp target to store, entered by `enteredBy` (the app's own name for its temp targets).
        public func tempTarget(enteredBy: String) -> TempTarget {
            TempTarget(
                name: BoostRecoveryTarget.name,
                createdAt: start,
                targetTop: targetMgdl,
                targetBottom: targetMgdl,
                duration: durationMin,
                enteredBy: enteredBy,
                reason: BoostRecoveryTarget.name
            )
        }
    }

    /// The running temp target's start, epoch ms, when it carries Boost's name; nil otherwise.
    static func namedStartMs(_ target: TempTarget?) -> Double? {
        guard let target, target.name == name else { return nil }
        return target.createdAt.timeIntervalSince1970 * 1000
    }

    /// Whether `target` is the one Boost asked for at `startMs` (AAPS isBoostRecoveryTt: its start and its reason).
    static func isBoostOwn(_ target: TempTarget?, startMs: Double?) -> Bool {
        guard let started = namedStartMs(target), let startMs else { return false }
        return abs(started - startMs) < 1000
    }

    /// Whether Boost's own target is running inside its window (AAPS boostRecoveryTtActive). The window end is the
    /// previous cycle's, as AAPS reads it before this cycle's recovery step.
    static func active(
        _ target: TempTarget?, tempTargetSet: Bool, settings: BoostSettings, nowMs: Double, state: BoostEnvironmentState
    ) -> Bool {
        tempTargetSet && RecoveryTarget.boostOwnActive(
            recoveryEnabled: settings.postExerciseEnabled, nowMs: nowMs,
            windowEndMs: state.recovery.recoveryWindowEndMs,
            activeTtStartMs: namedStartMs(target),
            boostTtStartMs: state.recoveryTtStartMs ?? 0
        )
    }

    /// The target to ask for this cycle: a recovery window opened on this cycle, the previous cycle is recent, and
    /// neither a temp target nor an override is running (an override is the owner's addition: AAPS has none). Starts
    /// on the whole second, as the temp target file and Nightscout keep it.
    static func request(
        settings: BoostSettings,
        nowMs: Double,
        previous: BoostEnvironmentState,
        next: RecoveryState,
        tempTargetRunning: Bool,
        overrideRunning: Bool
    ) -> Request? {
        let endMs = next.recoveryWindowEndMs
        guard settings.postExerciseEnabled, endMs > previous.recovery.recoveryWindowEndMs, endMs > nowMs,
              let lastCycleMs = previous.lastCycleMs, nowMs - lastCycleMs <= freshCycleMs,
              RecoveryTarget.shouldSet(tempTargetRunning: tempTargetRunning, overrideRunning: overrideRunning)
        else { return nil }
        let startMs = (nowMs / 1000).rounded(.down) * 1000
        let target = (settings.postExerciseTargetMgdl + next.activeRecoveryTargetOffset).rounded()
        return Request(
            start: Date(timeIntervalSince1970: startMs / 1000),
            durationMin: Decimal(((endMs - startMs) / 60000).rounded()),
            targetMgdl: Decimal(target)
        )
    }

    /// The start of Boost's own target to cancel: it is running and an override is in use, which the person set
    /// after it (none was running when Boost set it). AAPS has no overrides; this keeps their decision first.
    static func cancellation(_ target: TempTarget?, state: BoostEnvironmentState, overrideRunning: Bool) -> Date? {
        guard overrideRunning, isBoostOwn(target, startMs: state.recoveryTtStartMs) else { return nil }
        return target?.createdAt
    }
}
