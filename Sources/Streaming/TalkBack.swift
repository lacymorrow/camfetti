import AVFoundation
import CryptoKit
import Foundation
import Network

/// Wire format for talking through a camera's speaker: the ONVIF RTSP backchannel
/// (`Require: www.onvif.org/ver20/backchannel`), G.711 at 8 kHz over RTSP-interleaved TCP.
/// Verified on Thingino prudynt (Wyze v3), which offers a `sendonly` track with PCMU/PCMA.
enum TalkBackWire {
    static let require = "www.onvif.org/ver20/backchannel"
    static let sampleRate = 8000.0
    static let samplesPerPacket = 160 // 20 ms

    struct Track: Equatable {
        let control: String
        let payloadType: UInt8 // 0 = PCMU, 8 = PCMA
    }

    /// The `sendonly` audio section of an SDP, if it takes PCMU or PCMA (PCMU preferred).
    static func backchannel(in sdp: String) -> Track? {
        // Swift treats "\r\n" as one Character, so normalize before splitting on "\n".
        let sections = ("\n" + sdp.replacingOccurrences(of: "\r\n", with: "\n")).components(separatedBy: "\nm=").dropFirst()
        for section in sections where section.hasPrefix("audio") && section.contains("a=sendonly") {
            let lines = section.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
            let types = lines.first?.split(separator: " ").dropFirst(3).compactMap { UInt8($0) } ?? []
            var maps: [UInt8: String] = [:]
            for line in lines where line.hasPrefix("a=rtpmap:") {
                let parts = line.dropFirst(9).split(separator: " ", maxSplits: 1)
                if parts.count == 2, let pt = UInt8(parts[0]) { maps[pt] = parts[1].uppercased() }
            }
            func offers(_ pt: UInt8, _ name: String) -> Bool {
                types.contains(pt) && (maps[pt].map { $0.hasPrefix(name) } ?? true)
            }
            let control = lines.first { $0.hasPrefix("a=control:") }.map { String($0.dropFirst(10)) } ?? ""
            if offers(0, "PCMU") { return Track(control: control, payloadType: 0) }
            if offers(8, "PCMA") { return Track(control: control, payloadType: 8) }
        }
        return nil
    }

    /// Absolute URL for a track's control attribute.
    static func controlURL(_ control: String, base: String) -> String {
        if control.lowercased().hasPrefix("rtsp://") || control.lowercased().hasPrefix("rtsps://") { return control }
        if control.isEmpty || control == "*" { return base }
        return base.hasSuffix("/") ? base + control : base + "/" + control
    }

    /// G.711 mu-law.
    static func ulaw(_ sample: Int16) -> UInt8 {
        var x = Int(sample)
        let sign: Int = x < 0 ? 0x80 : 0
        x = min(abs(x), 32635) + 0x84
        var exponent = 7
        var mask = 0x4000
        while exponent > 0 && x & mask == 0 { exponent -= 1; mask >>= 1 }
        let mantissa = (x >> (exponent + 3)) & 0x0F
        return UInt8(~(sign | (exponent << 4) | mantissa) & 0xFF)
    }

    /// G.711 A-law.
    static func alaw(_ sample: Int16) -> UInt8 {
        var x = Int(sample) >> 3
        let sign: Int
        if x >= 0 { sign = 0xD5 } else { sign = 0x55; x = -x - 1 }
        let ends = [0x1F, 0x3F, 0x7F, 0xFF, 0x1FF, 0x3FF, 0x7FF, 0xFFF]
        guard let seg = ends.firstIndex(where: { x <= $0 }) else { return UInt8(0x7F ^ sign) }
        let a = (seg << 4) | ((seg < 2 ? x >> 1 : x >> seg) & 0x0F)
        return UInt8((a ^ sign) & 0xFF)
    }

    /// One RTP packet framed for RTSP interleaved TCP (`$`, channel, length).
    static func interleaved(channel: UInt8, payloadType: UInt8, sequence: UInt16, timestamp: UInt32,
                            ssrc: UInt32, marker: Bool, payload: Data) -> Data {
        var rtp = Data([0x80, (marker ? 0x80 : 0) | payloadType])
        rtp.append(contentsOf: withUnsafeBytes(of: sequence.bigEndian, Array.init))
        rtp.append(contentsOf: withUnsafeBytes(of: timestamp.bigEndian, Array.init))
        rtp.append(contentsOf: withUnsafeBytes(of: ssrc.bigEndian, Array.init))
        rtp.append(payload)
        var frame = Data([0x24, channel])
        frame.append(contentsOf: withUnsafeBytes(of: UInt16(rtp.count).bigEndian, Array.init))
        frame.append(rtp)
        return frame
    }

