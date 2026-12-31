import CoreAudio
import Foundation
import Synchronization

// MARK: - Core Audio property helpers

func address(_ selector: AudioObjectPropertySelector,
             _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
    AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
}

func readValue<T: BitwiseCopyable>(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector,
                                   _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
                                   default fallback: T) -> T {
    var addr = address(selector, scope)
    var value = fallback
    var size = UInt32(MemoryLayout<T>.size)
    let status = AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &value)
    return status == noErr ? value : fallback
}

func readString(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
    var addr = address(selector)
    var value: Unmanaged<CFString>?
    var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
    guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &value) == noErr else { return nil }
    return value?.takeRetainedValue() as String?
}

func readIDs(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector,
             _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> [AudioObjectID] {
    var addr = address(selector, scope)
    var size: UInt32 = 0
    guard AudioObjectGetPropertyDataSize(id, &addr, 0, nil, &size) == noErr, size > 0 else { return [] }
    var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
    guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &ids) == noErr else { return [] }
    return ids
}

let systemObject = AudioObjectID(kAudioObjectSystemObject)

struct CSSError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

func check(_ status: OSStatus, _ what: String) throws {
    if status != noErr { throw CSSError("\(what) (error \(status))") }
}

// MARK: - Clock

enum HostClock {
    static let ticksPerSecond: Double = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return 1e9 * Double(info.denom) / Double(info.numer)
    }()
}

// MARK: - Devices

struct OutputDevice {
    let id: AudioObjectID
    let uid: String
    let name: String
    let transport: UInt32

    var isBuiltIn: Bool { transport == kAudioDeviceTransportTypeBuiltIn }
    var isBluetooth: Bool {
        transport == kAudioDeviceTransportTypeBluetooth || transport == kAudioDeviceTransportTypeBluetoothLE
    }
    var kind: String {
        if isBluetooth { return "Bluetooth" }
        switch transport {
        case kAudioDeviceTransportTypeBuiltIn: return "Built in"
        case kAudioDeviceTransportTypeAirPlay: return "AirPlay"
        case kAudioDeviceTransportTypeUSB: return "USB"
        case kAudioDeviceTransportTypeHDMI, kAudioDeviceTransportTypeDisplayPort: return "Display"
        default: return "Speaker"
        }
    }

    var nominalRate: Double { readValue(id, kAudioDevicePropertyNominalSampleRate, default: 48_000) }

    static func all() -> [OutputDevice] {
        readIDs(systemObject, kAudioHardwarePropertyDevices).compactMap { id in
            guard !readIDs(id, kAudioDevicePropertyStreams, kAudioObjectPropertyScopeOutput).isEmpty,
                  let uid = readString(id, kAudioDevicePropertyDeviceUID),
                  let name = readString(id, kAudioObjectPropertyName) else { return nil }
            let transport: UInt32 = readValue(id, kAudioDevicePropertyTransportType, default: 0)
            // Meeting apps' virtual devices and other apps' groups are not speakers.
            if transport == kAudioDeviceTransportTypeVirtual || transport == kAudioDeviceTransportTypeAggregate {
                return nil
            }
            return OutputDevice(id: id, uid: uid, name: name, transport: transport)
        }
    }

    /// Delay in seconds that the device says it adds between a sample's timestamp and the speaker.
    var reportedLatency: Double {
        let scope = kAudioObjectPropertyScopeOutput
        let rate = nominalRate
        let device: UInt32 = readValue(id, kAudioDevicePropertyLatency, scope, default: 0)
        let stream = readIDs(id, kAudioDevicePropertyStreams, scope).first
            .map { readValue($0, kAudioStreamPropertyLatency, default: UInt32(0)) } ?? 0
        return Double(device + stream) / max(rate, 8_000)
    }

    /// How far ahead of playback the device asks for samples.
    var callbackLead: Double {
        let scope = kAudioObjectPropertyScopeOutput
        let rate = nominalRate
        let safety: UInt32 = readValue(id, kAudioDevicePropertySafetyOffset, scope, default: 0)
        let buffer: UInt32 = readValue(id, kAudioDevicePropertyBufferFrameSize, default: 512)
        return Double(safety + 2 * buffer) / max(rate, 8_000)
    }
}

// MARK: - Shared timeline

