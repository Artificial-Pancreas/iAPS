import Foundation

public enum OrefCoreError: Error, Equatable, Sendable, CustomStringConvertible, LocalizedError {
    case notImplemented(function: String)

    public var description: String {
        switch self {
        case let .notImplemented(function): "\(function) is not implemented in OrefCore"
        }
    }

    public var errorDescription: String? { description }
}
