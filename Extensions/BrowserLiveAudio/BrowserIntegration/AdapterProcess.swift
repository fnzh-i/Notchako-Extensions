import Foundation

/// What to run, and where its output goes.
public struct AdapterLaunch: Sendable {
    public var executableURL: URL
    public var arguments: [String]
    /// Receives standard output as it arrives; empty data means it ended.
    /// Nil discards the output.
    public var output: (@Sendable (Data) -> Void)?
    /// Called once when the process ends, for whatever reason.
    public var termination: (@Sendable () -> Void)?

    public init(executableURL: URL, arguments: [String], output: (@Sendable (Data) -> Void)? = nil,
                termination: (@Sendable () -> Void)? = nil) {
        self.executableURL = executableURL
        self.arguments = arguments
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
