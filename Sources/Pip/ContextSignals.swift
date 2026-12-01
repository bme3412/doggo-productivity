import AppKit
import CoreAudio
import CoreMediaIO
import IOKit.ps

/// Music player state from the notifications Music and Spotify post.
enum MusicState {
    static let notificationNames = ["com.apple.Music.playerInfo", "com.spotify.client.PlaybackStateChanged"]

    /// True for "Playing", false for "Paused"/"Stopped", nil when the payload has no state.
    static func isPlaying(_ userInfo: [AnyHashable: Any]?) -> Bool? {
        guard let state = userInfo?["Player State"] as? String else { return nil }
        return state == "Playing"
    }
}

struct BatteryState: Equatable {
    static let lowThreshold = 15

    let percent: Int
    let charging: Bool

    var isLow: Bool { Self.isLow(percent: percent, charging: charging) }

    static func isLow(percent: Int, charging: Bool) -> Bool {
        !charging && percent <= lowThreshold
    }

    /// The internal battery, or nil on a Mac without one.
    static func current() -> BatteryState? {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let sources = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return nil }
        for source in sources {
            guard let description = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any],
                  description[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
                  let capacity = description[kIOPSCurrentCapacityKey] as? Int,
                  let maximum = description[kIOPSMaxCapacityKey] as? Int, maximum > 0 else { continue }
            let onAC = description[kIOPSPowerSourceStateKey] as? String == kIOPSACPowerValue
            return BatteryState(percent: capacity * 100 / maximum, charging: onAC)
        }
        return nil
    }
}

/// What the Mac is doing around the dogs: music, calls, and battery. No permissions needed.
@MainActor
final class ContextSignals {
    enum Change: Equatable {
        case musicStarted, musicStopped
        case callStarted, callEnded
        case batteryLow(Int)
        case chargerConnected
    }

    /// Apps where an active microphone means a call.
    static let callApps: Set<String> = [
        "us.zoom.xos", "com.microsoft.teams", "com.microsoft.teams2", "com.apple.FaceTime",
        "com.cisco.webexmeetingsapp", "Cisco-Systems.Spark", "com.tinyspeck.slackmacgap"
    ]

    private(set) var isMusicPlaying = false
    private(set) var isOnCall = false
    private(set) var battery: BatteryState?
    var onChange: ((Change) -> Void)?

    private var playing: [String: Bool] = [:]
    private var warnedLowBattery = false
    private var observers: [NSObjectProtocol] = []

    init() {
        let center = DistributedNotificationCenter.default()
        for name in MusicState.notificationNames {
            observers.append(center.addObserver(forName: Notification.Name(name), object: nil, queue: .main) { [weak self] note in
                let isPlaying = MusicState.isPlaying(note.userInfo)
                MainActor.assumeIsolated { self?.musicChanged(source: name, isPlaying: isPlaying) }
            })
        }
        battery = BatteryState.current()
    }

    deinit {
        let center = DistributedNotificationCenter.default()
        for observer in observers { center.removeObserver(observer) }
    }

    /// Call detection: the camera is on, or the microphone is on in a call app or during a calendar meeting.
    static func isOnCall(cameraOn: Bool, microphoneOn: Bool, frontmostBundleID: String?, inMeeting: Bool) -> Bool {
        cameraOn || (microphoneOn && (inMeeting || frontmostBundleID.map(callApps.contains) == true))
    }

    /// Called with each activity sample (every few seconds).
    func poll(frontmostBundleID: String?, inMeeting: Bool) {
        let onCall = Self.isOnCall(cameraOn: Self.cameraInUse(), microphoneOn: Self.microphoneInUse(),
                                   frontmostBundleID: frontmostBundleID, inMeeting: inMeeting)
        if onCall != isOnCall {
            isOnCall = onCall
            onChange?(onCall ? .callStarted : .callEnded)
        }

        let previous = battery
        battery = BatteryState.current()
        guard let battery else { return }
        if battery.charging, previous?.charging == false { onChange?(.chargerConnected) }
        if battery.charging || battery.percent > BatteryState.lowThreshold + 5 { warnedLowBattery = false }
        if battery.isLow, !warnedLowBattery {
            warnedLowBattery = true
            onChange?(.batteryLow(battery.percent))
        }
    }

    private func musicChanged(source: String, isPlaying: Bool?) {
        guard let isPlaying else { return }
        playing[source] = isPlaying
        let nowPlaying = playing.values.contains(true)
        guard nowPlaying != isMusicPlaying else { return }
        isMusicPlaying = nowPlaying
        onChange?(nowPlaying ? .musicStarted : .musicStopped)
    }

    // MARK: - Hardware

    private static func cameraInUse() -> Bool {
        var address = CMIOObjectPropertyAddress(
            mSelector: CMIOObjectPropertySelector(kCMIOHardwarePropertyDevices),
            mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
            mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain))
        let system = CMIOObjectID(kCMIOObjectSystemObject)
        var size: UInt32 = 0
        guard CMIOObjectGetPropertyDataSize(system, &address, 0, nil, &size) == 0, size > 0 else { return false }
        var devices = [CMIOObjectID](repeating: 0, count: Int(size) / MemoryLayout<CMIOObjectID>.size)
        var used: UInt32 = 0
        guard CMIOObjectGetPropertyData(system, &address, 0, nil, size, &used, &devices) == 0 else { return false }
        address.mSelector = CMIOObjectPropertySelector(kCMIODevicePropertyDeviceIsRunningSomewhere)
        for device in devices {
            var running: UInt32 = 0
            var runningUsed: UInt32 = 0
            if CMIOObjectGetPropertyData(device, &address, 0, nil, UInt32(MemoryLayout<UInt32>.size),
                                         &runningUsed, &running) == 0, running != 0 {
                return true
            }
        }
        return false
    }

    private static func microphoneInUse() -> Bool {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultInputDevice,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var device = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device) == noErr,
              device != 0 else { return false }
        address.mSelector = kAudioDevicePropertyDeviceIsRunningSomewhere
        var running: UInt32 = 0
        size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &running) == noErr else { return false }
        return running != 0
    }
}
