import AppKit
import AudioToolbox
import CoreAudio
import IOKit.ps

// MARK: - Volume

/// Watches the default output device's volume and mute state.
@MainActor
final class VolumeMonitor {
    var onChange: ((Float, Bool) -> Void)?

    private var device = AudioObjectID(kAudioObjectUnknown)
    private var lastVolume: Float = -1
    private var lastMuted = false
    private var deviceListener: AudioObjectPropertyListenerBlock?
    private var volumeListener: AudioObjectPropertyListenerBlock?
    private var muteListener: AudioObjectPropertyListenerBlock?

    func start() {
        let listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            MainActor.assumeIsolated { self?.attachToDefaultDevice() }
        }
        deviceListener = listener
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &AudioOutput.defaultDeviceAddress, .main, listener)
        attachToDefaultDevice()
    }

    private func attachToDefaultDevice() {
        detach()
        device = AudioOutput.defaultDevice()
        guard device != kAudioObjectUnknown else { return }
        lastVolume = AudioOutput.volume(device) ?? -1
        lastMuted = AudioOutput.isMuted(device)
        let changed: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            MainActor.assumeIsolated { self?.check() }
        }
        volumeListener = changed
        muteListener = changed
        AudioObjectAddPropertyListenerBlock(device, &AudioOutput.volumeAddress, .main, changed)
        AudioObjectAddPropertyListenerBlock(device, &AudioOutput.muteAddress, .main, changed)
    }

    private func detach() {
        guard device != kAudioObjectUnknown else { return }
        if let volumeListener { AudioObjectRemovePropertyListenerBlock(device, &AudioOutput.volumeAddress, .main, volumeListener) }
        if let muteListener { AudioObjectRemovePropertyListenerBlock(device, &AudioOutput.muteAddress, .main, muteListener) }
        volumeListener = nil
        muteListener = nil
    }

    private func check() {
        guard let volume = AudioOutput.volume(device) else { return }
        let muted = AudioOutput.isMuted(device)
        if abs(volume - lastVolume) > 0.001 || muted != lastMuted {
            lastVolume = volume
            lastMuted = muted
            onChange?(volume, muted)
        }
    }
}

/// CoreAudio helpers for the default output device.
enum AudioOutput {
    static var defaultDeviceAddress = AudioObjectPropertyAddress(
        mSelector: kAudioHardwarePropertyDefaultOutputDevice,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain)
    static var volumeAddress = AudioObjectPropertyAddress(
        mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
        mScope: kAudioDevicePropertyScopeOutput,
        mElement: kAudioObjectPropertyElementMain)
    static var muteAddress = AudioObjectPropertyAddress(
        mSelector: kAudioDevicePropertyMute,
        mScope: kAudioDevicePropertyScopeOutput,
        mElement: kAudioObjectPropertyElementMain)


    static func defaultDevice() -> AudioObjectID {
        var device = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &defaultDeviceAddress, 0, nil, &size, &device)
        return device
    }

    static func volume(_ device: AudioObjectID = defaultDevice()) -> Float? {
        guard AudioObjectHasProperty(device, &volumeAddress) else { return nil }
        var value: Float32 = 0
        var size = UInt32(MemoryLayout<Float32>.size)
        let status = AudioObjectGetPropertyData(device, &volumeAddress, 0, nil, &size, &value)
        return status == noErr ? value : nil
    }

    static func isMuted(_ device: AudioObjectID = defaultDevice()) -> Bool {
        guard AudioObjectHasProperty(device, &muteAddress) else { return false }
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        AudioObjectGetPropertyData(device, &muteAddress, 0, nil, &size, &value)
        return value != 0
    }

    static func setVolume(_ volume: Float) {
        let device = defaultDevice()
        var value = Float32(max(0, min(1, volume)))
        AudioObjectSetPropertyData(device, &volumeAddress, 0, nil, UInt32(MemoryLayout<Float32>.size), &value)
        if value > 0 && isMuted(device) { setMuted(false) }
    }

    static func setMuted(_ muted: Bool) {
        let device = defaultDevice()
        guard AudioObjectHasProperty(device, &muteAddress) else { return }
        var value: UInt32 = muted ? 1 : 0
        AudioObjectSetPropertyData(device, &muteAddress, 0, nil, UInt32(MemoryLayout<UInt32>.size), &value)
    }
}

