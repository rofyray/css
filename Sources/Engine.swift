import AVFoundation
import CoreAudio
import Foundation

struct SpeakerSettings: Codable {
    var name: String
    var enabled = false
    var volume: Float = 0.5
    /// Extra delay in milliseconds, set by ear. Negative plays earlier.
    var trimMs = 0.0
    var channel = 0
}

/// Owns the source and the speakers. Main thread only.
final class Engine {
    private(set) var mode: SourceMode?
    private(set) var problem: String?
    private var source: SoundSource?
    private var outputs: [String: any Output] = [:]
    private var controls: [String: SpeakerControls] = [:]
    private var settings: [String: SpeakerSettings] = [:]
    private var speakerProblems: [String: String] = [:]
    private var sharedDelay = 0.0
    private var devices: [OutputDevice] = []
    /// AirPlay speakers that CSS has been paired with.
    private var network: [NetworkSpeaker] = []
    /// When a network speaker that dropped out may be tried again.
    private var retryAfter: [String: Date] = [:]
    // Finding and pairing AirPlay speakers.
    private var found: [(name: String, host: String, needsCode: Bool)] = []
    private var search: Sender.Running?
    private var hasSearched = false
    private var networkProblem: String?
    private var pairing: Pairing?
    private final class Pairing {
        let name: String, host: String
        var step = "starting"           // starting, code, working or failed
        var message: String?
        var sender: Sender.Running?
        init(name: String, host: String) { self.name = name; self.host = host }
    }
    private var timer: Timer?
    private var phoneTimer: Timer?
    let airplay = AirPlayReceiver()
    /// False after the person picks something else while the iPhone is playing, until the iPhone goes quiet.
    private var followsPhone = true