/// Stereo audio written by one real-time thread and read by one real-time thread per speaker.
/// Each written block also records when it was captured, so every speaker can work out
/// which sample belongs at any moment without talking to the others.
final class Timeline: @unchecked Sendable {
    static let capacity = 1 << 19           // about 11 seconds at 48 kHz
    static let mask = capacity - 1

    let samples: UnsafeMutablePointer<Float>
    let sampleRate: Double
    private let written = Atomic<Int>(0)

    // Seqlock holding (frame, host time).
    private let sequence = Atomic<Int>(0)
    private let anchorFrame = Atomic<Int>(0)
    private let anchorHost = Atomic<UInt64>(0)
    private let peakBits = Atomic<UInt32>(0)
    /// Goes up when a new source takes over, so speakers jump to it instead of gliding.
    private let sourceNumber = Atomic<Int>(0)
    var epoch: Int { sourceNumber.load(ordering: .acquiring) }
    func newSource() { sourceNumber.wrappingAdd(1, ordering: .releasing) }

    init(sampleRate: Double) {
        self.sampleRate = sampleRate
        samples = .allocate(capacity: Self.capacity * 2)
        samples.initialize(repeating: 0, count: Self.capacity * 2)
    }

    deinit { samples.deallocate() }

    var writtenFrames: Int { written.load(ordering: .acquiring) }

    func append(frames: Int, hostTime: UInt64, _ sample: (Int) -> (Float, Float)) {
        let start = written.load(ordering: .relaxed)
        var peak: Float = 0
        for i in 0..<frames {
            let (left, right) = sample(i)
            let slot = ((start + i) & Self.mask) * 2
            samples[slot] = left
            samples[slot + 1] = right
            peak = max(peak, abs(left), abs(right))
        }
        written.store(start + frames, ordering: .releasing)

        let s = sequence.load(ordering: .relaxed)
        sequence.store(s + 1, ordering: .sequentiallyConsistent)
        anchorFrame.store(start, ordering: .sequentiallyConsistent)
        anchorHost.store(hostTime, ordering: .sequentiallyConsistent)
        sequence.store(s + 2, ordering: .sequentiallyConsistent)

        let previous = Float(bitPattern: peakBits.load(ordering: .relaxed))
        peakBits.store(max(peak, previous * 0.97).bitPattern, ordering: .relaxed)
    }

    var peak: Float { Float(bitPattern: peakBits.load(ordering: .relaxed)) }

    func anchor() -> (frame: Int, host: UInt64)? {
        for _ in 0..<8 {
            let before = sequence.load(ordering: .sequentiallyConsistent)
            if before == 0 { return nil }
            if before & 1 == 1 { continue }
            let frame = anchorFrame.load(ordering: .sequentiallyConsistent)
            let host = anchorHost.load(ordering: .sequentiallyConsistent)
            if sequence.load(ordering: .sequentiallyConsistent) == before { return (frame, host) }
        }
        return nil
    }
}

// MARK: - Settings shared with a speaker's real-time thread

enum Channel: Int { case stereo = 0, left = 1, right = 2 }

final class SpeakerControls: @unchecked Sendable {
    private let volumeBits = Atomic<UInt32>(Float(0.5).bitPattern)
    private let delayMicros = Atomic<Int>(0)
    private let channelRaw = Atomic<Int>(0)

