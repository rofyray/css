import Foundation
import Synchronization

/// A speaker reached over the network with AirPlay, instead of through the Mac's own sound system.
struct NetworkSpeaker: Codable {
    var uid: String
    var name: String
    var host: String
}

/// Pairing keys for network speakers. They are kept in a file that only this user can read,
/// in CSS's own folder. The Mac's keychain would ask for the password again after every rebuild
/// of an app that isn't signed with an Apple developer certificate.
enum PairingKeys {
    private static var file: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("CSS/pairing.json")
    }

    private static var all: [String: String] {
        guard let data = try? Data(contentsOf: file) else { return [:] }
        return (try? JSONDecoder().decode([String: String].self, from: data)) ?? [:]
    }

    static func read(for uid: String) -> String? { all[uid] }

    @discardableResult
    static func save(_ key: String?, for uid: String) -> Bool {
        var keys = all
        keys[uid] = key
        let folder = file.deletingLastPathComponent()
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            // Made empty and private first, so the keys are never in a file that others can read.
            if !FileManager.default.fileExists(atPath: file.path) {
                FileManager.default.createFile(atPath: file.path, contents: nil, attributes: [.posixPermissions: 0o600])
            }
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
            try JSONEncoder().encode(keys).write(to: file)
            return true
        } catch {
            return false
        }
    }
}

/// The sender is a small Python program (Sender/airplay_sender.py) that speaks AirPlay with pyatv.
/// build.sh puts the program and its own Python inside the app.
enum Sender {
    static var python: URL? {
        guard let url = Bundle.main.resourceURL?.appendingPathComponent("python/bin/python3") else { return nil }
        return FileManager.default.isExecutableFile(atPath: url.path) ? url : nil
    }
    static var script: URL? { Bundle.main.url(forResource: "airplay_sender", withExtension: "py") }
    static let missing = "This copy of CSS is missing its AirPlay sender. Download CSS again."

    typealias Running = (Process, input: Pipe, output: Pipe)
    private static let lock = NSLock()
    private static var spare: Running?

    private static func start() throws -> Running {
        guard let python, let script else { throw CSSError(missing) }
        let process = Process(), input = Pipe(), output = Pipe()
        process.executableURL = python
        // On its own (-I), whatever Python the person has set up. Writing its cache (-B) would break the app's signature.
        process.arguments = ["-I", "-B", script.path]
        process.standardInput = input
        process.standardOutput = output
        // What the sender has to say about its troubles, for whoever looks into one.
        let log = FileManager.default.temporaryDirectory.appendingPathComponent("css-sender.log")
        let size = (try? FileManager.default.attributesOfItem(atPath: log.path)[.size] as? Int) ?? nil
        if size == nil || size! > 1_000_000 { FileManager.default.createFile(atPath: log.path, contents: nil) }
        let errors = FileHandle(forWritingAtPath: log.path)
        errors?.seekToEndOfFile()
        process.standardError = errors ?? FileHandle.nullDevice
        try process.run()
        return (process, input, output)
    }

    /// Python takes seconds to load the AirPlay library, so one sender is kept waiting, loaded and ready.
    static func prepare() {
        lock.withLock {
            if spare?.0.isRunning != true { spare = try? start() }
        }
    }

    /// A sender that waits for its first line: what to do, as JSON.
    static func launch() throws -> Running {
        let waiting = lock.withLock { () -> Running? in
            defer { spare = nil }
            return spare?.0.isRunning == true ? spare : nil
        }
        let sender = try waiting ?? start()
        DispatchQueue.global().asyncAfter(deadline: .now() + 4) { prepare() }
        return sender
    }

    /// Calls `each` with every JSON line the sender writes.
    static func listen(to output: Pipe, _ each: @escaping ([String: Any]) -> Void, ended: (() -> Void)? = nil) {
        // The handler runs for one piece of output at a time, so the unfinished line needs no lock.
        final class Pending: @unchecked Sendable { var data = Data() }
        let pending = Pending()
        output.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            guard !data.isEmpty else {
                handle.readabilityHandler = nil
                ended?()
                return
            }
            pending.data.append(data)
            while let end = pending.data.firstIndex(of: 10) {
                let line = pending.data[pending.data.startIndex..<end]
                pending.data = Data(pending.data[pending.data.index(after: end)...])
                if let event = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] { each(event) }
            }
        }
    }

    /// Starts a sender on a job other than playing. What it says arrives on the main thread,
    /// and `nil` when it has finished. Keep hold of the result until then.
    static func run(_ job: [String: Any], _ each: @escaping ([String: Any]?) -> Void) throws -> Running {
        let sender = try launch()
        listen(to: sender.output, { event in DispatchQueue.main.async { each(event) } },
               ended: { DispatchQueue.main.async { each(nil) } })
        var line = try JSONSerialization.data(withJSONObject: job)
        line.append(10)
        try sender.input.fileHandleForWriting.write(contentsOf: line)
        return sender
    }

    static func nanoseconds(_ host: UInt64) -> Int { Int(Double(host) / HostClock.ticksPerSecond * 1e9) }
}