    /// `Authorization` header for a 401 challenge (Basic or Digest MD5), or nil for anything else.
    static func authorization(challenge: String, method: String, uri: String, username: String, password: String) -> String? {
        let lower = challenge.lowercased()
        if lower.hasPrefix("basic") {
            return "Basic " + Data("\(username):\(password)".utf8).base64EncodedString()
        }
        guard lower.hasPrefix("digest") else { return nil }
        func param(_ name: String) -> String? {
            guard let range = challenge.range(of: "\(name)=\"", options: .caseInsensitive) else { return nil }
            let rest = challenge[range.upperBound...]
            return rest.firstIndex(of: "\"").map { String(rest[..<$0]) }
        }
        guard let realm = param("realm"), let nonce = param("nonce") else { return nil }
        func md5(_ s: String) -> String { Insecure.MD5.hash(data: Data(s.utf8)).map { String(format: "%02x", $0) }.joined() }
        let response = md5("\(md5("\(username):\(realm):\(password)")):\(nonce):\(md5("\(method):\(uri)"))")
        return "Digest username=\"\(username)\", realm=\"\(realm)\", nonce=\"\(nonce)\", uri=\"\(uri)\", response=\"\(response)\""
    }
}

#if os(iOS)
/// Sends the microphone to a camera's speaker. One session per press of Talk.
@MainActor
final class TalkBack {
    enum Failure: Error, Equatable {
        case microphoneDenied, noSpeaker, wrongPassword, unreachable
        /// The camera answered but the phone's microphone would not start. Carries the OSStatus/NSError code.
        case microphone(Int)
    }

    private let url: String
    private let username: String?
    private let password: String?
    private var connection: RTSPLink?
    private let microphone = Microphone()

    init(url: String, username: String?, password: String?) {
        self.url = url
        self.username = username
        self.password = password
    }

    func start() async throws {
        guard await AVAudioApplication.requestRecordPermission() else { throw Failure.microphoneDenied }
        let link = try await RTSPLink.open(url: url, username: username, password: password)
        connection = link
        do {
            try await microphone.start(into: link)
        } catch {
            stop()
            throw (error as? Failure) ?? Failure.microphone((error as NSError).code)
        }
    }

    func stop() {
        microphone.stop()
        connection?.close()
        connection = nil
    }
}

/// Owns the audio session switch and the input engine. AVAudioSession calls are synchronous
/// round trips to the audio server that can stall, so they run on their own queue, never the main thread.
private final class Microphone: @unchecked Sendable {
    private let queue = DispatchQueue(label: "camfetti.talkback.mic", qos: .userInitiated)
    private var engine: AVAudioEngine?

    func start(into link: RTSPLink) async throws {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            queue.async {
                do { try self.startOnQueue(into: link); cont.resume() } catch { cont.resume(throwing: error) }
            }
        }
    }

    func stop() {
        queue.async {
            guard let engine = self.engine else { return }
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
            self.engine = nil
            // Back to the app's normal playback session (see AppModel.configureAudioSession).
            let session = AVAudioSession.sharedInstance()
            try? session.setCategory(.playback, mode: .moviePlayback, options: [.mixWithOthers])
            try? session.setActive(true)
        }
    }

    private func startOnQueue(into link: RTSPLink) throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .mixWithOthers, .allowBluetoothHFP])
        try session.setActive(true)
        guard session.isInputAvailable else { throw TalkBack.Failure.microphone(-1) }
        let engine = AVAudioEngine()
        let input = engine.inputNode
        // Tap with the hardware format (nil) and build the converter from the first real buffer.
        // Asking the node for its format right after switching from .playback can return a stale,
        // unusable format on a device, so nothing here depends on it.
        let resampler = Resampler(packetizer: Packetizer(link: link))
        input.installTap(onBus: 0, bufferSize: 1024, format: nil) { @Sendable buffer, _ in resampler.push(buffer) }
        engine.prepare()
        do { try engine.start() } catch { input.removeTap(onBus: 0); throw error }
        self.engine = engine
    }
}

/// Converts mic buffers (whatever the hardware gives) to 8 kHz mono Int16. Runs on the audio tap thread.
private final class Resampler: @unchecked Sendable {
    private let packetizer: Packetizer
    private let outFormat = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: TalkBackWire.sampleRate,
                                          channels: 1, interleaved: true)!
    private var converter: AVAudioConverter?

    init(packetizer: Packetizer) { self.packetizer = packetizer }

    func push(_ buffer: AVAudioPCMBuffer) {
        let inFormat = buffer.format
        guard inFormat.sampleRate > 0, buffer.frameLength > 0 else { return }
        if converter?.inputFormat != inFormat { converter = AVAudioConverter(from: inFormat, to: outFormat) }
        guard let converter else { return }
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * TalkBackWire.sampleRate / inFormat.sampleRate) + 32
        guard let out = AVAudioPCMBuffer(pcmFormat: outFormat, frameCapacity: capacity) else { return }
        nonisolated(unsafe) var fed = false
        var error: NSError?
        converter.convert(to: out, error: &error) { _, status in
            if fed { status.pointee = .noDataNow; return nil }
            fed = true
            status.pointee = .haveData
            return buffer
        }
        guard error == nil, out.frameLength > 0, let samples = out.int16ChannelData?[0] else { return }
        packetizer.push(Array(UnsafeBufferPointer(start: samples, count: Int(out.frameLength))))
    }
}