    var volume: Float {
        get { Float(bitPattern: volumeBits.load(ordering: .relaxed)) }
        set { volumeBits.store(newValue.bitPattern, ordering: .relaxed) }
    }
    /// Seconds between capture and this device's sample timestamp.
    var delay: Double {
        get { Double(delayMicros.load(ordering: .relaxed)) / 1e6 }
        set { delayMicros.store(Int(newValue * 1e6), ordering: .relaxed) }
    }
    /// How loud a soft, steady hiss plays under the test sounds. Some speakers go to sleep in silence,
    /// then swallow or delay the next short sound. The hiss keeps them playing.
    private let bedBits = Atomic<UInt32>(Float(0).bitPattern)
    var bed: Float {
        get { Float(bitPattern: bedBits.load(ordering: .relaxed)) }
        set { bedBits.store(newValue.bitPattern, ordering: .relaxed) }
    }
    // While lining speakers up, each one plays only in its own turn.
    private let turnBase = Atomic<Int>(0)
    private let turnFrames = Atomic<Int>(1)
    private let turnIndex = Atomic<Int>(0)
    private let turnCount = Atomic<Int>(0)
    func takeTurns(base: Int, frames: Int, index: Int, count: Int) {
        turnBase.store(base, ordering: .relaxed)
        turnFrames.store(max(1, frames), ordering: .relaxed)
        turnIndex.store(index, ordering: .relaxed)
        turnCount.store(count, ordering: .releasing)
    }
    func isMyTurn(_ frame: Int) -> Bool {
        let count = turnCount.load(ordering: .acquiring)
        guard count > 0 else { return true }
        let since = frame - turnBase.load(ordering: .relaxed)
        return since >= 0 && (since / turnFrames.load(ordering: .relaxed)) % count == turnIndex.load(ordering: .relaxed)
    }
    var channel: Channel {
        get { Channel(rawValue: channelRaw.load(ordering: .relaxed)) ?? .stereo }
        set { channelRaw.store(newValue.rawValue, ordering: .relaxed) }
    }
}

// MARK: - Reading the timeline for one speaker

/// Works out which samples belong at a given moment for one speaker, and reads them from the timeline.
/// It glides over the small speed differences between clocks, and jumps when it is far off.
/// One thread at a time may call `render`.
final class TimelineReader: @unchecked Sendable {
    let controls: SpeakerControls
    /// Samples per second that the speaker takes.
    let rate: Double
    private let timeline: Timeline

    // Used only on the rendering thread.
    private var position = -1.0
    private var smoothedError = 0.0
    private var epoch = -1
    private var lastDelay = 0.0
    private var drift = 0.0
    private var gain: Float = 0
    private var noise: UInt32 = 0x2545_F491
    private var hiss: Float = 0

    // Published for the control page.
    private let errorMicros = Atomic<Int>(0)
    private let worstMicros = Atomic<Int>(0)
    private let correctionPPM = Atomic<Int>(0)
    private let resyncs = Atomic<Int>(0)
    private let starved = Atomic<Int>(0)
    private let callbacks = Atomic<Int>(0)

    init(timeline: Timeline, controls: SpeakerControls, rate: Double) {
        self.timeline = timeline
        self.controls = controls
        self.rate = rate
    }

    var stats: [String: Any] {
        ["errorMs": Double(errorMicros.load(ordering: .relaxed)) / 1000,
         "worstMs": Double(worstMicros.load(ordering: .relaxed)) / 1000,
         "speedPpm": correctionPPM.load(ordering: .relaxed),
         "resyncs": resyncs.load(ordering: .relaxed),
         "starved": starved.load(ordering: .relaxed),
         "callbacks": callbacks.load(ordering: .relaxed)]
    }

