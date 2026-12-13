import AudioToolbox
import CoreAudio
import Foundation

/// The few Core Audio calls the level monitor makes. `CoreAudioHardware` talks
/// to the real audio system; tests and the synthetic source stand in for it, so
/// the same analysis path runs without a tap or a permission request.
public protocol AudioHardwareAccess: AnyObject, Sendable {
    func createProcessTap(_ description: CATapDescription) throws -> AudioObjectID
    /// The tap's sample rate, when Core Audio reports one.
    func sampleRate(ofTap tap: AudioObjectID) -> Double?
    func defaultOutputDeviceUID() -> String?
    func createAggregateDevice(_ description: [String: Any]) throws -> AudioObjectID
    /// Creates the IO proc and starts the device. `handler` runs on `queue` with
    /// each buffer, which is only valid during the call.
    func startIO(on device: AudioObjectID, queue: DispatchQueue,
                 handler: @escaping (UnsafePointer<AudioBufferList>) -> Void) throws -> AudioIOHandle
    /// Stops the device and destroys the IO proc.
    func stopIO(_ handle: AudioIOHandle)
    func destroyAggregateDevice(_ device: AudioObjectID)
    func destroyProcessTap(_ tap: AudioObjectID)
}

/// A running IO proc.
public struct AudioIOHandle: @unchecked Sendable {
    public let device: AudioObjectID
    let procID: AudioDeviceIOProcID?

    /// For stand-ins that have no real IO proc.
    public init(device: AudioObjectID) {
        self.device = device
        procID = nil
    }

    init(device: AudioObjectID, procID: AudioDeviceIOProcID) {
        self.device = device
        self.procID = procID
    }
}

/// A Core Audio call that failed.
public struct AudioHardwareError: Error, Equatable, Sendable {
    public enum Step: String, Sendable {
        case createTap, createAggregateDevice, createIOProc, startDevice
    }

    public var step: Step
    public var status: OSStatus

    public init(_ step: Step, status: OSStatus) {
        self.step = step
        self.status = status
    }

    /// Core Audio's own "not allowed" answer. macOS may also refuse capture
    /// silently by delivering silence, which no call reports.
    public var isPermissionDenied: Bool { status == kAudioDevicePermissionsError }

    public var reason: String { "\(step.rawValue) failed (\(status))" }
}

/// The real thing.
public final class CoreAudioHardware: AudioHardwareAccess {
    public init() {}

    public func createProcessTap(_ description: CATapDescription) throws -> AudioObjectID {
        var tap = AudioObjectID(kAudioObjectUnknown)
        let status = AudioHardwareCreateProcessTap(description, &tap)
        guard status == noErr else { throw AudioHardwareError(.createTap, status: status) }
        return tap
    }

    public func sampleRate(ofTap tap: AudioObjectID) -> Double? {
        var format = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        var address = AudioObjectPropertyAddress(mSelector: kAudioTapPropertyFormat,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectGetPropertyData(tap, &address, 0, nil, &size, &format) == noErr else { return nil }
        return format.mSampleRate
    }

    public func defaultOutputDeviceUID() -> String? {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultSystemOutputDevice,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var device = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device) == noErr
        else { return nil }
        address.mSelector = kAudioDevicePropertyDeviceUID
        var uid: Unmanaged<CFString>?
        size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &uid) == noErr else { return nil }
        return uid?.takeRetainedValue() as String?
    }

    public func createAggregateDevice(_ description: [String: Any]) throws -> AudioObjectID {
        var device = AudioObjectID(kAudioObjectUnknown)
        let status = AudioHardwareCreateAggregateDevice(description as CFDictionary, &device)
        guard status == noErr else { throw AudioHardwareError(.createAggregateDevice, status: status) }
        return device
    }

    public func startIO(on device: AudioObjectID, queue: DispatchQueue,
                        handler: @escaping (UnsafePointer<AudioBufferList>) -> Void) throws -> AudioIOHandle {
        var procID: AudioDeviceIOProcID?
        var status = AudioDeviceCreateIOProcIDWithBlock(&procID, device, queue) { _, input, _, _, _ in
            handler(input)
        }
        guard status == noErr, let procID else { throw AudioHardwareError(.createIOProc, status: status) }
        status = AudioDeviceStart(device, procID)
        guard status == noErr else {
            AudioDeviceStop(device, procID)
            AudioDeviceDestroyIOProcID(device, procID)
            throw AudioHardwareError(.startDevice, status: status)
        }
        return AudioIOHandle(device: device, procID: procID)
    }

    public func stopIO(_ handle: AudioIOHandle) {
        guard let procID = handle.procID else { return }
        AudioDeviceStop(handle.device, procID)
        AudioDeviceDestroyIOProcID(handle.device, procID)
    }

    public func destroyAggregateDevice(_ device: AudioObjectID) {
        AudioHardwareDestroyAggregateDevice(device)
    }

    public func destroyProcessTap(_ tap: AudioObjectID) {
        AudioHardwareDestroyProcessTap(tap)
    }
}
