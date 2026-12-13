import BrowserLiveAudioContract
import Darwin
import Foundation
import NotchakoExtensionKit
import NotchakoExtensionRuntime
import NotchWhoContract

// Developer tool for checking a connection by hand, built only on the kit.
// See README.md. Prints one line per event and exits non-zero on any error.

let usage: String = {
    var text = """
    usage:
      extensionkit-probe companion --dir <folder> --extension notchwho|liveaudio [--events <n>] [--seconds <s>]
      extensionkit-probe host      --dir <folder> --extension notchwho|liveaudio [--command <action>] [--seconds <s>]
                                   [--host-version <x.y.z>]
    """
    #if DEBUG
    text += """

    debug builds only:
      --development                use the development trust policy (same user, no signature needed)
      --allow-identifier <id>      also accept this signing identifier (repeatable)
    """
    #endif
    return text
}()

struct ProbeError: Error, CustomStringConvertible {
    var description: String
}

struct Options {
    var mode = ""
    var directory: URL?
    var descriptor: ExtensionDescriptor?
    var commandTopics: Set<String> = []
    var eventTopics: Set<String> = []
    var events = 0
    var seconds: TimeInterval?
    var command: ExtensionLifecycleCommand.Action?
    var hostVersion = ExtensionVersion(99, 0, 0)
    #if DEBUG
    var development = false
    var allowedIdentifiers: Set<String> = []
    #endif
}

func emit(_ line: String) {
    print(line)
    fflush(stdout)
}

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("extensionkit-probe: \(message)\n".utf8))
    exit(1)
}

func parse(_ arguments: [String]) throws -> Options {
    var options = Options()
    var rest = arguments[...]
    guard let mode = rest.popFirst(), ["companion", "host"].contains(mode) else { throw ProbeError(description: usage) }
    options.mode = mode
    func value(_ flag: String) throws -> String {
        guard let next = rest.popFirst() else { throw ProbeError(description: "\(flag) needs a value.") }
        return next
    }
    while let flag = rest.popFirst() {
        switch flag {
        case "--dir":
            options.directory = URL(fileURLWithPath: try value(flag), isDirectory: true)
        case "--extension":
            switch try value(flag) {
            case "notchwho":
                options.descriptor = NotchWhoExtension.descriptor
                options.commandTopics = [NotchWhoCommand.topic]
                options.eventTopics = [NotchWhoPhaseEvent.topic, NotchWhoStatusEvent.topic]
            case "liveaudio":
                options.descriptor = BrowserLiveAudioExtension.descriptor
                options.commandTopics = [AudioCaptureCommand.topic, NowPlayingSubscription.topic, PlaybackCommand.topic]
                options.eventTopics = [AudioLevelsEvent.topic, NowPlayingEvent.topic, NowPlayingArtworkEvent.topic]
            case let other:
                throw ProbeError(description: "Unknown extension \"\(other)\".")
            }
        case "--events":
            guard let count = Int(try value(flag)), (0...10_000).contains(count) else {
                throw ProbeError(description: "--events takes 0 to 10000.")
            }
            options.events = count
        case "--seconds":
            guard let seconds = TimeInterval(try value(flag)), seconds > 0, seconds <= 3_600 else {
                throw ProbeError(description: "--seconds takes a number of seconds up to 3600.")
            }
            options.seconds = seconds
        case "--command":
            let name = try value(flag)
            guard let action = ExtensionLifecycleCommand.Action(rawValue: name), action != .requestPermission else {
                throw ProbeError(description: "--command takes suspend, resume, shutdown, openSettings or reportStatus.")
            }
            options.command = action
        case "--host-version":
            guard let version = ExtensionVersion(try value(flag)) else { throw ProbeError(description: "Not a version.") }
            options.hostVersion = version
        #if DEBUG
        case "--development":
            options.development = true
        case "--allow-identifier":
            options.allowedIdentifiers.insert(try value(flag))
        #endif
        default:
            throw ProbeError(description: "Unknown option \(flag).\n\(usage)")
        }
    }
    guard options.directory != nil, options.descriptor != nil else {
        throw ProbeError(description: "--dir and --extension are required.\n\(usage)")
    }
    return options
}

func makeValidator(_ options: Options) -> ExtensionSecurityValidator {
    #if DEBUG
    if options.development {
        return ExtensionSecurityValidator(policy: .development(additionalIdentifiers: options.allowedIdentifiers))
    }
    #endif
    return ExtensionSecurityValidator(policy: .release)
}

func describe(_ end: ExtensionConnectionEnd) -> String {
    switch end {
    case .goodbye(let reason, let fromPeer): "goodbye \(reason.rawValue) from=\(fromPeer ? "peer" : "self")"
    case .lost(let error): "lost \(error.code)"
    }
}

func text(_ payload: Data) -> String {
    payload.isEmpty ? "-" : String(decoding: payload.prefix(512), as: UTF8.self)
}