/// Plays the timeline on one network speaker. A thread works out the samples that belong at each moment
/// and hands them to the sender, which gets them to the speaker in time for that moment.
final class NetworkOutput: Output, @unchecked Sendable {
    /// Seconds from handing a sample to the sender until the speaker plays it: the 1.5 s that AirPlay
    /// asks for, and a little kept in hand for the trip through the sender.
    static let latency = 1.95
    static let rate = 44_100.0

    let speaker: NetworkSpeaker
    private let reader: TimelineReader
    private let process: Process
    private let input: Pipe
    private let stopped = Atomic<Bool>(false)
    private let finished = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    private var report: [String: Any] = [:]
    private var trouble: String?
    private var moved: String?

    /// True once the sender has gone, whatever the reason.
    var hasEnded: Bool { !process.isRunning }
    var problem: String? { lock.withLock { trouble } }
    var isPlaying: Bool { lock.withLock { report["sender"] as? String == "playing" } }
    /// The speaker's address now, if the sender found it at another one than CSS knew.
    var newHost: String? { lock.withLock { moved } }
    var stats: [String: Any] {
        var all = reader.stats
        lock.withLock { for (key, value) in report { all[key] = value } }
        return all
    }

    init(speaker: NetworkSpeaker, credentials: String, timeline: Timeline, controls: SpeakerControls) throws {
        self.speaker = speaker
        reader = TimelineReader(timeline: timeline, controls: controls, rate: Self.rate)
        let launched = try Sender.launch()
        process = launched.0
        input = launched.input

        Sender.listen(to: launched.output) { [weak self] event in
            guard let self else { return }
            lock.withLock {
                switch event["event"] as? String {
                case "error": self.trouble = event["message"] as? String ?? "The AirPlay sender stopped"
                case "moved": self.moved = event["host"] as? String
                case "status":
                    self.report["missedMs"] = event["missedMs"]
                    self.report["inHandMs"] = event["inHandMs"]
                case let other?: self.report["sender"] = other
                default: break
                }
            }
        }

        let start = mach_absolute_time()
        let header: [String: Any] = [
            "job": "play", "host": speaker.host, "name": speaker.name, "credentials": credentials, "now": Sender.nanoseconds(start),
            "firstPlaysAt": Sender.nanoseconds(start) + Int(Self.latency * 1e9),
        ]
        var line = try JSONSerialization.data(withJSONObject: header)
        line.append(10)
        try input.fileHandleForWriting.write(contentsOf: line)

        let thread = Thread { [self] in
            feed(from: start)
            finished.signal()
        }
        thread.name = "CSS network speaker"
        thread.qualityOfService = .userInteractive
        thread.start()
    }

    private func feed(from start: UInt64) {
        let chunk = 441                                   // 10 ms
        let descriptor = input.fileHandleForWriting.fileDescriptor
        let ticksPerSample = HostClock.ticksPerSecond / Self.rate
        var bytes = [UInt8](repeating: 0, count: chunk * 4)
        var sent = 0

        while !stopped.load(ordering: .relaxed), process.isRunning {
            let now = Double(mach_absolute_time())
            // The moment this chunk's first sample is handed over. The speaker plays it `latency` later.
            let due = Double(start) + Double(sent) * ticksPerSample
            // A sample handed over at T carries the sound from T - delay, and the timeline holds sound up to about now.
            let ready = now + (reader.controls.delay - 0.03) * HostClock.ticksPerSecond
            if due + Double(chunk) * ticksPerSample > ready {
                usleep(4000)
                continue
            }
            // After a long stall, catch up with silence instead of sound that is too late to play.
            let late = now - due > 0.6 * HostClock.ticksPerSecond
            var filled = false
            if !late {
                filled = bytes.withUnsafeMutableBufferPointer { buffer in
                    reader.render(frames: chunk, hostTime: UInt64(due)) { frame, left, right in
                        let l = Int16((left.isFinite ? max(-1, min(1, left)) : 0) * 32767)
                        let r = Int16((right.isFinite ? max(-1, min(1, right)) : 0) * 32767)
                        buffer[frame * 4] = UInt8(truncatingIfNeeded: l >> 8)
                        buffer[frame * 4 + 1] = UInt8(truncatingIfNeeded: l)
                        buffer[frame * 4 + 2] = UInt8(truncatingIfNeeded: r >> 8)
                        buffer[frame * 4 + 3] = UInt8(truncatingIfNeeded: r)
                    }
                }
            }
            if !filled { for i in bytes.indices { bytes[i] = 0 } }

            var done = 0
            while done < bytes.count {
                let wrote = bytes.withUnsafeBytes { write(descriptor, $0.baseAddress! + done, bytes.count - done) }
                if wrote > 0 { done += wrote } else if errno != EINTR { return }
            }
            sent += chunk
        }
    }

    func stop() {
        guard !stopped.exchange(true, ordering: .relaxed) else { return }
        let process = process, writer = input.fileHandleForWriting, finished = finished
        DispatchQueue.global().async {
            // The thread may be stuck handing sound to a sender that has stopped taking it.
            if finished.wait(timeout: .now() + 1) == .timedOut {
                process.terminate()
                finished.wait()
            }
            // With no more sound coming, the sender hangs up on the speaker and goes.
            try? writer.close()
            for _ in 0..<30 where process.isRunning { usleep(100_000) }
            if process.isRunning { process.terminate() }
        }
    }

    deinit { stop() }
}
