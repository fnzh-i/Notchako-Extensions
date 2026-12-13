import Foundation
import LiveAudioHarness

// Headless Browser Live Audio for end-to-end checks. See Documentation/end-to-end-testing.md.
LiveAudioHarness.main(arguments: Array(CommandLine.arguments.dropFirst()), environment: ProcessInfo.processInfo.environment)