/// Sample events a real companion of this kind could send.
func sampleEvents(for descriptor: ExtensionDescriptor, count: Int) throws -> [(ExtensionEvent, Bool)] {
    var events: [(ExtensionEvent, Bool)] = []
    let activity = UUID()
    for index in 0..<count {
        if descriptor.id == NotchWhoExtension.identifier {
            let phases: [NotchWhoPhase] = [.searching, .verifying, .recognized, .welcome, .idle]
            events.append((try ExtensionEvent(NotchWhoPhaseEvent(activity: activity, phase: phases[index % phases.count])), true))
        } else {
            let level = Float(index % 10) / 10
            events.append((try ExtensionEvent(AudioLevelsEvent(levels: [level, level / 2, 1 - level, 0.25], signal: true)), true))
        }
    }
    return events
}

func runCompanion(_ options: Options) async throws -> Int32 {
    let descriptor = options.descriptor!
    let manifest = ExtensionManifest(id: descriptor.id, name: descriptor.displayName, version: descriptor.minimumVersion,
                                     publisher: "fnsh", capabilities: descriptor.capabilities.sorted { $0.rawValue < $1.rawValue },
                                     permissions: descriptor.permissions.sorted { $0.rawValue < $1.rawValue },
                                     experimental: descriptor.isExperimental, summary: descriptor.summary)
    // The first outcome wins: a deadline that fires late must not replace a goodbye.
    let finished = AsyncStream<ExtensionConnectionEnd>.makeStream(bufferingPolicy: .bufferingOldest(1))
    let connected = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
    let server = ExtensionCompanionServer(
        manifest: manifest, socketName: descriptor.socketName, directory: options.directory!,
        validator: makeValidator(options), status: ExtensionStatusReport(state: .ready),
        acceptedCommandTopics: ExtensionKitTopics.commands.union(options.commandTopics),
        onHostConnected: { info in
            emit("host \(info.hello.hostBundleIdentifier) \(info.hello.hostVersion) session \(info.session)")
            connected.continuation.yield()
        },
        onHostGone: { end in
            emit("host-gone \(describe(end))")
            finished.continuation.yield(end)
        })
    try server.start()
    emit("listening \(descriptor.id) \(options.directory!.appendingPathComponent("\(descriptor.socketName).sock").path)")

    let printer = Task {
        for await command in server.commands { emit("command \(command.topic) \(text(command.payload))") }
    }
    let sender = Task {
        for await _ in connected.stream {
            for (event, replaceable) in try sampleEvents(for: descriptor, count: options.events) {
                while server.queuedOutgoingCount >= ExtensionRuntime.outgoingQueueLimit - 1 { await Task.yield() }
                try server.send(event, replaceable: replaceable)
                emit("sent \(event.topic) \(text(event.payload))")
            }
        }
    }
    let deadline = Task {
        try await Task.sleep(for: .seconds(options.seconds ?? 30))
        finished.continuation.yield(.lost(.timeout(.connect)))
    }

    var outcome = ExtensionConnectionEnd.lost(.disconnected)
    for await end in finished.stream {
        outcome = end
        break
    }
    deadline.cancel()
    sender.cancel()
    await server.stop(.idle)
    printer.cancel()
    if case .lost(.timeout(.connect)) = outcome { emit("timeout no host finished in time") }
    return outcome.error == nil ? 0 : 1
}

func runHost(_ options: Options) async throws -> Int32 {
    let descriptor = options.descriptor!
    let transport: any ExtensionTransport
    do {
        transport = try ExtensionSocketTransport.connect(directory: options.directory!, socketName: descriptor.socketName)
    } catch let error as ExtensionSocketError {
        throw ProbeError(description: error.localizedDescription)
    }
    let host = ExtensionHostIdentity(bundleIdentifier: "dev.fnsh.notchako.direct", version: options.hostVersion)
    let connection = try await ExtensionHostConnection.open(
        transport: transport, descriptor: descriptor, host: host, validator: makeValidator(options),
        acceptedEventTopics: ExtensionKitTopics.events.union(options.eventTopics))
    emit("welcome \(connection.manifest.id) \(connection.manifest.version) session \(connection.session) "
         + "status \(connection.initialStatus.state.rawValue)")
    if let action = options.command {
        try connection.send(ExtensionCommand(ExtensionLifecycleCommand(action: action)))
        emit("sent \(ExtensionLifecycleCommand.topic) \(action.rawValue)")
    }
    let printer = Task {
        for await event in connection.events { emit("event \(event.topic) \(text(event.payload))") }
    }
    let seconds = options.seconds ?? 2
    // Stop at the deadline or as soon as the companion ends the connection.
    await withTaskGroup(of: Void.self) { group in
        group.addTask { _ = await connection.end }
        group.addTask { try? await Task.sleep(for: .seconds(seconds)) }
        await group.next()
        group.cancelAll()
        await connection.close(.hostQuit)
    }
    let end = await connection.end
    await printer.value
    emit("end \(describe(end))")
    return end.error == nil ? 0 : 1
}

setvbuf(stdout, nil, _IOLBF, 0)
do {
    let options = try parse(Array(CommandLine.arguments.dropFirst()))
    let status = options.mode == "companion" ? try await runCompanion(options) : try await runHost(options)
    exit(status)
} catch let error as ExtensionError {
    fail(error.code + " " + (error.errorDescription ?? ""))
} catch {
    fail("\(error)")
}
