import Foundation
import Network
import Security

/// Classic ADB over TCP (Quest IP:5555) with RSA AUTH pairing — the same
/// handshake as quest-fly__7.html: CNXN, device sends AUTH token, we sign
/// it with our RSA 2048 key, unknown key -> send public key blob and the
/// user taps Allow in the headset, then CNXN and a persistent shell: stream.
///
/// No timeout races the AUTH read: abandoning a pending read is what broke
/// RSA signing in an earlier rebuild. The only timeout is on the initial
/// TCP connect, and it cancels the whole connection.
final class AdbClient {
    var onStatus: ((String) -> Void)?
    var onDisconnect: ((String) -> Void)?

    private enum Cmd {
        static let cnxn: UInt32 = 0x4e584e43
        static let auth: UInt32 = 0x48545541
        static let open: UInt32 = 0x4e45504f
        static let okay: UInt32 = 0x59414b4f
        static let wrte: UInt32 = 0x45545257
        static let clse: UInt32 = 0x45534c43
    }

    private struct Message {
        let cmd: UInt32
        let arg0: UInt32
        let arg1: UInt32
        let data: Data
    }

    enum AdbError: LocalizedError {
        case message(String)
        var errorDescription: String? {
            switch self { case .message(let m): return m }
        }
    }

    private let queue = DispatchQueue(label: "questfly.adb")
    private let lock = NSLock()
    private var conn: NWConnection?
    private var buffer = Data()
    private var inbox: [Message] = []
    private var waiters: [CheckedContinuation<Message, Error>] = []
    private var closedError: Error?
    private var shellRemoteId: UInt32 = 0
    private var shellOpening: CheckedContinuation<UInt32, Error>?
    private var writeAck: CheckedContinuation<Void, Error>?
    private var writing = false
    private var pendingLine: String?
    private var userDisconnected = false

    // MARK: - Connect + AUTH handshake

    func connect(host: String, port: UInt16) async throws {
        let key = try AdbKey.loadOrCreate()
        guard key.selfTest() else {
            throw AdbError.message("RSA key self-test failed. Delete and reinstall the app to mint a fresh key.")
        }
        guard let nwPort = NWEndpoint.Port(rawValue: port) else {
            throw AdbError.message("Bad port \(port).")
        }
        let connection = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: .tcp)
        lock.lock(); conn = connection; closedError = nil; userDisconnected = false; lock.unlock()
        try await waitReady(connection, host: host, port: port)
        receiveLoop(connection)

