import Foundation
import Network

/// Discord's local IPC transport. All connection state is confined to `queue`.
final class DiscordRPC {
    struct Playback {
        var title = ""
        var artist = ""
        var artwork = ""
        var trackURL = ""
        var playing = false
        var position: Double = 0
        var duration: Double = 0
    }

    private let queue = DispatchQueue(label: "app.diecloude.discord-rpc")
    private let clientID = SettingsState.defaultDiscordClientID
    private(set) var status = "off"
    var onStatusChanged: ((String) -> Void)?
    private var lastStart: Double?
    private var lastDuration: Double = 0
    private var lastNonce: String?
    private var hadEndpoint = false
    private var stopPending = false

    private func setStatus(_ value: String) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.status != value else { return }
            self.status = value
            self.onStatusChanged?(value)
        }
    }
    private var enabled = false
    private var connection: NWConnection?
    private var retry: DispatchWorkItem?
    private var generation = 0
    private var socketIndex = 0
    private let socketPaths: [String]
    private var connectionTimeout: DispatchWorkItem?
    private var ready = false
    private var buffer = Data()
    private var playback = Playback()
    private var lastActivity = ""
    private var lastSentAt = Date.distantPast

    init(socketPaths overrides: [String]? = nil) {
        if let overrides { socketPaths = overrides; return }
        let env = ProcessInfo.processInfo.environment
        var directories: [String] = []
        for directory in [env["XDG_RUNTIME_DIR"], env["TMPDIR"], env["TMP"], env["TEMP"], "/tmp"] {
            guard let directory, directory.hasPrefix("/") else { continue }
            let normalized = (directory as NSString).standardizingPath
            if !directories.contains(normalized) { directories.append(normalized) }
        }
        if directories.isEmpty { directories = ["/tmp"] }
        socketPaths = directories.flatMap { directory in
            (0..<10).map { (directory as NSString).appendingPathComponent("discord-ipc-\($0)") }
        }
    }

    func setEnabled(_ value: Bool) {
        queue.async { [self] in
            guard self.enabled != value else { return }
            self.enabled = value
            if value {
                if self.stopPending { self.disconnect() }
                self.socketIndex = 0
                self.hadEndpoint = false
                self.setStatus("connecting")
                self.connect()
            } else {
                self.setStatus("off")
                if self.ready {
                    self.stopPending = true
                    self.retry?.cancel()
                    self.ready = false
                    let current = self.generation
                    self.sendActivity(nil) { [weak self] in
                        guard let self, self.generation == current, !self.enabled else { return }
                        self.disconnect()
                    }
                    // Bound the shutdown even when the desktop won't consume the packet.
                    self.queue.asyncAfter(deadline: .now()+0.35) { [weak self] in
                        guard let self, self.generation == current, !self.enabled else { return }
                        self.disconnect()
                    }
                } else { self.disconnect() }
            }
        }
    }

    func update(_ playback: Playback) {
        queue.async {
            self.playback = playback
            self.publish()
        }
    }

    private func connect() {
        guard enabled, connection == nil else { return }
        // Avoid delaying the search across absent socket paths. Discord can
        // live under TMPDIR or /tmp, and can restart on any of ten indices.
        while socketIndex < socketPaths.count && !FileManager.default.fileExists(atPath: socketPaths[socketIndex]) {
            socketIndex += 1
        }
        if socketIndex == socketPaths.count {
            setStatus(hadEndpoint ? "error" : "desktopMissing")
            socketIndex = 0
            hadEndpoint = false
            let work = DispatchWorkItem { [weak self] in self?.connect() }
            retry = work
            queue.asyncAfter(deadline: .now() + 5, execute: work)
            return
        }
        let path = socketPaths[socketIndex]
        hadEndpoint = true
        setStatus("connecting")
        let connection = NWConnection(to: .unix(path: path), using: .tcp)
        self.connection = connection
        generation += 1
        let current = generation
        connection.stateUpdateHandler = { [weak self, weak connection] state in
            guard let self, let connection, self.generation == current else { return }
            switch state {
            case .ready:
                self.sendFrame(opcode: 0, object: ["v": 1, "client_id": self.clientID])
                self.receive(connection, generation: current)
            case .waiting, .failed, .cancelled:
                self.reconnect(generation: current)
            default: break
            }
        }
        let timeout = DispatchWorkItem { [weak self] in self?.reconnect(generation: current) }
        connectionTimeout = timeout
        queue.asyncAfter(deadline: .now() + 5, execute: timeout)
        connection.start(queue: queue)
    }

    private func receive(_ connection: NWConnection, generation: Int) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self, weak connection] data, _, complete, error in
            guard let self, let connection, self.generation == generation else { return }
            if let data { self.buffer.append(data) }
            guard self.consumeFrames() else { self.reconnect(generation: generation); return }
            if complete || error != nil { self.reconnect(generation: generation); return }
            self.receive(connection, generation: generation)
        }
    }

    private func consumeFrames() -> Bool {
        while buffer.count >= 8 {
            let bytes = [UInt8](buffer.prefix(8))
            let opcode = UInt32(bytes[0]) | UInt32(bytes[1]) << 8 | UInt32(bytes[2]) << 16 | UInt32(bytes[3]) << 24
            let length = Int(UInt32(bytes[4]) | UInt32(bytes[5]) << 8 | UInt32(bytes[6]) << 16 | UInt32(bytes[7]) << 24)
            guard length <= 1_048_576 else { return false }
            guard buffer.count >= 8 + length else { return true }
            let payload = buffer.subdata(in: 8..<(8 + length))
            buffer.removeSubrange(0..<(8 + length))
            switch opcode {
            case 1:
                if let object = (try? JSONSerialization.jsonObject(with: payload)) as? [String: Any],
                   let event = object["evt"] as? String {
                    if event == "READY", !ready, enabled {
                        ready = true
                        connectionTimeout?.cancel()
                        connectionTimeout = nil
                        lastActivity = ""
                        lastStart = nil
                        setStatus("connected")
                        publish()
                    } else if event == "ERROR", enabled, !ready || object["nonce"] as? String == lastNonce {
                        return false
                    }
                }
            case 2: return false
            case 3: sendFrame(opcode: 4, data: payload)
            default: break
            }
        }
        return true
    }

    private func publish() {
        guard ready, enabled else { return }
        let title = playback.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let artist = playback.artist.trimmingCharacters(in: .whitespacesAndNewlines)
        guard playback.playing, !title.isEmpty else {
            if lastActivity != "clear" { sendActivity(nil); lastActivity = "clear"; lastStart = nil }
            return
        }
        // Keep private track URLs/artwork local; no implied public visibility.
        // Track location participates only in local identity/deduplication.
        var activity: [String: Any] = ["details": String(title.prefix(128)),
                                      "state": String((artist.isEmpty ? "SoundCloud" : artist).prefix(128)),
                                      "type": 2]
        let position = playback.position.isFinite ? min(604799, max(0, playback.position)) : 0
        let duration = playback.duration.isFinite ? min(604800, max(0, playback.duration)) : 0
        let key = "\(title)\n\(artist)\n\(playback.trackURL)"
        let now = Date().timeIntervalSince1970
        let start: Double? = duration > position && duration < 604800 ? now - position : nil
        let drift = (start != nil && lastStart != nil) ? abs(start! - lastStart!) : 0
        guard key != lastActivity || abs(duration-lastDuration) > 1 ||
            (start != nil) != (lastStart != nil) || drift > 2.5 else { return }
        // Preserve immediate track/pause changes, coalesce rapid scrub updates.
        if key == lastActivity && Date().timeIntervalSince(lastSentAt) < 2 { return }
        if let start {
            activity["timestamps"] = ["start": Int(start), "end": Int(start + duration)]
        }
        sendActivity(activity)
        lastActivity = key
        lastStart = start
        lastDuration = duration
        lastSentAt = Date()
    }

    private func sendActivity(_ activity: [String: Any]?, completion: (() -> Void)? = nil) {
        let nonce = UUID().uuidString
        lastNonce = nonce
        sendFrame(opcode: 1, object: ["cmd": "SET_ACTIVITY", "args": ["pid": ProcessInfo.processInfo.processIdentifier, "activity": activity as Any? ?? NSNull()], "nonce": nonce], completion: completion)
    }

    private func sendFrame(opcode: UInt32, object: [String: Any], completion: (() -> Void)? = nil) {
        guard let data = try? JSONSerialization.data(withJSONObject: object) else { completion?(); return }
        sendFrame(opcode: opcode, data: data, completion: completion)
    }

    private func sendFrame(opcode: UInt32, data: Data, completion: (() -> Void)? = nil) {
        var op = opcode.littleEndian
        var length = UInt32(data.count).littleEndian
        var frame = Data(bytes: &op, count: 4)
        frame.append(Data(bytes: &length, count: 4))
        frame.append(data)
        let current = generation
        connection?.send(content: frame, completion: .contentProcessed { [weak self] error in
            guard let self, self.generation == current else { return }
            if error != nil { self.reconnect(generation: current) }
            else { completion?() }
        })
    }

    private func reconnect(generation: Int) {
        guard self.generation == generation else { return }
        disconnect()
        guard enabled, !socketPaths.isEmpty else { return }
        socketIndex += 1
        let work = DispatchWorkItem { [weak self] in self?.connect() }
        retry = work
        queue.asyncAfter(deadline: .now() + 0.1, execute: work)
    }

    private func disconnect() {
        generation += 1
        retry?.cancel()
        retry = nil
        connectionTimeout?.cancel()
        connectionTimeout = nil
        connection?.stateUpdateHandler = nil
        connection?.cancel()
        connection = nil
        ready = false
        stopPending = false
        lastNonce = nil
        lastStart = nil
        buffer.removeAll()
        lastActivity = ""
    }
}
