import Foundation
import Synchronization

/// Sound arriving from an iPhone, waiting to be played.
/// One thread writes it as it arrives, and the sound source's real-time thread reads it.
final class StreamBuffer: @unchecked Sendable {
    static let capacity = 1 << 18           // frames, about 5 seconds at 48 kHz
    static let mask = capacity - 1

    let rate: Double
    private let samples: UnsafeMutablePointer<Int16>
    private let written = Atomic<Int>(0)
    private let lastWrite = Atomic<UInt64>(0)

    // Used only on the real-time thread.
    private var position = 0.0
    private var flowing = false
    private var fill = 0.0
    private var idle = 0.0

    init(rate: Double) {
        self.rate = rate
        samples = .allocate(capacity: Self.capacity * 2)
        samples.initialize(repeating: 0, count: Self.capacity * 2)
    }

    deinit { samples.deallocate() }

    /// Adds interleaved stereo samples.
    func write(_ incoming: UnsafeBufferPointer<Int16>) {
        let start = written.load(ordering: .relaxed)
        let frames = incoming.count / 2
        for i in 0..<frames {
            let slot = ((start + i) & Self.mask) * 2
            samples[slot] = incoming[i * 2]
            samples[slot + 1] = incoming[i * 2 + 1]
        }
        written.store(start + frames, ordering: .releasing)
        lastWrite.store(mach_absolute_time(), ordering: .relaxed)
    }

    /// Seconds since sound last arrived.
    var quietFor: Double {
        let last = lastWrite.load(ordering: .relaxed)
        guard last > 0 else { return .infinity }
        return Double(mach_absolute_time() &- last) / HostClock.ticksPerSecond
    }

    /// Fills the next stretch of the timeline. The phone's clock and the Mac's never match exactly,
    /// so this plays a hair faster or slower to keep about a quarter of a second in hand.
    func play(into timeline: Timeline, frames: Int, hostTime: UInt64) {
        let newest = Double(written.load(ordering: .acquiring))
        let target = rate * 0.25
        var ahead = newest - position
        if flowing, ahead > rate * 1.5 || ahead < 0 { flowing = false }
        if !flowing {
            // Wait for a cushion of fresh sound, then start close behind the newest of it.
            guard newest - idle >= target, quietFor < 0.5 else {
                if quietFor >= 0.5 { idle = newest }
                timeline.append(frames: frames, hostTime: hostTime) { _ in (0, 0) }
                return
            }
            position = newest - target
            ahead = target
            fill = target
            flowing = true
        }

        fill += (ahead - fill) * 0.05
        let adjust = min(max((fill - target) / rate * 0.05, -0.005), 0.005)
        let step = rate / timeline.sampleRate * (1 + adjust)
        guard ahead > Double(frames) * step + 4 else {
            // Ran dry: the phone paused or the network stalled.
            flowing = false
            idle = newest
            timeline.append(frames: frames, hostTime: hostTime) { _ in (0, 0) }
            return
        }

        let samples = self.samples
        var at = position
        timeline.append(frames: frames, hostTime: hostTime) { _ in
            let whole = Int(at)
            let t = Float(at - Double(whole))
            @inline(__always) func value(_ side: Int) -> Float {
                let a = Float(samples[((whole - 1) & Self.mask) * 2 + side])
                let b = Float(samples[(whole & Self.mask) * 2 + side])
                let c = Float(samples[((whole + 1) & Self.mask) * 2 + side])
                let d = Float(samples[((whole + 2) & Self.mask) * 2 + side])
                let m1 = (c - a) * 0.5, m2 = (d - b) * 0.5
                let p = 2 * (b - c) + m1 + m2
                let q = 3 * (c - b) - 2 * m1 - m2
                return (((p * t + q) * t + m1) * t + b) / 32_768
            }
            at += step
            return (value(0), value(1))
        }
        position = at
    }
}