        try await send(Cmd.cnxn, 0x01000001, 4096, Data("host::features=shell_v2\0".utf8))
        var sentSignature = false
        while true {
            let msg = try await nextMessage()
            if msg.cmd == Cmd.cnxn {
                break
            }
            if msg.cmd == Cmd.auth && msg.arg0 == 1 {
                if !sentSignature {
                    sentSignature = true
                    let sig = try key.sign(token: msg.data)
                    try await send(Cmd.auth, 2, 0, sig)
                } else {
                    onStatus?("Tap Allow in the headset to pair this iPhone…")
                    try await send(Cmd.auth, 3, 0, key.publicKeyBlob())
                }
            }
        }
        try await openShell()
    }

    private func waitReady(_ connection: NWConnection, host: String, port: UInt16) async throws {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            var resumed = false
            let resumeLock = NSLock()
            func resume(_ result: Result<Void, Error>) {
                resumeLock.lock()
                if resumed { resumeLock.unlock(); return }
                resumed = true
                resumeLock.unlock()
                cont.resume(with: result)
            }
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    resume(.success(()))
                case .failed(let error):
                    resume(.failure(AdbError.message(
                        "Can't reach Quest at \(host):\(port) (\(error.localizedDescription)). " +
                        "Same WiFi? ADB WiFi on port 5555 enabled? Local Network permission allowed for Quest Fly?")))
                case .waiting(let error):
                    // Often Local Network permission denied, or host unreachable.
                    resume(.failure(AdbError.message(
                        "Can't reach Quest at \(host):\(port) (\(error.localizedDescription)). " +
                        "Check same WiFi, Quest IP, port 5555 enabled, and allow Local Network for Quest Fly in iOS Settings.")))
                    connection.cancel()
                case .cancelled:
                    resume(.failure(AdbError.message("Connection cancelled.")))
                default:
                    break
                }
            }
            connection.start(queue: queue)
            // Whole-connection connect timeout only; never races an AUTH read.
            queue.asyncAfter(deadline: .now() + 10) {
                resume(.failure(AdbError.message(
                    "Timed out connecting to \(host):\(port). Same WiFi? Right IP? " +
                    "ADB WiFi on port 5555 enabled on the Quest?")))
                connection.cancel()
            }
        }
    }

    private func openShell() async throws {
        let remote: UInt32 = try await withCheckedThrowingContinuation { cont in
            lock.lock(); shellOpening = cont; lock.unlock()
            Task {
                do {
                    try await send(Cmd.open, 1, 0, Data("shell:\0".utf8))
                } catch {
                    lock.lock(); let c = shellOpening; shellOpening = nil; lock.unlock()
                    c?.resume(throwing: error)
                }
            }
        }
        lock.lock(); shellRemoteId = remote; lock.unlock()
    }

    func disconnect() {
        lock.lock(); userDisconnected = true; let c = conn; lock.unlock()
        c?.cancel()
        failAll(AdbError.message("Disconnected."))
    }

    // MARK: - Shell writing (one WRTE outstanding, latest line wins)

    func sendShellLine(_ line: String) {
        lock.lock()
        if writing {
            pendingLine = line
            lock.unlock()
            return
        }
        writing = true
        lock.unlock()
        Task { [weak self] in
            guard let self else { return }
            var current: String? = line
            while let line = current {
                do {
                    try await writeAndWaitAck(line)
                } catch {
                    lock.lock(); writing = false; pendingLine = nil; lock.unlock()
                    notifyDisconnect(error)
                    return
                }
                lock.lock()
                current = pendingLine
                pendingLine = nil
                if current == nil { writing = false }
                lock.unlock()
            }
        }
    }

    private func writeAndWaitAck(_ line: String) async throws {
        let remote: UInt32 = {
            lock.lock(); defer { lock.unlock() }
            return shellRemoteId
        }()
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            lock.lock(); writeAck = cont; lock.unlock()
            Task {
                do {
                    try await send(Cmd.wrte, 1, remote, Data((line + "\n").utf8))
                } catch {
                    lock.lock(); let c = writeAck; writeAck = nil; lock.unlock()
                    c?.resume(throwing: error)
                }
            }
        }
    }

    func zeroAll() {
        let cmd = FlyMath.props.map { "setprop debug.oculus.headlock.\($0) 0" }
            .joined(separator: "; ")
        sendShellLine(cmd + "; setprop debug.oculus.headlock 0")
    }

    // MARK: - Wire protocol

    private func send(_ cmd: UInt32, _ arg0: UInt32, _ arg1: UInt32, _ data: Data) async throws {
        guard let connection = conn else { throw AdbError.message("Not connected.") }
        var packet = Data()
        var checksum: UInt32 = 0
        for b in data { checksum &+= UInt32(b) }
        for v in [cmd, arg0, arg1, UInt32(data.count), checksum, cmd ^ 0xffffffff] {
            var le = v.littleEndian
            withUnsafeBytes(of: &le) { packet.append(contentsOf: $0) }
        }
        packet.append(data)
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            connection.send(content: packet, completion: .contentProcessed { error in
                if let error {
                    cont.resume(throwing: AdbError.message("Send failed: \(error.localizedDescription)"))
                } else {
                    cont.resume()
                }
            })
        }
    }

    private func receiveLoop(_ connection: NWConnection) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            if let data, !data.isEmpty {
                lock.lock(); buffer.append(data); lock.unlock()
                parseBuffer()
            }
            if let error {
                failAll(AdbError.message("Connection lost: \(error.localizedDescription)"))
                return
            }
            if isComplete {
                failAll(AdbError.message("Quest closed the connection."))
                return
            }
            receiveLoop(connection)
        }
    }

    private func parseBuffer() {
        while true {
            lock.lock()
            guard buffer.count >= 24 else { lock.unlock(); return }
            func u32(_ offset: Int) -> UInt32 {
                buffer.withUnsafeBytes { raw in
                    raw.loadUnaligned(fromByteOffset: offset, as: UInt32.self).littleEndian
                }
            }
            let len = Int(u32(12))
            guard buffer.count >= 24 + len else { lock.unlock(); return }
            let msg = Message(cmd: u32(0), arg0: u32(4), arg1: u32(8),
                              data: buffer.subdata(in: 24..<(24 + len)))
            buffer.removeSubrange(0..<(24 + len))
            lock.unlock()
            deliver(msg)
        }
    }

    private func deliver(_ msg: Message) {
        if msg.cmd == Cmd.okay {
            lock.lock()
            if let opening = shellOpening {
                shellOpening = nil
                lock.unlock()
                opening.resume(returning: msg.arg0)
                return
            }
            if let ack = writeAck {
                writeAck = nil
                lock.unlock()
                ack.resume()
                return
            }
            lock.unlock()
            return
        }
        if msg.cmd == Cmd.wrte {
            // Shell output/echo: acknowledge, discard.
            let remote = msg.arg0
            Task { try? await send(Cmd.okay, 1, remote, Data()) }
            return
        }
        if msg.cmd == Cmd.clse {
            failAll(AdbError.message("Quest closed the shell. Reconnect."))
            return
        }
        lock.lock()
        if waiters.isEmpty {
            inbox.append(msg)
            lock.unlock()
        } else {
            let waiter = waiters.removeFirst()
            lock.unlock()
            waiter.resume(returning: msg)
        }
    }

    private func nextMessage() async throws -> Message {
        try await withCheckedThrowingContinuation { cont in
            lock.lock()
            if !inbox.isEmpty {
                let msg = inbox.removeFirst()
                lock.unlock()
                cont.resume(returning: msg)
            } else if let error = closedError {
                lock.unlock()
                cont.resume(throwing: error)
            } else {
                waiters.append(cont)
                lock.unlock()
            }
        }
    }

    private func failAll(_ error: Error) {
        lock.lock()
        if closedError == nil { closedError = error }
        let pendingWaiters = waiters; waiters = []
        let opening = shellOpening; shellOpening = nil
        let ack = writeAck; writeAck = nil
        lock.unlock()
        pendingWaiters.forEach { $0.resume(throwing: error) }
        opening?.resume(throwing: error)
        ack?.resume(throwing: error)
        notifyDisconnect(error)
    }

    private func notifyDisconnect(_ error: Error) {
        lock.lock(); let user = userDisconnected; lock.unlock()
        if !user {
            onDisconnect?(error.localizedDescription)
        }
    }
}