/// Cuts 8 kHz samples into 20 ms G.711 RTP packets. Runs on the audio tap thread.
private final class Packetizer: @unchecked Sendable {
    private let link: RTSPLink
    private let lock = NSLock()
    private var pending: [Int16] = []
    private var sequence = UInt16.random(in: .min ... .max)
    private var timestamp = UInt32.random(in: .min ... .max)
    private let ssrc = UInt32.random(in: .min ... .max)
    private var first = true

    init(link: RTSPLink) { self.link = link }

    func push(_ samples: [Int16]) {
        lock.lock(); defer { lock.unlock() }
        pending.append(contentsOf: samples)
        let n = TalkBackWire.samplesPerPacket
        while pending.count >= n {
            let chunk = pending.prefix(n)
            pending.removeFirst(n)
            let payload = Data(chunk.map { link.payloadType == 8 ? TalkBackWire.alaw($0) : TalkBackWire.ulaw($0) })
            link.send(TalkBackWire.interleaved(channel: link.channel, payloadType: link.payloadType, sequence: sequence,
                                              timestamp: timestamp, ssrc: ssrc, marker: first, payload: payload))
            first = false
            sequence &+= 1
            timestamp &+= UInt32(n)
        }
    }
}

/// Minimal RTSP client for the backchannel: DESCRIBE, SETUP the sendonly track, PLAY, then send RTP.
/// Signs in once on a 401 challenge and never retries a rejected password (cameras lock out).
final class RTSPLink: @unchecked Sendable {
    let payloadType: UInt8
    let channel: UInt8 = 0
    private let connection: NWConnection
    private let queue: DispatchQueue
    private var keepAlive: Task<Void, Never>?

    private init(connection: NWConnection, queue: DispatchQueue, payloadType: UInt8) {
        self.connection = connection
        self.queue = queue
        self.payloadType = payloadType
    }