    /// Hands `put` each of the `frames` samples for a buffer whose first sample belongs at `hostTime`.
    /// Returns false, having given nothing, when the timeline holds no sound for that moment.
    @inline(__always)
    func render(frames: Int, hostTime: UInt64, _ put: (_ frame: Int, _ left: Float, _ right: Float) -> Void) -> Bool {
        callbacks.wrappingAdd(1, ordering: .relaxed)
        guard frames > 0, let anchor = timeline.anchor() else { return false }

        // The sample that belongs at this buffer's start time.
        let elapsed = (Double(hostTime) - Double(anchor.host)) / HostClock.ticksPerSecond
        let delay = controls.delay
        let wanted = Double(anchor.frame) + (elapsed - delay) * timeline.sampleRate
        let nominal = timeline.sampleRate / rate

        var error = wanted - position
        let latest = timeline.epoch
        if latest != epoch || position < 0 || abs(delay - lastDelay) > 0.002 || abs(error) > timeline.sampleRate * 0.08 {
            // Far off (start or pause) or given a new delay: jump, and fade back in.
            lastDelay = delay
            if position >= 0, latest == epoch { resyncs.wrappingAdd(1, ordering: .relaxed) }
            epoch = latest
            position = wanted
            error = 0
            smoothedError = 0
            gain = 0
        }

        // Near enough: nudge the speed slightly, too little to hear, to cancel clock drift.
        let dt = Double(frames) / rate
        smoothedError += (error - smoothedError) * min(1, dt / 0.25)
        let errorSeconds = smoothedError / timeline.sampleRate
        // Bluetooth speakers have been seen running about 0.4% off, so allow for more than that.
        // A narrower limit made such a speaker fall behind, jump and go quiet over and over.
        drift = min(max(drift + errorSeconds * dt * 0.05, -0.006), 0.006)
        let correction = min(max(errorSeconds * 0.4 + drift, -0.008), 0.008)
        correctionPPM.store(Int(correction * 1e6), ordering: .relaxed)
        let worst = Int(abs(errorSeconds) * 1e6)
        if worst > worstMicros.load(ordering: .relaxed) { worstMicros.store(worst, ordering: .relaxed) }
        let step = nominal * (1 + correction)
        errorMicros.store(Int(errorSeconds * 1e6), ordering: .relaxed)

        let last = position + Double(frames) * step + 3
        let newest = timeline.writtenFrames
        guard position >= 2, last < Double(newest), newest - Int(position) < Timeline.capacity - 48_000 else {
            starved.wrappingAdd(1, ordering: .relaxed)
            position += Double(frames) * step
            gain = 0
            return false
        }

        let target = controls.isMyTurn(Int(position)) ? controls.volume : 0
        let bed = controls.bed * controls.volume
        let channel = controls.channel
        let ramp = Float(1 / (0.02 * rate))
        let samples = timeline.samples

        for frame in 0..<frames {
            let whole = Int(position)
            let t = Float(position - Double(whole))
            @inline(__always) func value(_ side: Int) -> Float {
                let a = samples[((whole - 1) & Timeline.mask) * 2 + side]
                let b = samples[(whole & Timeline.mask) * 2 + side]
                let c = samples[((whole + 1) & Timeline.mask) * 2 + side]
                let d = samples[((whole + 2) & Timeline.mask) * 2 + side]
                let m1 = (c - a) * 0.5, m2 = (d - b) * 0.5
                let p = 2 * (b - c) + m1 + m2
                let q = 3 * (c - b) - 2 * m1 - m2
                return ((p * t + q) * t + m1) * t + b
            }
            var left = value(0), right = value(1)
            switch channel {
            case .stereo: break
            case .left: right = left
            case .right: left = right
            }
            gain += min(max(target - gain, -ramp), ramp)
            left *= gain
            right *= gain
            if bed > 0 {
                noise = noise &* 1_664_525 &+ 1_013_904_223
                hiss += (Float(Int32(bitPattern: noise)) / 2_147_483_648 - hiss) * 0.2
                left += hiss * bed
                right += hiss * bed
            }
            put(frame, left, right)
            position += step
        }
        return true
    }
}

// MARK: - One speaker

/// Anything CSS plays through: one of the Mac's own sound outputs, or a speaker reached over the network.
protocol Output: AnyObject {
    var stats: [String: Any] { get }
    func stop()
}

/// A speaker that the Mac itself can play to: built in, Bluetooth, USB and so on.
final class SpeakerOutput: Output, @unchecked Sendable {
    let device: OutputDevice
    let deviceRate: Double

    private let reader: TimelineReader
    private var procID: AudioDeviceIOProcID?

    var stats: [String: Any] { reader.stats }

    init(device: OutputDevice, timeline: Timeline, controls: SpeakerControls) throws {
        self.device = device
        deviceRate = device.nominalRate
        reader = TimelineReader(timeline: timeline, controls: controls, rate: deviceRate)

        try check(AudioDeviceCreateIOProcIDWithBlock(&procID, device.id, nil) { [unowned self] _, _, _, output, when in
            self.render(output, when.pointee)
        }, "Couldn't open \(device.name)")
        let status = AudioDeviceStart(device.id, procID)
        if status != noErr {
            if let procID { AudioDeviceDestroyIOProcID(device.id, procID) }
            procID = nil
            throw CSSError("Couldn't start \(device.name) (error \(status))")
        }
    }

    func stop() {
        guard let procID else { return }
        AudioDeviceStop(device.id, procID)
        AudioDeviceDestroyIOProcID(device.id, procID)
        self.procID = nil
    }

    deinit { stop() }