// MARK: - RSA key (generated in-app, persisted in app storage)

struct AdbKey {
    let privateKey: SecKey
    let publicKey: SecKey
    let modulus: [UInt8] // 256 bytes, big-endian

    static func loadOrCreate() throws -> AdbKey {
        let dir = try FileManager.default.url(
            for: .applicationSupportDirectory, in: .userDomainMask,
            appropriateFor: nil, create: true)
        let file = dir.appendingPathComponent("adbkey.der")
        let attrs: [String: Any] = [
            kSecAttrKeyType as String: kSecAttrKeyTypeRSA,
            kSecAttrKeyClass as String: kSecAttrKeyClassPrivate,
        ]
        if let data = try? Data(contentsOf: file),
           let key = SecKeyCreateWithData(data as CFData, attrs as CFDictionary, nil),
           let pub = SecKeyCopyPublicKey(key),
           let modulus = parseModulus(publicKey: pub) {
            return AdbKey(privateKey: key, publicKey: pub, modulus: modulus)
        }
        var createAttrs = attrs
        createAttrs[kSecAttrKeySizeInBits as String] = 2048
        var error: Unmanaged<CFError>?
        guard let key = SecKeyCreateRandomKey(createAttrs as CFDictionary, &error) else {
            throw AdbClient.AdbError.message(
                "Couldn't generate RSA key: \(error?.takeRetainedValue().localizedDescription ?? "unknown")")
        }
        if let data = SecKeyCopyExternalRepresentation(key, nil) as Data? {
            try? data.write(to: file, options: [.atomic])
        }
        guard let pub = SecKeyCopyPublicKey(key), let modulus = parseModulus(publicKey: pub) else {
            throw AdbClient.AdbError.message("Couldn't read RSA public key.")
        }
        return AdbKey(privateKey: key, publicKey: pub, modulus: modulus)
    }

