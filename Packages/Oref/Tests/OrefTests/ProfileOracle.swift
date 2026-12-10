#if canImport(JavaScriptCore)
    import Foundation
    import JavaScriptCore
    import OrefIAPS
    import OrefModels
    import Testing

    // MARK: - JavaScript

    /// The shipped bundle in a JavaScriptCore context of its own, with `new Date()` / `Date.now()` pinned.
    final class JavaScriptOracle {
        enum Outcome {
            case profile(Profile)
            /// the bundle reported `script_error`, or returned something the app cannot decode as a `Profile`
            case failure(String)
        }

        static let bundleURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // OrefTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // Oref
            .deletingLastPathComponent() // Packages
            .deletingLastPathComponent() // repository root
            .appendingPathComponent("FreeAPS/Resources/javascript/bundle/oref0-bridge.js")

        private static let bundleSource = Result { try String(contentsOf: bundleURL, encoding: .utf8) }

        let context: JSContext

        init() throws {
            let context = try #require(JSContext(virtualMachine: JSVirtualMachine()))
            self.context = context
            // `new Date()` and `Date.now()` give `__now`; every other use of Date is the real one
            context.evaluateScript("""
            (function () {
              const RealDate = Date;
              globalThis.__now = 0;
              function FixedDate(...args) {
                if (!new.target) { return new RealDate(globalThis.__now).toString(); }
                return args.length === 0 ? new RealDate(globalThis.__now) : new RealDate(...args);
              }
              FixedDate.prototype = RealDate.prototype;
              FixedDate.now = () => globalThis.__now;
              FixedDate.parse = RealDate.parse;
              FixedDate.UTC = RealDate.UTC;
              globalThis.Date = FixedDate;
              // the app defines it, and with it the bundle defines `console` and `process.stderr`
              globalThis._consoleLog = function () {};
            })();
            """)
            context.evaluateScript(try Self.bundleSource.get(), withSourceURL: Self.bundleURL)
            if let exception = context.exception {
                throw OracleError(message: "bundle failed to load: \(exception)")
            }
            let ready = try #require(context.evaluateScript("typeof iaps === 'object' && typeof iaps.invoke === 'function'"))
            guard ready.toBool() else { throw OracleError(message: "the bundle did not define iaps.invoke") }
        }

        struct OracleError: Error, CustomStringConvertible {
            let message: String
            var description: String { message }
        }

        /// Pins the clock to `date` as JavaScript reads it from the app's JSON text.
        func setNow(_ date: Date) {
            context.setObject(date.formatted(OracleJSON.fractional), forKeyedSubscript: "__nowText" as NSString)
            context.evaluateScript("__now = Date.parse(__nowText)")
        }

        /// The JSON text `iaps.invoke(function, input)` returns, with the clock pinned to `now`.
        func invoke(function: String, input: String, now: Date) throws -> String {
            setNow(now)
            context.exception = nil
            context.setObject(function, forKeyedSubscript: "__function" as NSString)
            context.setObject(input, forKeyedSubscript: "__input" as NSString)
            let value = context.evaluateScript("iaps.invoke(__function, JSON.parse(__input))")
            if let exception = context.exception {
                throw OracleError(message: "uncaught JavaScript exception: \(exception)")
            }
            guard let value, value.isString, let text = value.toString() else {
                throw OracleError(message: "iaps.invoke did not return a string")
            }
            return text
        }

        /// What the app makes of the bundle's answer: a script error, a decoded profile or a decoding failure.
        func profile(for input: ProfileCase) throws -> Outcome {
            let text = try invoke(function: "profile", input: input.javaScriptInput(), now: input.clock)
            let data = Data(text.utf8)
            struct ScriptError: Decodable { let script_error: String }
            if let error = try? OracleJSON.decoder.decode(ScriptError.self, from: data) {
                return .failure(error.script_error)
            }
            do {
                return try .profile(OracleJSON.decoder.decode(Profile.self, from: data))
            } catch {
                return .failure("the app cannot decode the result: \(error)")
            }
        }

        func number(_ script: String) throws -> Double {
            context.exception = nil
            let value = context.evaluateScript(script)
            if let exception = context.exception { throw OracleError(message: "\(exception)") }
            return try #require(value).toDouble()
        }

        func string(_ script: String) throws -> String {
            context.exception = nil
            let value = context.evaluateScript(script)
            if let exception = context.exception { throw OracleError(message: "\(exception)") }
            return try #require(value?.toString())
        }

        // MARK: Time zone

        /// Switches the process's local time zone (which is what JavaScript's `Date` reads) and checks that
        /// JavaScriptCore follows. Process-global: call through `withLocalTimeZone`.
        static func setLocalTimeZone(_ identifier: String?) throws {
            if let identifier {
                setenv("TZ", identifier, 1)
            } else {
                unsetenv("TZ")
            }
            tzset()
            // JavaScriptCore caches the zone and drops the cache on this notification
            CFNotificationCenterPostNotification(
                CFNotificationCenterGetLocalCenter(),
                CFNotificationName.cfTimeZoneSystemTimeZoneDidChange,
                nil,
                nil,
                true
            )
            if let identifier {
                // the zone's name may come back as an alias (Asia/Kolkata → Asia/Calcutta): compare the rules
                let probe = try #require(JSContext(virtualMachine: JSVirtualMachine()))
                let reported = probe.evaluateScript("Intl.DateTimeFormat().resolvedOptions().timeZone")?.toString() ?? "?"
                guard let expected = TimeZone(identifier: identifier) else {
                    throw OracleError(message: "unknown time zone \(identifier)")
                }
                for week in 0 ..< 60 {
                    let date = Date(timeIntervalSince1970: 1_767_225_600 + Double(week) * 7 * 86400)
                    let offset = probe.evaluateScript("-new Date(\(date.timeIntervalSince1970 * 1000)).getTimezoneOffset() * 60")
                    guard let offset, Int(offset.toInt32()) == expected.secondsFromGMT(for: date) else {
                        throw OracleError(message: "JavaScriptCore is in \(reported), not \(identifier)")
                    }
                }
            }
        }

        /// Runs `body` with the process in the time zone `identifier` and a fresh oracle, then restores the
        /// original zone. One at a time, whichever test calls it: the zone is process-global.
        static func withLocalTimeZone<T>(_ identifier: String, _ body: (JavaScriptOracle) throws -> T) throws -> T {
            timeZoneLock.lock()
            defer { timeZoneLock.unlock() }
            let original = getenv("TZ").map { String(cString: $0) }
            try setLocalTimeZone(identifier)
            defer { try? setLocalTimeZone(original) }
            return try body(JavaScriptOracle())
        }

        private static let timeZoneLock = NSLock()

        // MARK: Comparison

        enum Comparison {
            case bothSucceeded(Profile)
            case bothFailed(javaScript: String, swift: ProfileError)
            case mismatch(String)
        }

        /// Profiles equal within `Tolerance` (see `differences`), or a failure on both sides.
        func compare(_ input: ProfileCase, timeZone: TimeZone) throws -> Comparison {
            let swift = Result { try input.swiftProfile(timeZone: timeZone) }
            switch (try profile(for: input), swift) {
            case let (.profile(expected), .success(actual)):
                let different = differences(actual, expected)
                return different.isEmpty
                    ? .bothSucceeded(actual)
                    : .mismatch("\(different.count) field(s) differ: " + different.joined(separator: "; "))
            case let (.failure(reason), .failure(error as ProfileError)):
                return .bothFailed(javaScript: reason, swift: error)
            case let (.failure(reason), .success):
                return .mismatch("JavaScript fails (\(reason)) but Swift built a profile")
            case let (.profile, .failure(error)):
                return .mismatch("JavaScript built a profile but Swift throws: \(error)")
            case let (.failure, .failure(error)):
                return .mismatch("Swift throws something that is not a ProfileError: \(error)")
            }
        }
    }

    extension ProfileCase {
        /// The shipped JavaScript's profile for this input in `zone`, nil where it fails.
        func javaScriptProfile(zone: String = ProfileCase.newYork) throws -> Profile? {
            try JavaScriptOracle.withLocalTimeZone(zone) { oracle in
                if case let .profile(profile) = try oracle.profile(for: self) { return profile }
                return nil
            }
        }
    }

    /// Records an issue unless the shipped JavaScript, run in `zone`, agrees with Swift on this input.
    func checkAgainstJavaScript(_ input: ProfileCase, zone: String, sourceLocation: SourceLocation) {
        do {
            let timeZone = try #require(TimeZone(identifier: zone))
            let comparison = try JavaScriptOracle.withLocalTimeZone(zone) { try $0.compare(input, timeZone: timeZone) }
            if case let .mismatch(message) = comparison {
                Issue.record("JavaScript disagrees: \(message)", sourceLocation: sourceLocation)
            }
        } catch {
            Issue.record("the JavaScript oracle failed: \(error)", sourceLocation: sourceLocation)
        }
    }
#else
    func checkAgainstJavaScript(_: ProfileCase, zone _: String, sourceLocation _: SourceLocation) {}
#endif