    static func open(url: String, username: String?, password: String?) async throws -> RTSPLink {
        guard let parts = URLComponents(string: url), let host = parts.host else { throw TalkBack.Failure.unreachable }
        var clean = parts
        clean.user = nil; clean.password = nil
        let base = clean.string ?? url
        let queue = DispatchQueue(label: "camfetti.talkback")
        let connection = NWConnection(host: NWEndpoint.Host(host), port: NWEndpoint.Port(integerLiteral: UInt16(parts.port ?? 554)), using: .tcp)
        let session = Session(connection: connection, queue: queue,
                              username: username ?? parts.user ?? "", password: password ?? parts.password ?? "")
        do {
            try await session.ready()
            let describe = try await session.request("DESCRIBE", base, headers: ["Accept": "application/sdp"])
            guard describe.status == 200, let track = TalkBackWire.backchannel(in: describe.body) else { throw TalkBack.Failure.noSpeaker }
            let contentBase = describe.header("Content-Base") ?? base
            let setup = try await session.request("SETUP", TalkBackWire.controlURL(track.control, base: contentBase),
                                                  headers: ["Transport": "RTP/AVP/TCP;unicast;interleaved=0-1"])
            guard setup.status == 200, let id = setup.header("Session")?.split(separator: ";").first.map(String.init) else {
                throw TalkBack.Failure.noSpeaker
            }
            session.sessionID = id
            let play = try await session.request("PLAY", contentBase, headers: ["Range": "npt=0.000-"])
            guard play.status == 200 else { throw TalkBack.Failure.noSpeaker }
            let link = RTSPLink(connection: connection, queue: queue, payloadType: track.payloadType)
            link.drain()
            link.keepAlive = Task.detached { [session] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(25))
                    if Task.isCancelled { break }
                    session.fire("GET_PARAMETER", contentBase)
                }
            }
            link.teardown = { session.fire("TEARDOWN", contentBase) }
            return link
        } catch {
            connection.cancel()
            throw error
        }
    }

    private var teardown: (() -> Void)?

    func send(_ data: Data) {
        connection.send(content: data, completion: .contentProcessed { _ in })
    }

    func close() {
        keepAlive?.cancel()
        teardown?()
        let connection = connection
        queue.asyncAfter(deadline: .now() + 0.3) { connection.cancel() }
    }

    /// After PLAY the camera only sends replies and RTCP; read and drop them so TCP never backs up.
    private func drain() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] _, _, done, error in
            if done || error != nil { return }
            self?.drain()
        }
    }

    /// Request/response before PLAY.
    private final class Session: @unchecked Sendable {
        struct Response: Sendable {
            let status: Int
            let headers: [String: String]
            let body: String
            func header(_ name: String) -> String? { headers[name.lowercased()] }
        }

        let connection: NWConnection
        let queue: DispatchQueue
        let username: String
        let password: String
        var sessionID: String?
        private var cseq = 0
        private var authorization: ((String, String) -> String?)?
        private var buffer = Data()

        init(connection: NWConnection, queue: DispatchQueue, username: String, password: String) {
            self.connection = connection
            self.queue = queue
            self.username = username
            self.password = password
        }

        func ready() async throws {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                nonisolated(unsafe) var resumed = false
                connection.stateUpdateHandler = { state in
                    guard !resumed else { return }
                    switch state {
                    case .ready: resumed = true; cont.resume()
                    case .failed, .cancelled: resumed = true; cont.resume(throwing: TalkBack.Failure.unreachable)
                    case .waiting: resumed = true; cont.resume(throwing: TalkBack.Failure.unreachable)
                    default: break
                    }
                }
                connection.start(queue: queue)
            }
        }

        func request(_ method: String, _ uri: String, headers: [String: String] = [:]) async throws -> Response {
            let first = try await exchange(method, uri, headers: headers)
            guard first.status == 401 else { return first }
            // One sign-in per challenge. A second 401 means the password is wrong: stop.
            guard authorization == nil, let challenge = first.header("WWW-Authenticate"),
                  TalkBackWire.authorization(challenge: challenge, method: method, uri: uri,
                                             username: username, password: password) != nil else {
                throw TalkBack.Failure.wrongPassword
            }
            let user = username, pass = password
            authorization = { m, u in TalkBackWire.authorization(challenge: challenge, method: m, uri: u, username: user, password: pass) }
            let second = try await exchange(method, uri, headers: headers)
            if second.status == 401 { throw TalkBack.Failure.wrongPassword }
            return second
        }

        /// Fire-and-forget request after PLAY (keepalive, teardown). Replies are drained.
        func fire(_ method: String, _ uri: String) {
            connection.send(content: message(method, uri, headers: [:]), completion: .contentProcessed { _ in })
        }

        private func message(_ method: String, _ uri: String, headers: [String: String]) -> Data {
            cseq += 1
            var text = "\(method) \(uri) RTSP/1.0\r\nCSeq: \(cseq)\r\nUser-Agent: CamFetti\r\nRequire: \(TalkBackWire.require)\r\n"
            if let sessionID { text += "Session: \(sessionID)\r\n" }
            if let auth = authorization?(method, uri) { text += "Authorization: \(auth)\r\n" }
            for (k, v) in headers { text += "\(k): \(v)\r\n" }
            return Data((text + "\r\n").utf8)
        }

        private func exchange(_ method: String, _ uri: String, headers: [String: String]) async throws -> Response {
            let data = message(method, uri, headers: headers)
            return try await Timeout.run(.seconds(6)) { [self] in
                try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                    connection.send(content: data, completion: .contentProcessed { error in
                        if error != nil { cont.resume(throwing: TalkBack.Failure.unreachable) } else { cont.resume() }
                    })
                }
                while true {
                    if let response = parse() { return response }
                    buffer.append(try await receive())
                }
            }
        }

        private func receive() async throws -> Data {
            try await withCheckedThrowingContinuation { cont in
                connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, done, error in
                    if let data, !data.isEmpty { cont.resume(returning: data) }
                    else if error != nil || done { cont.resume(throwing: TalkBack.Failure.unreachable) }
                    else { cont.resume(returning: Data()) }
                }
            }
        }

        private func parse() -> Response? {
            guard let end = buffer.range(of: Data("\r\n\r\n".utf8)) else { return nil }
            let head = String(decoding: buffer[..<end.lowerBound], as: UTF8.self)
            var lines = head.components(separatedBy: "\r\n")
            let statusLine = lines.removeFirst().split(separator: " ")
            var headers: [String: String] = [:]
            for line in lines {
                guard let colon = line.firstIndex(of: ":") else { continue }
                headers[line[..<colon].lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            }
            let length = Int(headers["content-length"] ?? "0") ?? 0
            guard buffer.count - end.upperBound >= length else { return nil }
            let bodyEnd = end.upperBound + length
            let body = String(decoding: buffer[end.upperBound..<bodyEnd], as: UTF8.self)
            buffer.removeSubrange(..<bodyEnd)
            return Response(status: statusLine.count > 1 ? Int(statusLine[1]) ?? 0 : 0, headers: headers, body: body)
        }
    }
}
#endif