/// Makes this Mac show up on an iPhone as one AirPlay speaker, and collects the music sent to it.
/// The receiving is done by Shairport Sync, a separate open-source program that build-airplay.sh builds.
final class AirPlayReceiver {
    static let name = "CSS"
    let buffer = StreamBuffer(rate: 48_000)
    private let helper: URL?
    private var process: Process?
    private var failures = 0
    private var started = Date()
    private var quitting = false
    private let pidFile = FileManager.default.temporaryDirectory.appendingPathComponent("css-airplay.pid")
    private(set) var problem: String?

    init() {
        helper = Bundle.main.url(forAuxiliaryExecutable: "shairport-sync")
        stopLeftover()
        launch()
    }

    var isInstalled: Bool { helper != nil }
    var isRunning: Bool { process?.isRunning == true }

    /// If CSS was force-quit, its receiver can be left running and holding the port. Stop that one first.
    private func stopLeftover() {
        guard let text = try? String(contentsOf: pidFile, encoding: .utf8),
              let pid = pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines)), pid > 1 else { return }
        var path = [CChar](repeating: 0, count: 4096)
        guard proc_pidpath(pid, &path, UInt32(path.count)) > 0,
              String(cString: path).hasSuffix("/shairport-sync") else { return }
        kill(pid, SIGTERM)
        for _ in 0..<20 where kill(pid, 0) == 0 { usleep(50_000) }
    }

    private func launch() {
        guard let helper, process == nil, !quitting else { return }
        // The Mac's own AirPlay receiver already uses ports 5000 and 7000.
        let settings = """
        general = { name = "\(Self.name)"; port = 5088; udp_port_base = 6101; output_backend = "stdout"; mdns_backend = "dns-sd"; volume_range_db = 40; };
        stdout = { output_rate = 48000; output_format = "S16_LE"; output_channels = 2; };

        """
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("css-airplay.conf")
        let task = Process()
        let pipe = Pipe()
        do {
            try settings.write(to: file, atomically: true, encoding: .utf8)
            task.executableURL = helper
            task.arguments = ["-c", file.path]
            task.standardInput = FileHandle.nullDevice
            task.standardOutput = pipe
            task.standardError = FileHandle.nullDevice
            task.terminationHandler = { [weak self] _ in DispatchQueue.main.async { self?.ended() } }
            try task.run()
        } catch {
            problem = "Couldn't start AirPlay: \(error.localizedDescription)"
            return
        }
        process = task
        problem = nil
        started = Date()
        try? "\(task.processIdentifier)".write(to: pidFile, atomically: true, encoding: .utf8)

        let buffer = self.buffer
        Thread.detachNewThread {
            let descriptor = pipe.fileHandleForReading.fileDescriptor
            let size = 16_384
            let bytes = UnsafeMutableRawPointer.allocate(byteCount: size + 4, alignment: 2)
            defer { bytes.deallocate() }
            var held = 0        // bytes of a frame that has only partly arrived
            while true {
                let got = read(descriptor, bytes + held, size)
                if got < 0, errno == EINTR { continue }
                if got <= 0 { break }
                let total = held + got
                let whole = total - total % 4
                buffer.write(UnsafeBufferPointer(start: bytes.assumingMemoryBound(to: Int16.self), count: whole / 2))
                held = total - whole
                if held > 0 { memmove(bytes, bytes + whole, held) }
            }
        }
    }

    private func ended() {
        process = nil
        guard !quitting else { return }
        failures = Date().timeIntervalSince(started) > 60 ? 1 : failures + 1
        if failures >= 3 { problem = "AirPlay keeps stopping on the Mac. Quit CSS and open it again." }
        DispatchQueue.main.asyncAfter(deadline: .now() + Double(min(5 * failures, 60))) { [weak self] in self?.launch() }
    }

    func stop() {
        quitting = true
        process?.terminate()
        try? FileManager.default.removeItem(at: pidFile)
    }
}