    /// External representation of an RSA public key is PKCS#1 DER:
    /// SEQUENCE { INTEGER modulus, INTEGER exponent }.
    static func parseModulus(publicKey: SecKey) -> [UInt8]? {
        guard let der = SecKeyCopyExternalRepresentation(publicKey, nil) as Data? else { return nil }
        let bytes = [UInt8](der)
        var i = 0
        func readLength() -> Int? {
            guard i < bytes.count else { return nil }
            let first = Int(bytes[i]); i += 1
            if first < 0x80 { return first }
            let count = first & 0x7f
            guard count > 0, count <= 4, i + count <= bytes.count else { return nil }
            var len = 0
            for _ in 0..<count { len = (len << 8) | Int(bytes[i]); i += 1 }
            return len
        }
        guard i < bytes.count, bytes[i] == 0x30 else { return nil }
        i += 1
        guard readLength() != nil else { return nil }
        guard i < bytes.count, bytes[i] == 0x02 else { return nil }
        i += 1
        guard let modLen = readLength(), i + modLen <= bytes.count else { return nil }
        var modulus = Array(bytes[i..<(i + modLen)])
        while modulus.count > 256, modulus.first == 0 { modulus.removeFirst() }
        guard modulus.count == 256 else { return nil }
        return modulus
    }

    /// Token is the pre-hashed 20-byte SHA-1; this algorithm adds the
    /// PKCS#1 v1.5 DigestInfo prefix, exactly like the web version.
    func sign(token: Data) throws -> Data {
        var error: Unmanaged<CFError>?
        guard let sig = SecKeyCreateSignature(
            privateKey, .rsaSignatureDigestPKCS1v15SHA1, token as CFData, &error) as Data? else {
            throw AdbClient.AdbError.message(
                "RSA signing failed: \(error?.takeRetainedValue().localizedDescription ?? "unknown")")
        }
        return sig
    }

    func selfTest() -> Bool {
        let token = Data(repeating: 0x42, count: 20)
        guard let sig = try? sign(token: token) else { return false }
        return SecKeyVerifySignature(
            publicKey, .rsaSignatureDigestPKCS1v15SHA1, token as CFData, sig as CFData, nil)
    }

    /// 524-byte ADB public key blob, base64 + name, NUL terminated.
    func publicKeyBlob() -> Data {
        let n0 = UInt32(modulus[255]) | UInt32(modulus[254]) << 8
            | UInt32(modulus[253]) << 16 | UInt32(modulus[252]) << 24
        var inv: UInt32 = 1
        for _ in 0..<5 { inv = inv &* (2 &- n0 &* inv) } // inverse of n0 mod 2^32
        let n0inv = 0 &- inv
        let rr = Self.rrModN(modulus)
        var blob = Data()
        func appendLE(_ v: UInt32) {
            var le = v.littleEndian
            withUnsafeBytes(of: &le) { blob.append(contentsOf: $0) }
        }
        appendLE(64)          // modulus words
        appendLE(n0inv)
        blob.append(contentsOf: modulus.reversed())
        blob.append(contentsOf: rr.reversed())
        appendLE(65537)
        return Data((blob.base64EncodedString() + " quest-fly@iphone\0").utf8)
    }

    /// rr = R^2 mod n with R = 2^2048, i.e. 2^4096 mod n, by repeated
    /// doubling with conditional subtraction. 257-byte big-endian arrays.
    static func rrModN(_ modulus: [UInt8]) -> [UInt8] {
        let n = [UInt8](repeating: 0, count: 1) + modulus
        var value = [UInt8](repeating: 0, count: 257)
        value[256] = 1
        for _ in 0..<4096 {
            var carry = 0
            for i in stride(from: 256, through: 0, by: -1) {
                let doubled = Int(value[i]) * 2 + carry
                value[i] = UInt8(doubled & 0xff)
                carry = doubled >> 8
            }
            if carry > 0 || !isLess(value, n) {
                subtract(&value, n)
            }
        }
        return Array(value[1...256])
    }

    private static func isLess(_ a: [UInt8], _ b: [UInt8]) -> Bool {
        for i in 0..<a.count where a[i] != b[i] { return a[i] < b[i] }
        return false
    }

    private static func subtract(_ a: inout [UInt8], _ b: [UInt8]) {
        var borrow = 0
        for i in stride(from: a.count - 1, through: 0, by: -1) {
            var diff = Int(a[i]) - Int(b[i]) - borrow
            if diff < 0 { diff += 256; borrow = 1 } else { borrow = 0 }
            a[i] = UInt8(diff)
        }
    }
}
