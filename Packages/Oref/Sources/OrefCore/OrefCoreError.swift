import Foundation

public enum OrefCoreError: Error, Equatable, Sendable, CustomStringConvertible, LocalizedError {
    /// The one signal that a function is not ported yet, from whichever layer throws it.
    case notImplemented(function: String)

    public var description: String {
        switch self {
        case let .notImplemented(function): "\(function) is not implemented in Swift"
        }
    }

    public var errorDescription: String? { description }
}