    init() {
        if let data = UserDefaults.standard.data(forKey: "speakers"),
           let saved = try? JSONDecoder().decode([String: SpeakerSettings].self, from: data) {
            settings = saved
        }
        if let data = UserDefaults.standard.data(forKey: "networkSpeakers"),
           let saved = try? JSONDecoder().decode([NetworkSpeaker].self, from: data) {
            network = saved
        }
        refresh()
        // Speakers come and go, so look again regularly.
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in self?.refresh() }
        phoneTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in self?.followPhone() }
    }

    /// What the last lining up found, for the control page.
    private(set) var alignment: String?
    private var recorder: Recorder?
    private var alignRun = 0
    /// What was playing before the line-up, to go back to.
    private var modeBeforeAlign: SourceMode?

    /// What the person asked for on the control page or in the menu.
    func choose(_ newMode: SourceMode?) {
        if newMode != .align { followsPhone = false }
        switch newMode {
        case .align?: align()
        case let picked?: start(picked)
        case nil: stop()
        }
    }

    /// Starts playing when an iPhone sends music over AirPlay, and stops a while after it ends.
    private func followPhone() {
        let quiet = airplay.buffer.quietFor
        if quiet > 2 { followsPhone = true }
        if quiet < 0.5, followsPhone, mode != .airplay, mode != .align {
            start(.airplay)
            // If it couldn't start, wait for the iPhone's next try instead of retrying twice a second.
            if mode != .airplay { followsPhone = false }
        } else if mode == .airplay, quiet > 30 {
            stop()
        }
    }

    func shutDown() {
        stop()
        airplay.stop()
    }

    func start(_ newMode: SourceMode) {
        // Stop only the source. Speakers that are already playing carry on, so their delay stays the same.
        let previous = source?.timeline
        endAlignment()
        source?.stop()
        source = nil
        mode = nil
        problem = nil
        guard let clock = devices.first(where: \.isBuiltIn) ?? devices.first(where: { !$0.isBluetooth }) ?? devices.first else {
            stop()
            problem = "The Mac has no sound output to keep time with"
            return
        }
        do {
            let fresh = try SoundSource(mode: newMode, clock: clock, reuse: previous, stream: airplay.buffer)
            if fresh.timeline !== previous {
                outputs.values.forEach { $0.stop() }
                outputs = [:]
            }
            source = fresh
            mode = newMode
            refresh()
        } catch {
            stop()
            problem = error.localizedDescription
        }
    }

    private func endAlignment() {
        alignRun += 1
        if let recorder {
            // Cut short, so nobody is listening any more.
            recorder.stop()
            self.recorder = nil
            alignment = nil
        }
        controls.values.forEach { $0.takeTurns(base: 0, frames: 1, index: 0, count: 0) }
    }

    /// Plays a short sound on each speaker in turn, listens with the Mac's microphone,
    /// and sets each speaker's timing so that they all arrive together.
    func align() {
        guard mode != .align else { return }
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: break
        case .notDetermined:
            alignment = "Allow the microphone on your Mac to continue."
            AVCaptureDevice.requestAccess(for: .audio) { granted in
                DispatchQueue.main.async { granted ? self.align() : (self.alignment = Self.needsMicrophone) }
            }
            return
        default:
            alignment = Self.needsMicrophone
            return
        }

        modeBeforeAlign = mode
        // An AirPlay speaker plays seconds late, so each turn needs more room.
        Sweep.patient = devices.contains { settings[$0.uid]?.enabled == true && $0.reportedLatency > 0.5 }
            || network.contains { settings[$0.uid]?.enabled == true }
        start(.align)
        guard let source, mode == .align else { alignment = nil; return }
        let uids = outputs.keys.sorted()
        guard !uids.isEmpty else {
            resumeAfterAlign()
            alignment = "Turn on at least one speaker first."
            return
        }
        let rate = source.timeline.sampleRate
        for (i, uid) in uids.enumerated() {
            controls[uid]?.takeTurns(base: source.firstTurn - Int(0.2 * rate), frames: Int(Sweep.slot * rate),
                                     index: i, count: uids.count)
        }
        let turns = uids.count * Sweep.rounds
        let duration = Sweep.lead + Double(turns) * Sweep.slot + sharedDelay + 1.5
        let recorder: Recorder
        do { recorder = try Recorder(seconds: duration + 2) } catch {
            resumeAfterAlign()
            alignment = error.localizedDescription
            return
        }
        self.recorder = recorder
        alignment = "Listening to each speaker in turn. Keep the room quiet for about \(Int(duration.rounded())) seconds. The soft hiss keeps the speakers awake."
        let run = alignRun

        DispatchQueue.main.asyncAfter(deadline: .now() + duration) { [self] in
            guard run == alignRun, let anchor = source.timeline.anchor() else { return }
            recorder.stop()
            let delay = sharedDelay
            let trims = uids.map { (settings[$0]?.trimMs ?? 0) / 1000 }
            DispatchQueue.global(qos: .userInitiated).async {
                let sound = recorder.recording
                let silent = !sound.contains { $0 != 0 }
                var lags = [[Double]](repeating: [], count: uids.count)
                var probes = [[String]](repeating: [], count: uids.count)
                for turn in 0..<turns {
                    let i = turn % uids.count
                    let frame = Double(source.firstTurn) + Double(turn) * Double(Int(Sweep.slot * rate))
                    let due = Double(anchor.host)
                        + ((frame - Double(anchor.frame)) / rate + delay + trims[i]) * HostClock.ticksPerSecond
                    guard let expected = recorder.seconds(at: due) else { continue }
                    if let lag = Sweep.find(in: sound, rate: recorder.rate, expected: expected) { lags[i].append(lag) }
                    if let wide = Sweep.probe(in: sound, rate: recorder.rate, expected: expected) {
                        probes[i].append(String(format: "%.0f ms x%.1f", wide.lag * 1000, wide.ratio))
                    }
                }
                DispatchQueue.main.async {
                    guard run == self.alignRun else { return }
                    self.probed = Dictionary(uniqueKeysWithValues: zip(uids, probes))
                    self.finishAlignment(uids, lags, silent: silent)
                }
            }
        }
    }

    private static let needsMicrophone =
        "CSS needs the microphone for this. On the Mac, go to System Settings, Privacy & Security, Microphone and turn it on."

    private func finishAlignment(_ uids: [String], _ lags: [[Double]], silent: Bool) {
        recorder = nil
        measured = [:]
        var found: [String: Double] = [:]
        for (uid, values) in zip(uids, lags) {
            measured[uid] = values.map { ($0 * 10_000).rounded() / 10 }
            found[uid] = Sweep.settle(values)
        }
        let name = { (uid: String) in self.settings[uid]?.name ?? "A speaker" }
        let missing = uids.filter { found[$0] == nil }.map(name)

        // A speaker that arrives late plays earlier. The latest one sets the pace for the rest.
        // The measured delay already leaves the current trim out, so the new trim replaces it.
        let wanted = found.mapValues { -$0 * 1000 }
        if wanted.count > 1, let lowest = wanted.values.min() {
            for (uid, value) in wanted { settings[uid]?.trimMs = (value - lowest).rounded() }
            save()
        }

        if silent {
            alignment = "The microphone picked up nothing at all. End any call that is using it, then try again."
        } else if !missing.isEmpty {
            let bluetooth = uids.filter { found[$0] == nil }.allSatisfy { uid in devices.first { $0.uid == uid }?.isBluetooth == true }
            alignment = "Couldn't clearly hear \(missing.joined(separator: " or ")). Check that it's turned up\(bluetooth ? " and set to Bluetooth" : ""), then try again."
                + (wanted.count > 1 ? " The other speakers are lined up." : "")
        } else {
            alignment = uids.count > 1 ? "All \(uids.count) speakers are lined up." : "\(name(uids[0])) can be heard."
        }
        resumeAfterAlign()
    }

    private func resumeAfterAlign() {
        if let modeBeforeAlign { start(modeBeforeAlign) } else { stop() }
    }

    private var measured: [String: [Double]] = [:]
    private var probed: [String: [String]] = [:]

    private func save() {
        if let data = try? JSONEncoder().encode(settings) { UserDefaults.standard.set(data, forKey: "speakers") }
    }

    func stop() {
        endAlignment()
        outputs.values.forEach { $0.stop() }
        outputs = [:]
        source?.stop()
        source = nil
        mode = nil
    }

    func update(uid: String, _ change: (inout SpeakerSettings) -> Void) -> Bool {
        guard var value = settings[uid] else { return false }
        change(&value)
        value.volume = min(max(value.volume, 0), 1)
        // A line-up measures against the timing it started with, so that holds still until the end.
        value.trimMs = recorder == nil ? min(max(value.trimMs, -500), 3000) : settings[uid]?.trimMs ?? 0
        settings[uid] = value
        save()
        speakerProblems[uid] = nil
        refresh()
        return true
    }

    private func saveNetwork() {
        if let data = try? JSONEncoder().encode(network) { UserDefaults.standard.set(data, forKey: "networkSpeakers") }
    }

    /// Looks for AirPlay speakers on the network, for the control page to offer.
    func searchNetwork() {
        guard search == nil else { return }
        found = []
        networkProblem = nil
        do {
            search = try Sender.run(["job": "scan", "skip": AirPlayReceiver.name]) { [weak self] event in
                guard let self else { return }
                guard let event else {
                    search = nil
                    hasSearched = true
                    return
                }
                switch event["event"] as? String {
                case "found":
                    if let name = event["name"] as? String, let host = event["host"] as? String,
                       !found.contains(where: { $0.name == name }) {
                        found.append((name, host, event["needsCode"] as? Bool ?? true))
                    }
                case "error": networkProblem = event["message"] as? String
                default: break
                }
            }
        } catch {
            networkProblem = error.localizedDescription
        }
    }

    /// Starts pairing with a speaker that the search found. Most show a code that the person then types in.
    func pair(host: String) {
        guard let target = found.first(where: { $0.host == host }) else { return }
        cancelPairing()
        guard target.needsCode else {
            if addNetworkSpeaker(name: target.name, host: host, credentials: "") {
                _ = update(uid: "airplay:" + target.name) { $0.enabled = true }
            }
            return
        }
        let attempt = Pairing(name: target.name, host: host)
        pairing = attempt
        do {
            attempt.sender = try Sender.run(["job": "pair", "host": host]) { [weak self, weak attempt] event in
                guard let self, let attempt, pairing === attempt else { return }
                guard let event else {
                    if attempt.step != "failed" {
                        attempt.step = "failed"
                        attempt.message = "Pairing with \(attempt.name) stopped. Try again."
                    }
                    return
                }
                switch event["event"] as? String {
                case "code": attempt.step = "code"
                case "paired":
                    pairing = nil
                    if addNetworkSpeaker(name: attempt.name, host: attempt.host,
                                         credentials: event["credentials"] as? String ?? "") {
                        // The person has just picked this speaker, so it joins in straight away.
                        _ = update(uid: "airplay:" + attempt.name) { $0.enabled = true }
                    } else {
                        networkProblem = "Couldn't keep the pairing with \(attempt.name)."
                    }
                case "error":
                    attempt.step = "failed"
                    attempt.message = event["message"] as? String
                default: break
                }
            }
        } catch {
            attempt.step = "failed"
            attempt.message = error.localizedDescription
        }
    }

    func enterCode(_ code: String) {
        guard let attempt = pairing, attempt.step == "code", let sender = attempt.sender else { return }
        let digits = code.filter(\.isNumber)
        guard !digits.isEmpty, var line = try? JSONSerialization.data(withJSONObject: ["pin": digits]) else { return }
        line.append(10)
        attempt.step = "working"
        do {
            try sender.input.fileHandleForWriting.write(contentsOf: line)
        } catch {
            attempt.step = "failed"
            attempt.message = "Pairing with \(attempt.name) stopped. Try again."
        }
    }

    func cancelPairing() {
        guard let attempt = pairing else { return }
        pairing = nil
        if attempt.sender?.0.isRunning == true { attempt.sender?.0.terminate() }
    }

    /// Takes an AirPlay speaker out of CSS and throws its pairing key away.
    func forget(uid: String) {
        guard network.contains(where: { $0.uid == uid }) else { return }
        network.removeAll { $0.uid == uid }
        saveNetwork()
        PairingKeys.save(nil, for: uid)
        outputs[uid]?.stop()
        outputs[uid] = nil
        settings[uid] = nil
        controls[uid] = nil
        speakerProblems[uid] = nil
        retryAfter[uid] = nil
        save()
        refresh()
    }

    /// Adds an AirPlay speaker that has been paired, or replaces its address and pairing key.
    func addNetworkSpeaker(name: String, host: String, credentials: String) -> Bool {
        let uid = "airplay:" + name
        guard !name.isEmpty, !host.isEmpty, PairingKeys.save(credentials, for: uid) else { return false }
        network.removeAll { $0.uid == uid }
        network.append(NetworkSpeaker(uid: uid, name: name, host: host))
        saveNetwork()
        found.removeAll { $0.name == name }
        outputs[uid]?.stop()
        outputs[uid] = nil
        speakerProblems[uid] = nil
        retryAfter[uid] = nil
        refresh()
        return true
    }

    func refresh() {
        devices = OutputDevice.all()
        for device in devices where settings[device.uid] == nil {
            settings[device.uid] = SpeakerSettings(name: device.name)
        }
        for speaker in network where settings[speaker.uid] == nil {
            settings[speaker.uid] = SpeakerSettings(name: speaker.name)
        }
        if network.contains(where: { settings[$0.uid]?.enabled == true }) { Sender.prepare() }
        guard let source else { return }
        if source.clockChanged(devices) {
            // Headphones were unplugged, or the Mac's output changed its rate. Start again on the clock there is now.
            if mode == .align {
                resumeAfterAlign()
                alignment = "The Mac's sound output changed during the line-up. Try again."
            } else if let mode {
                start(mode)
            }
            return
        }

        // A speaker switched on in the middle of a line-up would play every other speaker's turn, so it waits.
        let isWanted = { [self] (uid: String) in
            settings[uid]?.enabled == true && (mode != .align || outputs[uid] != nil || recorder == nil)
        }
        let wanted = devices.filter { isWanted($0.uid) }
        let wantedNetwork = network.filter { isWanted($0.uid) }

        dropOutputs(keeping: wanted, wantedNetwork)
        updateSharedDelay(wanted, wantedNetwork)
        startOutputs(wanted, wantedNetwork, playing: source.timeline)
    }

    /// Stops the speakers that are no longer wanted, and those that changed or lost their connection.
    private func dropOutputs(keeping wanted: [OutputDevice], _ wantedNetwork: [NetworkSpeaker]) {
        for (uid, output) in outputs {
            if let speaker = output as? SpeakerOutput {
                let match = wanted.first { $0.uid == uid }
                let rate: Double? = match.map { readValue($0.id, kAudioDevicePropertyNominalSampleRate, default: 0) }
                // Bluetooth speakers change rate when a call starts, and get a new id when they reconnect.
                if match == nil || match!.id != speaker.device.id || rate != speaker.deviceRate {
                    speaker.stop()
                    outputs[uid] = nil
                }
            } else if let sender = output as? NetworkOutput {
                if let trouble = sender.problem {
                    speakerProblems[uid] = trouble
                } else if sender.isPlaying {
                    speakerProblems[uid] = nil
                }
                if let host = sender.newHost, let index = network.firstIndex(where: { $0.uid == uid }),
                   network[index].host != host {
                    network[index].host = host
                    saveNetwork()
                }
                let gone = sender.hasEnded
                if gone {
                    // It is tried again after a pause, so a speaker that is off doesn't keep the Mac busy.
                    if sender.problem == nil { speakerProblems[uid] = "The connection to this speaker ended. Trying again." }
                    retryAfter[uid] = Date().addingTimeInterval(8)
                }
                if gone || !wantedNetwork.contains(where: { $0.uid == uid }) {
                    sender.stop()
                    outputs[uid] = nil
                }
            }
        }
    }

    /// Everyone waits for the slowest speaker.
    private func updateSharedDelay(_ wanted: [OutputDevice], _ wantedNetwork: [NetworkSpeaker]) {
        // The recording of a line-up is read with one delay for all of it, so the delay holds still until the end.
        guard recorder == nil else { return }
        let needs = wanted.map { device in
            device.reportedLatency + device.callbackLead - min(0, (settings[device.uid]?.trimMs ?? 0) / 1000)
        } + wantedNetwork.map { speaker in
            NetworkOutput.latency - min(0, (settings[speaker.uid]?.trimMs ?? 0) / 1000)
        }
        let needed = (needs.max() ?? 0) + 0.1
        if needed > sharedDelay || needed < sharedDelay - 0.15 { sharedDelay = needed }
    }

    /// The controls for one speaker, brought up to date with its settings.
    private func tuned(_ uid: String, latency: Double) -> SpeakerControls {
        let setting = settings[uid]!
        let control = controls[uid] ?? SpeakerControls()
        controls[uid] = control
        // A square curve makes the slider feel even.
        control.volume = setting.volume * setting.volume
        control.channel = Channel(rawValue: setting.channel) ?? .stereo
        control.bed = (mode == .align || mode == .test) ? 0.16 : 0
        control.delay = sharedDelay - latency + setting.trimMs / 1000
        return control
    }

    private func startOutputs(_ wanted: [OutputDevice], _ wantedNetwork: [NetworkSpeaker], playing timeline: Timeline) {
        for device in wanted {
            let control = tuned(device.uid, latency: device.reportedLatency)
            if outputs[device.uid] == nil {
                do {
                    outputs[device.uid] = try SpeakerOutput(device: device, timeline: timeline, controls: control)
                    speakerProblems[device.uid] = nil
                } catch {
                    speakerProblems[device.uid] = error.localizedDescription
                }
            }
        }
        for speaker in wantedNetwork {
            let control = tuned(speaker.uid, latency: NetworkOutput.latency)
            guard outputs[speaker.uid] == nil, retryAfter[speaker.uid].map({ $0 < Date() }) ?? true else { continue }
            do {
                guard let credentials = PairingKeys.read(for: speaker.uid) else {
                    throw CSSError("This speaker needs pairing again")
                }
                outputs[speaker.uid] = try NetworkOutput(speaker: speaker, credentials: credentials,
                                                         timeline: timeline, controls: control)
            } catch {
                speakerProblems[speaker.uid] = error.localizedDescription
                retryAfter[speaker.uid] = Date().addingTimeInterval(8)
            }
        }
    }

    /// The Mac using a Bluetooth speaker's microphone drops that speaker to call quality.
    private var bluetoothMicrophone: String? {
        let id: AudioObjectID = readValue(systemObject, kAudioHardwarePropertyDefaultInputDevice, default: 0)
        let transport: UInt32 = readValue(id, kAudioDevicePropertyTransportType, default: 0)
        guard transport == kAudioDeviceTransportTypeBluetooth else { return nil }
        return readString(id, kAudioObjectPropertyName)
    }

    var state: [String: Any] {
        let present = Dictionary(devices.map { ($0.uid, $0) }, uniquingKeysWith: { a, _ in a })
        let remote = Set(network.map(\.uid))
        let speakers: [[String: Any]] = settings
            .filter { present[$0.key] != nil || remote.contains($0.key) || $0.value.enabled }
            .sorted { ($0.value.name, $0.key) < ($1.value.name, $1.key) }
            .map { uid, setting in
                var item: [String: Any] = [
                    "uid": uid, "name": setting.name, "enabled": setting.enabled,
                    "volume": setting.volume, "trimMs": setting.trimMs, "channel": setting.channel,
                    "connected": present[uid] != nil || remote.contains(uid),
                    "kind": present[uid]?.kind ?? (remote.contains(uid) ? "AirPlay" : ""),
                    "playing": outputs[uid] != nil,
                    "latencyMs": (present[uid]?.reportedLatency ?? (remote.contains(uid) ? NetworkOutput.latency : 0)) * 1000,
                    "leadMs": (present[uid]?.callbackLead ?? 0) * 1000,
                    "network": remote.contains(uid),
                ]
                if let output = outputs[uid] { item["stats"] = output.stats }
                if let lags = measured[uid] { item["measuredMs"] = lags }
                if let wide = probed[uid] { item["probe"] = wide }
                if let trouble = speakerProblems[uid] { item["problem"] = trouble }
                return item
            }
        var result: [String: Any] = ["mode": mode?.rawValue ?? "off", "speakers": speakers,
                                     "level": source?.timeline.peak ?? 0, "delayMs": sharedDelay * 1000]
        if let problem = problem ?? airplay.problem { result["problem"] = problem }
        result["airplay"] = ["name": AirPlayReceiver.name, "ready": airplay.isRunning,
                             "receiving": airplay.buffer.quietFor < 0.5] as [String: Any]
        if let alignment { result["alignment"] = alignment }
        var finding: [String: Any] = [
            "searching": search != nil, "searched": hasSearched,
            "found": found.filter { !remote.contains("airplay:" + $0.name) }
                .map { ["name": $0.name, "host": $0.host, "needsCode": $0.needsCode] as [String: Any] },
        ]
        if let networkProblem { finding["problem"] = networkProblem }
        if let pairing { finding["pairing"] = ["name": pairing.name, "step": pairing.step, "message": pairing.message ?? ""] }
        result["network"] = finding
        if let bluetoothMicrophone { result["bluetoothMic"] = bluetoothMicrophone }
        return result
    }
}
