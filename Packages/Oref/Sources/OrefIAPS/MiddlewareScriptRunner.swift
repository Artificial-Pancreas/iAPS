#if canImport(JavaScriptCore)
    import Foundation
    import JavaScriptCore

    /// Runs the user's middleware function (`prepare/middleware.js` without its built-in steps, which are
    /// `IAPSAlgorithm.middlewareBefore` / `middlewareAfter`) in JavaScriptCore, on a serial queue of its own.
    ///
    /// Each call gets a new context: nothing a script sets survives it. The context has the console of the
    /// oref bundle (`console.log` / `console.error`, `printLog`, `process.stderr.write`) and nothing else.
    ///
    /// A call that does not finish within its time limit throws `Failure.timedOut`. JavaScriptCore has no public
    /// way to stop a script, so the queue and virtual machine it runs on are abandoned: its thread may spin
    /// until the process ends, and later calls run on a new queue and virtual machine.
    public final class MiddlewareScriptRunner: @unchecked Sendable {
        public struct Output: Sendable, Equatable {
            /// The profile as JSON, as the function left it.
            public let profileJSON: String
            /// The function's answer when it is a non-empty string, or the text of what it threw.
            public let reason: String?
            /// `profile.dynamicVariables.useNewFormula` was truthy after the function
            /// (`IAPSAlgorithm.middlewareAfter`).
            public let dynamicVariablesUseNewFormula: Bool
        }

        public enum Failure: Error, CustomStringConvertible, Equatable {
            /// The call did not finish within its limit.
            case timedOut(Duration)
            /// The wrapper failed outside the user's function, or did not answer as expected.
            case engineFailed(String)

            public var description: String {
                switch self {
                case let .timedOut(limit): "middleware timed out after \(limit)"
                case let .engineFailed(reason): "middleware failed: \(reason)"
                }
            }
        }

        /// One serial queue with the virtual machine created on it, for the time zone it was created in.
        private final class Engine: @unchecked Sendable {
            let queue: DispatchQueue
            let timeZone: TimeZone
            /// created on `queue` on first use; touched only on `queue`
            var virtualMachine: JSVirtualMachine?

            init(timeZone: TimeZone, label: String) {
                queue = DispatchQueue(label: label, qos: .userInitiated)
                self.timeZone = timeZone
            }
        }

        private let lock = NSLock()
        private var engine: Engine?
        private var enginesMade = 0
        private var virtualMachinesMade = 0
        private let log: @Sendable(String) -> Void

        /// - Parameter log: takes every line the script writes to the console
        public init(log: @escaping @Sendable(String) -> Void = { _ in }) {
            self.log = log
        }

        /// How many virtual machines this runner has created.
        public var virtualMachinesCreated: Int {
            lock.withLock { virtualMachinesMade }
        }

        /// Drops the queue and virtual machine; the next call creates new ones. A call in progress finishes on
        /// the ones it started on.
        public func discard() {
            lock.withLock { engine = nil }
        }

        /// Runs `source`'s `middleware` function on the input (`MiddlewareInput` as JSON, without the source).
        ///
        /// An error the function throws, a syntax error, or a source without a `middleware` function is not a
        /// failure: its text is the reason and the profile keeps what the function changed before it, as the
        /// bundle does. Never blocks the caller's thread.
        public func run(source: String, inputJSON: String, timeLimit: Duration) async throws -> Output {
            let engine = currentEngine()
            let call = Call()
            return try await withCheckedThrowingContinuation { continuation in
                call.arm(continuation)
                engine.queue.async { [log, weak self] in
                    if engine.virtualMachine == nil {
                        engine.virtualMachine = JSVirtualMachine()
                        self?.countVirtualMachine()
                    }
                    call.finish(Self.evaluate(
                        source: source,
                        inputJSON: inputJSON,
                        virtualMachine: engine.virtualMachine,
                        log: log
                    ))
                }
                let seconds = Double(timeLimit.components.seconds) + Double(timeLimit.components.attoseconds) / 1E18
                DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + seconds) { [weak self] in
                    if call.finish(.failure(Failure.timedOut(timeLimit))) {
                        self?.abandon(engine)
                    }
                }
            }
        }

        // MARK: - Engine

        private func currentEngine() -> Engine {
            lock.withLock {
                let zone = TimeZone.current
                if let engine, engine.timeZone == zone {
                    return engine
                }
                enginesMade += 1
                let made = Engine(timeZone: zone, label: "MiddlewareScriptRunner.\(enginesMade)")
                engine = made
                return made
            }
        }

        private func abandon(_ stuck: Engine) {
            lock.withLock {
                if engine === stuck { engine = nil }
            }
        }

        private func countVirtualMachine() {
            lock.withLock { virtualMachinesMade += 1 }
        }

        /// Resumes the caller once, with the answer or the timeout, whichever comes first.
        private final class Call: @unchecked Sendable {
            private let lock = NSLock()
            private var continuation: CheckedContinuation<Output, Error>?

            func arm(_ continuation: CheckedContinuation<Output, Error>) {
                lock.withLock { self.continuation = continuation }
            }

            /// True when this resumed the caller.
            @discardableResult func finish(_ result: Result<Output, Error>) -> Bool {
                let continuation: CheckedContinuation<Output, Error>? = lock.withLock {
                    defer { self.continuation = nil }
                    return self.continuation
                }
                continuation?.resume(with: result)
                return continuation != nil
            }
        }

        // MARK: - JavaScript

        /// `bridge/index.js`'s console.
        private static let consoleScript = """
        globalThis.console = {
          log: function (...args) {
            globalThis._consoleLog(args);
          },
          error: function (...args) {
            globalThis._consoleLog(args);
          },
        };
        globalThis.printLog = function(...args) { console.log(args); };
        globalThis.process = { stderr: { write: printLog } };
        """

        /// `prepare/middleware.js` without the built-in steps before and after the function. Answers the
        /// profile as JSON, the reason, and what the step after the function reads of `dynamicVariables`.
        private static let wrapperScript = """
        (function (iaps_input_text, middleware_fn) {
            const iaps_input = JSON.parse(iaps_input_text);
            iaps_input.middleware_fn = middleware_fn;
            const clock = new Date(Date.parse(iaps_input.clock));
            let string = "";
            let profile = iaps_input.profile

            try {
                const buildMiddleware = new Function(
                  `${iaps_input.middleware_fn}
                   return typeof middleware === "function" ? middleware : null;`
                );
                const middleware = buildMiddleware();
                if (!middleware) {
                    throw new Error("no middleware() function defined");
                }

                string = middleware(
                  iaps_input.iob,
                  iaps_input.current_temp,
                  iaps_input.glucose,
                  profile,
                  iaps_input.autosens,
                  iaps_input.meal,
                  iaps_input.reservoir,
                  clock
                ) ?? ''

            } catch (error) {
                console.log("Invalid middleware: " + error);
                string = String(error);
            }

            return {
                profile: JSON.stringify(profile),
                reason: typeof string == 'string' && string !== "" ? string : null,
                useNewFormula: profile.dynamicVariables.useNewFormula ? true : false
            };
        })
        """

        private static func evaluate(
            source: String,
            inputJSON: String,
            virtualMachine: JSVirtualMachine?,
            log: @escaping @Sendable(String) -> Void
        ) -> Result<Output, Error> {
            guard let virtualMachine, let context = JSContext(virtualMachine: virtualMachine) else {
                return .failure(Failure.engineFailed("no JavaScript context"))
            }
            let consoleLog: @convention(block) (String) -> Void = { line in log(line) }
            context.setObject(consoleLog, forKeyedSubscript: "__consoleLine" as NSString)
            context.evaluateScript("globalThis._consoleLog = function (args) { __consoleLine(args.join(' ')); };")
            context.evaluateScript(consoleScript)
            if let exception = context.exception {
                return .failure(Failure.engineFailed("console: \(exception)"))
            }

            let wrapper = context.evaluateScript(wrapperScript)
            if let exception = context.exception {
                return .failure(Failure.engineFailed("wrapper: \(exception)"))
            }
            let result = wrapper?.call(withArguments: [inputJSON, source])
            if let exception = context.exception {
                return .failure(Failure.engineFailed("\(exception)"))
            }
            guard let result, result.isObject,
                  let profile = result.forProperty("profile"), profile.isString, let profileJSON = profile.toString()
            else {
                return .failure(Failure.engineFailed("the profile is not an object"))
            }
            let reason = result.forProperty("reason")
            let useNewFormula = result.forProperty("useNewFormula")?.toBool() ?? false
            return .success(Output(
                profileJSON: profileJSON,
                reason: reason?.isString == true ? reason?.toString() : nil,
                dynamicVariablesUseNewFormula: useNewFormula
            ))
        }
    }
#endif