// MARK: - Brightness

/// Built-in display brightness through the private DisplayServices framework.
enum Brightness {
    private typealias GetFn = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32
    private typealias SetFn = @convention(c) (CGDirectDisplayID, Float) -> Int32

    private static let handle = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_NOW)
    private static let getFn: GetFn? = {
        guard let handle, let symbol = dlsym(handle, "DisplayServicesGetBrightness") else { return nil }
        return unsafeBitCast(symbol, to: GetFn.self)
    }()
    private static let setFn: SetFn? = {
        guard let handle, let symbol = dlsym(handle, "DisplayServicesSetBrightness") else { return nil }
        return unsafeBitCast(symbol, to: SetFn.self)
    }()

    static var display: CGDirectDisplayID {
        var count: UInt32 = 0
        CGGetOnlineDisplayList(0, nil, &count)
        var displays = [CGDirectDisplayID](repeating: 0, count: Int(count))
        CGGetOnlineDisplayList(count, &displays, &count)
        return displays.first { CGDisplayIsBuiltin($0) != 0 } ?? CGMainDisplayID()
    }

    static func get() -> Float? {
        guard let getFn else { return nil }
        var value: Float = 0
        return getFn(display, &value) == 0 ? value : nil
    }

    @discardableResult
    static func set(_ value: Float) -> Bool {
        guard let setFn else { return false }
        return setFn(display, max(0, min(1, value))) == 0
    }
}

// MARK: - Media keys

/// Intercepts the volume and brightness keys so we can show our own HUD instead of the
/// system one. Requires Accessibility permission.
final class MediaKeyTap {
    enum Key: Int {
        case soundUp = 0, soundDown = 1, brightnessUp = 2, brightnessDown = 3, mute = 7
    }

    /// Return true to swallow the event.
    var handler: (@MainActor (Key, Bool, NSEvent.ModifierFlags) -> Bool)?
    fileprivate var tap: CFMachPort?
    private var source: CFRunLoopSource?

    var isRunning: Bool { tap != nil }

    @discardableResult
    func start() -> Bool {
        guard tap == nil else { return true }
        let mask = CGEventMask(1 << 14)  // NX_SYSDEFINED
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
            eventsOfInterest: mask, callback: mediaKeyCallback,
            userInfo: Unmanaged.passUnretained(self).toOpaque()) else { return false }
        self.tap = tap
        source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        return true
    }

    func stop() {
        if let tap { CGEvent.tapEnable(tap: tap, enable: false) }
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        tap = nil
        source = nil
    }

    fileprivate func handle(_ event: CGEvent) -> Bool {
        guard let nsEvent = NSEvent(cgEvent: event), nsEvent.subtype.rawValue == 8 else { return false }
        let data = nsEvent.data1
        let code = (data & 0xFFFF_0000) >> 16
        let isDown = ((data & 0xFF00) >> 8) == 0xA
        guard let key = Key(rawValue: code), let handler else { return false }
        let flags = nsEvent.modifierFlags
        return MainActor.assumeIsolated { handler(key, isDown, flags) }
    }
}

private func mediaKeyCallback(proxy: CGEventTapProxy, type: CGEventType, event: CGEvent,
                              refcon: UnsafeMutableRawPointer?) -> Unmanaged<CGEvent>? {
    guard let refcon else { return Unmanaged.passUnretained(event) }
    let tap = Unmanaged<MediaKeyTap>.fromOpaque(refcon).takeUnretainedValue()
    if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
        if let machPort = tap.tap { CGEvent.tapEnable(tap: machPort, enable: true) }
        return Unmanaged.passUnretained(event)
    }
    guard type.rawValue == 14 else { return Unmanaged.passUnretained(event) }
    return tap.handle(event) ? nil : Unmanaged.passUnretained(event)
}

// MARK: - Battery

