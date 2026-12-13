import BrowserLiveAudioContract

/// How playback controls are spelled for the adapter (MediaRemote numbering).
public enum AdapterCommand {
    /// The adapter arguments for a command, or nil when the command is not valid.
    public static func arguments(for command: PlaybackCommand) -> [String]? {
        guard (try? command.validate()) != nil else { return nil }
        switch command.action {
        case .togglePlayPause: return ["send", "2"]
        case .next: return ["send", "4"]
        case .previous: return ["send", "5"]
        case .seek: return ["seek", "\(Int((command.position ?? 0) * 1_000_000))"]
        case .shuffle: return ["shuffle", command.enabled == true ? "3" : "1"]
        case .repeatMode: return ["repeat", "\(command.mode ?? 1)"]
        }
    }

    /// Arguments that make the adapter print every change as a JSON line.
    public static let streamArguments = ["stream", "--micros", "--debounce=50"]
}
