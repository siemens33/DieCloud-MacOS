import Foundation
import Darwin

// The production service receives only this private synthetic socket path.
// No running Discord client, account, profile or remote endpoint is touched.
enum SettingsState {
    static let defaultDiscordClientID = "1305221998971486258"
}

func require(_ condition: @autoclosure () -> Bool, _ why: String) {
    precondition(condition(), why)
}

final class MockDiscord {
    let path = "/tmp/dc-rpc-qa-" + UUID().uuidString
    let listener: Int32
    private let lock = NSLock()
    private var client: Int32 = -1
    private var frames: [(UInt32, Data)] = []
    private let queue = DispatchQueue(label: "mock-discord")

    init() {
        listener = socket(AF_UNIX, SOCK_STREAM, 0)
        require(listener >= 0, "could not create isolated mock socket")
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        let bytes = Array(path.utf8)
        withUnsafeMutableBytes(of: &address.sun_path) { storage in
            require(bytes.count < storage.count, "mock path too long")
            for (i,b) in bytes.enumerated() { storage[i] = b }
        }
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(listener, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        require(result == 0 && listen(listener, 1) == 0, "mock socket failed to bind")
        queue.async { [weak self] in self?.serve() }
    }

    private func read(_ fd: Int32, count: Int) -> Data? {
        var data = Data(count: count)
        var offset = 0
        while offset < count {
            let got = data.withUnsafeMutableBytes { raw in
                recv(fd, raw.baseAddress!.advanced(by: offset), count-offset, 0)
            }
            if got <= 0 { return nil }
            offset += got
        }
        return data
    }

    private func serve() {
        while true {
            let fd = accept(listener, nil, nil)
            if fd < 0 { return }
            lock.lock(); client = fd; lock.unlock()
            while let header = read(fd, count: 8) {
                let b = [UInt8](header)
                let op = UInt32(b[0]) | UInt32(b[1]) << 8 | UInt32(b[2]) << 16 | UInt32(b[3]) << 24
                let n = Int(UInt32(b[4]) | UInt32(b[5]) << 8 | UInt32(b[6]) << 16 | UInt32(b[7]) << 24)
                guard n <= 1_048_576, let data = read(fd, count: n) else { break }
                lock.lock(); frames.append((op,data)); lock.unlock()
            }
            lock.lock(); client = -1; lock.unlock()
            close(fd)
        }
    }

    private func transmit(_ fd: Int32, _ data: Data) {
        data.withUnsafeBytes { bytes in
            var offset = 0
            while offset < data.count {
                let written = Darwin.send(fd, bytes.baseAddress!.advanced(by: offset), data.count-offset, 0)
                require(written > 0, "mock write failed")
                offset += written
            }
        }
    }

    func send(_ op: UInt32, _ json: String) {
        let payload = Data(json.utf8)
        var opcode = op.littleEndian, size = UInt32(payload.count).littleEndian
        var header = Data(bytes: &opcode, count: 4)
        header.append(Data(bytes: &size, count: 4))
        lock.lock(); let fd = client; lock.unlock()
        require(fd >= 0, "mock has no client")
        transmit(fd, header.prefix(3))
        Thread.sleep(forTimeInterval: 0.02)
        transmit(fd, header.dropFirst(3))
        transmit(fd, payload.prefix(1))
        Thread.sleep(forTimeInterval: 0.02)
        transmit(fd, payload.dropFirst(1))
    }

    func pop() -> (UInt32, Data)? {
        lock.lock(); defer { lock.unlock() }
        return frames.isEmpty ? nil : frames.removeFirst()
    }

    func drop() {
        lock.lock(); defer { lock.unlock() }
        if client >= 0 { _ = shutdown(client, SHUT_RDWR) }
    }

    func finish() {
        drop()
        close(listener)
        unlink(path)
    }
}

func awaitFrame(_ server: MockDiscord, timeout: Double = 8) -> (UInt32, Data) {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if let frame = server.pop() { return frame }
        RunLoop.current.run(until: Date().addingTimeInterval(0.02))
    }
    fatalError("Timed out waiting for isolated mock RPC frame")
}

func expectActivity(_ frame: (UInt32,Data), title: String?) {
    require(frame.0 == 1, "wrong activity opcode")
    let packet = try! JSONSerialization.jsonObject(with: frame.1) as! [String:Any]
    require(packet["cmd"] as? String == "SET_ACTIVITY", "missing SET_ACTIVITY")
    let args = packet["args"] as! [String:Any]
    if let title {
        let activity = args["activity"] as! [String:Any]
        require(activity["details"] as? String == title && activity["state"] as? String == "Synthetic Artist", "metadata mismatch")
        require(activity["type"] as? Int == 2, "wrong presence type")
        require(!String(decoding: frame.1, as: UTF8.self).contains("SHOULD_NEVER_LEAK"), "URL/secret leaked")
    } else { require(args["activity"] is NSNull, "missing clear activity") }
}

signal(SIGPIPE, SIG_IGN)
let mock = MockDiscord()
defer { mock.finish() }
let rpc = DiscordRPC(socketPaths: [mock.path])
func playback(_ title: String, playing: Bool = true, position: Double = 4) -> DiscordRPC.Playback {
    .init(title: title, artist: "Synthetic Artist", artwork: "SHOULD_NEVER_LEAK",
          trackURL: "https://soundcloud.com/test?secret_token=SHOULD_NEVER_LEAK",
          playing: playing, position: position, duration: 180)
}
func handshake() {
    let frame = awaitFrame(mock)
    let json = try! JSONSerialization.jsonObject(with: frame.1) as! [String:Any]
    require(frame.0 == 0 && json["client_id"] as? String == SettingsState.defaultDiscordClientID, "incorrect fixed client ID")
    mock.send(1, "{\"evt\":\"READY\"}")
}
rpc.update(playback("A"));rpc.setEnabled(true)
handshake()
expectActivity(awaitFrame(mock), title: "A")
rpc.update(playback("A", position: 4.1))
mock.send(3, "{\"ping\":1}")
let pong = awaitFrame(mock)
require(pong.0 == 4 && String(decoding: pong.1, as: UTF8.self) == "{\"ping\":1}", "duplicate progress or bad pong")
rpc.update(playback("B"))
expectActivity(awaitFrame(mock), title: "B")
rpc.update(playback("B", playing: false))
expectActivity(awaitFrame(mock), title: nil)
rpc.update(playback("B"))
expectActivity(awaitFrame(mock), title: "B")
mock.drop()
handshake()
expectActivity(awaitFrame(mock), title: "B")
rpc.setEnabled(false)
expectActivity(awaitFrame(mock), title: nil)
RunLoop.current.run(until: Date().addingTimeInterval(0.1))
require(rpc.status == "off", "off status not reflected")
print("PASS: macOS local mock Discord handshake, fragmented packets, pong, deduplication, pause, reconnect and disable")
