import Foundation
import NotchWhoHarness

// Headless NotchWho for end-to-end checks. See Documentation/end-to-end-testing.md.
NotchWhoHarness.main(arguments: Array(CommandLine.arguments.dropFirst()), environment: ProcessInfo.processInfo.environment)
