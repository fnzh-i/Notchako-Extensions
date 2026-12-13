import Foundation

/// What to run, and where its output goes.
public struct AdapterLaunch: Sendable {
    public var executableURL: URL
    public var arguments: [String]
    /// The whole environment of the process. Nothing is inherited: variables
    /// such as PERL5LIB, PERL5OPT or DYLD_INSERT_LIBRARIES would let other code
    /// run inside perl with this app's permissions.
    public var environment: [String: String]
    /// Receives standard output as it arrives; empty data means it ended.
    /// Nil discards the output.
    public var output: (@Sendable (Data) -> Void)?
    /// Called once when the process ends, for whatever reason.
    public var termination: (@Sendable () -> Void)?

    /// All the adapter needs. The script sets its own variables for the framework.
    public static let minimalEnvironment = ["PATH": "/usr/bin:/bin"]

    public init(executableURL: URL, arguments: [String],
                environment: [String: String] = AdapterLaunch.minimalEnvironment,
                output: (@Sendable (Data) -> Void)? = nil,
                termination: (@Sendable () -> Void)? = nil) {
        self.executableURL = executableURL
        self.arguments = arguments
        self.environment = environment
        self.output = output
        self.termination = termination
    }
}

/// A started (or startable) helper process. Tests pass fakes so perl never runs.
public protocol AdapterProcess: AnyObject, Sendable {
    func run() throws
    func terminate()
    func waitUntilExit()
}

public typealias AdapterProcessFactory = @Sendable (AdapterLaunch) -> AdapterProcess

/// The real thing, on top of `Process`. Standard error is discarded.
public final class FoundationAdapterProcess: AdapterProcess, @unchecked Sendable {
    private let process = Process()

    public static let factory: AdapterProcessFactory = { FoundationAdapterProcess($0) }

    public init(_ launch: AdapterLaunch) {
        process.executableURL = launch.executableURL
        process.arguments = launch.arguments
        process.environment = launch.environment
        process.standardError = FileHandle.nullDevice
        if let output = launch.output {
            let pipe = Pipe()
            process.standardOutput = pipe
            pipe.fileHandleForReading.readabilityHandler = { handle in
                let data = handle.availableData
                if data.isEmpty { handle.readabilityHandler = nil }
                output(data)
            }
        } else {
            process.standardOutput = FileHandle.nullDevice
        }
        if let termination = launch.termination {
            process.terminationHandler = { _ in termination() }
        }
    }

    public func run() throws { try process.run() }
    public func terminate() { process.terminate() }
    public func waitUntilExit() { process.waitUntilExit() }
}
