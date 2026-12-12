import AVFoundation
import AppKit
import Contacts
import CoreGraphics
import EventKit
import Speech

enum PermissionStatus: Equatable {
    case granted
    case denied
    /// macOS hasn't asked yet.
    case notAsked
    /// macOS offers no way to check; it asks the first time the feature is used.
    case unknown
}

/// A macOS privacy permission some part of NotchShelf needs. Each one can report its state,
/// ask for it, and open the right pane of System Settings.
enum PermissionKind: String, CaseIterable, Identifiable {
    case accessibility, calendars, screenRecording, microphone, speechRecognition, fullDiskAccess, contacts

    var id: String { rawValue }

    var title: String {
        switch self {
        case .accessibility: return "Accessibility"
        case .calendars: return "Calendars"
        case .screenRecording: return "Screen & System Audio Recording"
        case .microphone: return "Microphone"
        case .speechRecognition: return "Speech Recognition"
        case .fullDiskAccess: return "Full Disk Access"
        case .contacts: return "Contacts"
        }
    }

    var symbol: String {
        switch self {
        case .accessibility: return "accessibility"
        case .calendars: return "calendar"
        case .screenRecording: return "rectangle.dashed.badge.record"
        case .microphone: return "mic.fill"
        case .speechRecognition: return "waveform"
        case .fullDiskAccess: return "externaldrive.fill"
        case .contacts: return "person.crop.circle"
        }
    }

    var status: PermissionStatus {
        switch self {
        case .accessibility:
            return AXIsProcessTrusted() ? .granted : .notAsked
        case .calendars:
            switch EKEventStore.authorizationStatus(for: .event) {
            case .fullAccess: return .granted
            case .notDetermined: return .notAsked
            default: return .denied
            }
        case .screenRecording:
            return CGPreflightScreenCaptureAccess() ? .granted : .notAsked
        case .microphone:
            switch AVCaptureDevice.authorizationStatus(for: .audio) {
            case .authorized: return .granted
            case .notDetermined: return .notAsked
            default: return .denied
            }
        case .speechRecognition:
            switch SFSpeechRecognizer.authorizationStatus() {
            case .authorized: return .granted
            case .notDetermined: return .notAsked
            default: return .denied
            }
        case .fullDiskAccess:
            // Opening (not reading) a file that only Full Disk Access unlocks.
            let home = FileManager.default.homeDirectoryForCurrentUser
            let probes = ["Library/Messages/chat.db", "Library/Safari/History.db", "Library/Mail"]
                .map { home.appendingPathComponent($0).path }
                .filter { FileManager.default.fileExists(atPath: $0) }
            guard let probe = probes.first else { return .unknown }
            let handle = open(probe, O_RDONLY)
            guard handle >= 0 else { return .denied }
            close(handle)
            return .granted
        case .contacts:
            switch CNContactStore.authorizationStatus(for: .contacts) {
            case .authorized: return .granted
            case .notDetermined: return .notAsked
            case .denied, .restricted: return .denied
            @unknown default: return .granted
            }
        }
    }

    /// Asks macOS for the permission, or opens System Settings where asking isn't possible.
    @MainActor
    func request() {
        switch self {
        case .accessibility:
            Permissions.requestAccessibility()
        case .calendars:
            AppModel.shared.calendar.requestAccess()
        case .screenRecording:
            if !CGRequestScreenCaptureAccess() { openSettings() }
        case .microphone:
            if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
                AVCaptureDevice.requestAccess(for: .audio) { _ in }
            } else {
                openSettings()
            }
        case .speechRecognition:
            if SFSpeechRecognizer.authorizationStatus() == .notDetermined {
                SFSpeechRecognizer.requestAuthorization { _ in }
            } else {
                openSettings()
            }
        case .fullDiskAccess:
            openSettings()
        case .contacts:
            if CNContactStore.authorizationStatus(for: .contacts) == .notDetermined {
                CNContactStore().requestAccess(for: .contacts) { _, _ in }
            } else {
                openSettings()
            }
        }
    }

    func openSettings() {
        let anchor: String
        switch self {
        case .accessibility: anchor = "Privacy_Accessibility"
        case .calendars: anchor = "Privacy_Calendars"
        case .screenRecording: anchor = "Privacy_ScreenCapture"
        case .microphone: anchor = "Privacy_Microphone"
        case .speechRecognition: anchor = "Privacy_SpeechRecognition"
        case .fullDiskAccess: anchor = "Privacy_AllFiles"
        case .contacts: anchor = "Privacy_Contacts"
        }
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)") {
            NSWorkspace.shared.open(url)
        }
    }
}