struct BatteryState: Equatable {
    var percent: Int
    var charging: Bool
    var pluggedIn: Bool
}

final class BatteryMonitor {
    var onChange: (@MainActor (BatteryState, BatteryState?) -> Void)?
    private var source: CFRunLoopSource?
    private(set) var last: BatteryState?

    func start() {
        last = Self.read()
        let context = Unmanaged.passUnretained(self).toOpaque()
        guard let loopSource = IOPSNotificationCreateRunLoopSource({ context in
            guard let context else { return }
            let monitor = Unmanaged<BatteryMonitor>.fromOpaque(context).takeUnretainedValue()
            monitor.powerChanged()
        }, context)?.takeRetainedValue() else { return }
        source = loopSource
        CFRunLoopAddSource(CFRunLoopGetMain(), loopSource, .defaultMode)
    }

    private func powerChanged() {
        guard let state = Self.read() else { return }
        let previous = last
        last = state
        guard state != previous else { return }
        if let onChange {
            MainActor.assumeIsolated { onChange(state, previous) }
        }
    }

    static func read() -> BatteryState? {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return nil }
        for source in list {
            guard let description = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any],
                  description[kIOPSTypeKey] as? String == kIOPSInternalBatteryType else { continue }
            let current = description[kIOPSCurrentCapacityKey] as? Int ?? 0
            let maximum = max(1, description[kIOPSMaxCapacityKey] as? Int ?? 100)
            let charging = description[kIOPSIsChargingKey] as? Bool ?? false
            let plugged = description[kIOPSPowerSourceStateKey] as? String == kIOPSACPowerValue
            return BatteryState(percent: current * 100 / maximum, charging: charging, pluggedIn: plugged)
        }
        return nil
    }
}

// MARK: - Caps Lock

/// Polls the Caps Lock state (works without Accessibility permission).
@MainActor
final class CapsLockMonitor {
    var onChange: ((Bool) -> Void)?
    private var timer: Timer?
    private var last = CGEventSource.flagsState(.combinedSessionState).contains(.maskAlphaShift)

    func start() {
        let timer = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.check() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func check() {
        let on = CGEventSource.flagsState(.combinedSessionState).contains(.maskAlphaShift)
        if on != last {
            last = on
            onChange?(on)
        }
    }
}

// MARK: - Permissions

/// Live Accessibility and media-key interceptor state, for the settings window.
@MainActor
final class SystemHUDStatus: ObservableObject {
    static let shared = SystemHUDStatus()
    @Published var trusted = Permissions.accessibilityGranted
    @Published var interceptorRunning = false
}

enum Permissions {
    static var accessibilityGranted: Bool { AXIsProcessTrusted() }

    static func requestAccessibility() {
        let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        if !AXIsProcessTrustedWithOptions(options) {
            openAccessibilitySettings()
        }
    }

    /// An approval given to an earlier build can stay switched on in System Settings while
    /// macOS no longer applies it to this build. Clear this app's own entry first, so the
    /// request adds a fresh one that the user switches on.
    static func resetAndRequestAccessibility() {
        guard !accessibilityGranted else { return }
        if let bundleID = Bundle.main.bundleIdentifier {
            let reset = Process()
            reset.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
            reset.arguments = ["reset", "Accessibility", bundleID]
            reset.standardOutput = FileHandle.nullDevice
            reset.standardError = FileHandle.nullDevice
            try? reset.run()
            reset.waitUntilExit()
        }
        requestAccessibility()
    }

    static func openAccessibilitySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    /// Sends ⌘V to the frontmost app.
    static func paste() {
        guard accessibilityGranted else { return }
        let source = CGEventSource(stateID: .combinedSessionState)
        let down = CGEvent(keyboardEventSource: source, virtualKey: 9, keyDown: true)
        let up = CGEvent(keyboardEventSource: source, virtualKey: 9, keyDown: false)
        down?.flags = .maskCommand
        up?.flags = .maskCommand
        down?.post(tap: .cgAnnotatedSessionEventTap)
        up?.post(tap: .cgAnnotatedSessionEventTap)
    }
}