    private func render(_ output: UnsafeMutablePointer<AudioBufferList>, _ when: AudioTimeStamp) {
        let buffers = UnsafeMutableAudioBufferListPointer(output)
        for buffer in buffers { if let data = buffer.mData { memset(data, 0, Int(buffer.mDataByteSize)) } }

        guard let first = buffers.first, first.mNumberChannels > 0, when.mFlags.contains(.hostTimeValid) else { return }
        let frames = Int(first.mDataByteSize) / (4 * Int(first.mNumberChannels))
        _ = reader.render(frames: frames, hostTime: when.mHostTime) { frame, left, right in
            var index = 0
            for buffer in buffers {
                guard let data = buffer.mData?.assumingMemoryBound(to: Float.self) else { continue }
                let channels = Int(buffer.mNumberChannels)
                for c in 0..<channels where index < 2 {
                    data[frame * channels + c] =
                        (channels == 1 && buffers.count == 1) ? (left + right) * 0.5 : (index == 0 ? left : right)
                    index += 1
                }
            }
        }
    }
}

// MARK: - Where the sound comes from

enum SourceMode: String { case mac, test, align, airplay }

/// Runs on one steady clock and fills the timeline with the Mac's own sound, an iPhone's music or a test click.
final class SoundSource: @unchecked Sendable {
    let timeline: Timeline
    let mode: SourceMode
    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var clockDevice: AudioObjectID
    private let clock: OutputDevice
    private let clockRate: Double
    private var procID: AudioDeviceIOProcID?
    private var clickFrame = 0
    private let stream: StreamBuffer?
    private var hasStarted = false
    /// The timeline frame where the first speaker's turn starts, when lining up.
    let firstTurn: Int
    private let firstFrame: Int

