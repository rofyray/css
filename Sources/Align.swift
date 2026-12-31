import Accelerate
import AVFoundation
import CoreAudio
import Foundation

/// The sound each speaker plays in turn, and how to find it again in a recording.
enum Sweep {
    static let length = 0.12            // seconds
    /// True while a speaker that plays seconds late (AirPlay) takes part. Set before a line-up starts.
    static var patient = false
    static var slot: Double { patient ? 3.0 : 1.5 }     // seconds given to each speaker's turn
    static var lead: Double { patient ? 4.0 : 2.5 }     // time before the first turn, while speakers wake up and settle
    /// Usually 3. `defaults write local.cee.surround alignRounds 9` gives more turns when looking into a problem.
    static var rounds: Int {
        let asked = UserDefaults.standard.integer(forKey: "alignRounds")
        return asked > 0 ? asked : 3
    }
    static var searchBefore: Double { patient ? 0.3 : 0.1 }
    static var searchAfter: Double { patient ? 2.4 : 1.2 }

    /// A rising tone from 700 Hz to 6 kHz. `quadrature` shifts it a quarter turn.
    static func value(at t: Double, quadrature: Bool = false) -> Double {
        guard t >= 0, t < length else { return 0 }
        let phase = 2 * Double.pi * (700 * t + (6000 - 700) * t * t / (2 * length))
        let window = 0.5 - 0.5 * cos(2 * .pi * t / length)
        return (quadrature ? cos(phase) : sin(phase)) * window
    }

    /// Seconds from `expected` to where the sweep starts in the recording, or nil if it can't be heard.
    static func find(in recording: [Float], rate: Double, expected: Double) -> Double? {
        guard let found = look(in: recording, rate: rate, expected: expected, before: searchBefore, after: searchAfter),
              found.ratio > 8 else { return nil }      // It has to stand well clear of the room's usual noise.
        return found.lag
    }

    /// The strongest match around `expected`, however weak, and how many times it stands above the usual level.
    /// For finding out why a speaker can't be heard: a ratio near 4 is plain noise.
    static func probe(in recording: [Float], rate: Double, expected: Double) -> (lag: Double, ratio: Double)? {
        let before = min(searchBefore, expected)
        let after = min(searchAfter, Double(recording.count) / rate - expected - length - 0.01)
        guard after > 0 else { return nil }
        return look(in: recording, rate: rate, expected: expected, before: before, after: after)
    }

    private static func look(in recording: [Float], rate: Double, expected: Double,
                             before: Double, after: Double) -> (lag: Double, ratio: Double)? {
        let size = Int(length * rate)
        let first = Int((expected - before) * rate)
        let count = Int((before + after) * rate)
        guard first >= 0, count > 0, first + count + size <= recording.count else { return nil }

        var strength = [Float](repeating: 0, count: count)
        for quadrature in [false, true] {
            let template = (0..<size).map { Float(value(at: Double($0) / rate, quadrature: quadrature)) }
            var match = [Float](repeating: 0, count: count)
            recording.withUnsafeBufferPointer {
                vDSP_conv($0.baseAddress! + first, 1, template, 1, &match, 1, vDSP_Length(count), vDSP_Length(size))
            }
            for i in 0..<count { strength[i] += match[i] * match[i] }
        }
        for i in 0..<count { strength[i] = strength[i].squareRoot() }

        guard let peak = strength.max(), peak > 0 else { return nil }
        let typical = strength.sorted()[count / 2]
        // Echoes can be louder than the direct sound, so take the first strong arrival.
        guard var at = strength.firstIndex(where: { $0 > peak * 0.6 }) else { return nil }
        while at + 1 < count, strength[at + 1] > strength[at] { at += 1 }
        return (Double(at) / rate - before, Double(peak / max(typical, .leastNormalMagnitude)))
    }

    /// The middle of several measurements, if enough of them agree.
    static func settle(_ lags: [Double]) -> Double? {
        guard lags.count >= 2 else { return nil }
        let middle = lags.sorted()[lags.count / 2]
        let close = lags.filter { abs($0 - middle) < 0.015 }
        guard close.count >= 2 else { return nil }
        return close.reduce(0, +) / Double(close.count)
    }
}

/// Records the Mac's own microphone for a few seconds, in memory only.
final class Recorder: @unchecked Sendable {
    let rate: Double
    private let device: AudioObjectID
    private let samples: UnsafeMutablePointer<Float>
    private let capacity: Int
    private var count = 0
    private var marks: [(frame: Int, host: UInt64)] = []
    private var procID: AudioDeviceIOProcID?

    init(seconds: Double) throws {
        guard let mic = readIDs(systemObject, kAudioHardwarePropertyDevices).first(where: {
            let transport: UInt32 = readValue($0, kAudioDevicePropertyTransportType, default: 0)
            return transport == kAudioDeviceTransportTypeBuiltIn
                && !readIDs($0, kAudioDevicePropertyStreams, kAudioObjectPropertyScopeInput).isEmpty
        }) else { throw CSSError("This Mac has no built-in microphone to listen with") }
        device = mic
        rate = readValue(mic, kAudioDevicePropertyNominalSampleRate, default: 48_000.0)
        capacity = Int(seconds * rate)
        samples = .allocate(capacity: capacity)
        samples.initialize(repeating: 0, count: capacity)
        marks.reserveCapacity(capacity / 32)

        try check(AudioDeviceCreateIOProcIDWithBlock(&procID, device, nil) { [unowned self] _, input, when, _, _ in
            guard let buffer = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input)).first,
                  buffer.mNumberChannels > 0,
                  let data = buffer.mData?.assumingMemoryBound(to: Float.self) else { return }
            let channels = Int(buffer.mNumberChannels)
            let frames = min(Int(buffer.mDataByteSize) / (4 * channels), self.capacity - self.count)
            guard frames > 0, self.marks.count < self.marks.capacity else { return }
            self.marks.append((self.count, when.pointee.mHostTime))
            for i in 0..<frames { self.samples[self.count + i] = data[i * channels] }
            self.count += frames
        }, "Couldn't open the microphone")
        let status = AudioDeviceStart(device, procID)
        if status != noErr { stop(); throw CSSError("Couldn't start the microphone (error \(status))") }
    }

    func stop() {
        guard let procID else { return }
        AudioDeviceStop(device, procID)
        AudioDeviceDestroyIOProcID(device, procID)
        self.procID = nil
    }

    deinit { stop(); samples.deallocate() }

    /// Call after stop().
    var recording: [Float] { Array(UnsafeBufferPointer(start: samples, count: count)) }

    /// Where a moment falls in the recording, in seconds. Call after stop().
    func seconds(at host: Double) -> Double? {
        guard let mark = marks.last(where: { Double($0.host) <= host }) else { return nil }
        return Double(mark.frame) / rate + (host - Double(mark.host)) / HostClock.ticksPerSecond
    }
}