    /// `reuse` lets speakers keep playing without a restart, which would change their Bluetooth delay.
    init(mode: SourceMode, clock: OutputDevice, reuse: Timeline?, stream: StreamBuffer? = nil) throws {
        self.mode = mode
        self.stream = stream
        self.clock = clock
        clockDevice = clock.id
        clockRate = clock.nominalRate

        if mode == .mac {
            // Leave this app out of the capture, or it would record its own output in a loop.
            var pid = ProcessInfo.processInfo.processIdentifier
            var me = AudioObjectID(kAudioObjectUnknown)
            var size = UInt32(MemoryLayout<AudioObjectID>.size)
            var addr = address(kAudioHardwarePropertyTranslatePIDToProcessObject)
            try check(AudioObjectGetPropertyData(systemObject, &addr, UInt32(MemoryLayout<pid_t>.size), &pid, &size, &me),
                      "Couldn't identify this app to the Mac's sound system")
            guard me != kAudioObjectUnknown else {
                throw CSSError("Couldn't leave this app out of the capture, so it stopped to avoid feedback")
            }

            let description = CATapDescription(stereoGlobalTapButExcludeProcesses: [me])
            description.uuid = UUID()
            description.name = "CSS"
            description.isPrivate = true
            description.muteBehavior = .mutedWhenTapped
            try check(AudioHardwareCreateProcessTap(description, &tapID), "Couldn't capture the Mac's sound")

            let settings: [String: Any] = [
                kAudioAggregateDeviceNameKey: "CSS capture",
                kAudioAggregateDeviceUIDKey: UUID().uuidString,
                kAudioAggregateDeviceMainSubDeviceKey: clock.uid,
                kAudioAggregateDeviceIsPrivateKey: true,
                kAudioAggregateDeviceIsStackedKey: false,
                kAudioAggregateDeviceTapAutoStartKey: true,
                kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: clock.uid]],
                kAudioAggregateDeviceTapListKey: [[kAudioSubTapDriftCompensationKey: true,
                                                   kAudioSubTapUIDKey: description.uuid.uuidString]],
            ]
            let status = AudioHardwareCreateAggregateDevice(settings as CFDictionary, &aggregateID)
            if status != noErr {
                AudioHardwareDestroyProcessTap(tapID)
                throw CSSError("Couldn't set up sound capture (error \(status))")
            }
            clockDevice = aggregateID
        }

        let rate: Double = readValue(clockDevice, kAudioDevicePropertyNominalSampleRate, default: 48_000)
        if let reuse, reuse.sampleRate == rate {
            timeline = reuse
            // Leave a second of silence after the last source, so its tail isn't heard again.
            timeline.append(frames: Int(rate), hostTime: mach_absolute_time() - UInt64(HostClock.ticksPerSecond)) { _ in (0, 0) }
        } else {
            timeline = Timeline(sampleRate: rate > 0 ? rate : 48_000)
        }
        firstFrame = timeline.writtenFrames
        firstTurn = timeline.writtenFrames + Int(Sweep.lead * timeline.sampleRate)

        do {
            try check(AudioDeviceCreateIOProcIDWithBlock(&procID, clockDevice, nil) { [unowned self] now, input, inputTime, output, _ in
                for buffer in UnsafeMutableAudioBufferListPointer(output) {
                    if let data = buffer.mData { memset(data, 0, Int(buffer.mDataByteSize)) }
                }
                self.capture(now.pointee, input, inputTime.pointee, output)
                if !self.hasStarted, self.timeline.writtenFrames > self.firstFrame {
                    self.hasStarted = true
                    self.timeline.newSource()
                }
            }, "Couldn't open the sound source")
            try check(AudioDeviceStart(clockDevice, procID), "Couldn't start the sound source")
        } catch {
            stop()
            throw error
        }
    }

    /// True when the device that keeps time has gone or runs at another rate than when this source started.
    func clockChanged(_ devices: [OutputDevice]) -> Bool {
        guard let device = devices.first(where: { $0.uid == clock.uid }) else { return true }
        return device.id != clock.id || device.nominalRate != clockRate
    }

    private func capture(_ now: AudioTimeStamp, _ input: UnsafePointer<AudioBufferList>,
                         _ inputTime: AudioTimeStamp, _ output: UnsafeMutablePointer<AudioBufferList>) {
        if mode != .mac {
            guard let buffer = UnsafeMutableAudioBufferListPointer(output).first, buffer.mNumberChannels > 0 else { return }
            let frames = Int(buffer.mDataByteSize) / (4 * Int(buffer.mNumberChannels))
            if mode == .airplay {
                if let stream {
                    stream.play(into: timeline, frames: frames, hostTime: now.mHostTime)
                } else {
                    timeline.append(frames: frames, hostTime: now.mHostTime) { _ in (0, 0) }
                }
                return
            }
            if mode == .align {
                let written = timeline.writtenFrames
                let turn = Int(Sweep.slot * timeline.sampleRate)
                let rate = timeline.sampleRate
                timeline.append(frames: frames, hostTime: now.mHostTime) { i in
                    let since = written + i - self.firstTurn
                    guard since >= 0 else { return (0, 0) }
                    let v = Float(Sweep.value(at: Double(since % turn) / rate) * 0.7)
                    return (v, v)
                }
                return
            }
            let period = Int(timeline.sampleRate)
            let start = clickFrame
            let rate = timeline.sampleRate
            timeline.append(frames: frames, hostTime: now.mHostTime) { i in
                // A short 1 kHz tick once a second.
                let t = Double((start + i) % period) / rate
                let v = t < 0.03 ? Float(sin(2 * .pi * 1000 * t) * exp(-t * 180) * 0.8) : 0
                return (v, v)
            }
            clickFrame = (start + frames) % period
            return
        }

        let buffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
        // The tap's stream comes after any inputs that the clock device has of its own.
        guard let last = buffers.last, last.mNumberChannels > 0,
              let data = last.mData?.assumingMemoryBound(to: Float.self) else { return }
        let channels = Int(last.mNumberChannels)
        let frames = Int(last.mDataByteSize) / (4 * channels)
        let host = inputTime.mFlags.contains(.hostTimeValid) ? inputTime.mHostTime : now.mHostTime
        timeline.append(frames: frames, hostTime: host) { i in
            let left = data[i * channels]
            return (left, channels > 1 ? data[i * channels + 1] : left)
        }
    }

    func stop() {
        if let procID {
            AudioDeviceStop(clockDevice, procID)
            AudioDeviceDestroyIOProcID(clockDevice, procID)
            self.procID = nil
        }
        if aggregateID != kAudioObjectUnknown {
            AudioHardwareDestroyAggregateDevice(aggregateID)
            aggregateID = AudioObjectID(kAudioObjectUnknown)
        }
        if tapID != kAudioObjectUnknown {
            AudioHardwareDestroyProcessTap(tapID)
            tapID = AudioObjectID(kAudioObjectUnknown)
        }
    }

    deinit { stop() }
}
