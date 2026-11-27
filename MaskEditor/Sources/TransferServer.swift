import Foundation
import Network
import SwiftUI
import UIKit
import Darwin

/// Wi-Fi transfer server running ON THE IPAD. Never uploads anything to an Internet service.
/// A random URL secret protects writes and downloads from casual access on the same network.
@MainActor
final class TransferServer: ObservableObject {
    @Published private(set) var running = false
    @Published private(set) var address: String?
    @Published private(set) var pairingPIN: String?
    @Published private(set) var errorMessage: String?

    private let port: UInt16 = 8765
    private var listener: NWListener?
    private let queue = DispatchQueue(label: "maskeditor.transfer.listener", qos: .userInitiated)
    private var gate: TransferCredentialGate?
    private var active: [UUID: TransferHTTPConnection] = [:]

    func start() {
        guard listener == nil else { return }
        do {
            _ = try LibraryPaths.makeLibrary()
            let token = UUID().uuidString.replacingOccurrences(of: "-", with: "")
                      + UUID().uuidString.replacingOccurrences(of: "-", with: "")
            let pin = String(format: "%06d", Int.random(in: 0...999999))
            let gate = TransferCredentialGate(token: token, pin: pin)
            self.gate = gate
            self.pairingPIN = pin
            let listener = try NWListener(using: .tcp, on: NWEndpoint.Port(rawValue: port)!)
            self.listener = listener
            listener.newConnectionHandler = { [weak self] connection in
                guard let self else { connection.cancel(); return }
                let session = TransferHTTPConnection(connection: connection, gate: gate,
                    onClosed: { [weak self] id in self?.removeSession(id) })
                self.addSession(session)
                session.start()
            }
            listener.stateUpdateHandler = { [weak self] state in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    switch state {
                    case .ready:
                        self.running = true
                        self.errorMessage = nil
                        self.address = Self.wifiIPv4().map { "http://\($0):\(self.port)" }
                        UIApplication.shared.isIdleTimerDisabled = true
                    case .failed(let error):
                        self.errorMessage = "Local server error: \(error.localizedDescription)"
                        self.stop()
                    case .cancelled:
                        self.running = false
                        self.address = nil
                    default: break
                    }
                }
            }
            listener.start(queue: queue)
        } catch {
            errorMessage = error.localizedDescription
            listener = nil
        }
    }

    func stop() {
        listener?.cancel()
        listener = nil
        let sessions = Array(active.values)
        active.removeAll()
        for session in sessions { session.stop() }
        address = nil
        pairingPIN = nil
        gate = nil
        running = false
        UIApplication.shared.isIdleTimerDisabled = false
    }

    private nonisolated func addSession(_ session: TransferHTTPConnection) {
        Task { @MainActor in self.active[session.id] = session }
    }
    private nonisolated func removeSession(_ id: UUID) {
        Task { @MainActor in self.active.removeValue(forKey: id) }
    }

    private static func wifiIPv4() -> String? {
        var first: String?
        var addressList: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&addressList) == 0, let start = addressList else { return nil }
        defer { freeifaddrs(addressList) }
        var item: UnsafeMutablePointer<ifaddrs>? = start
        while let current = item {
            let info = current.pointee
            if let address = info.ifa_addr, address.pointee.sa_family == UInt8(AF_INET) {
                let name = String(cString: info.ifa_name)
                let flags = Int32(info.ifa_flags)
                if (flags & IFF_UP) != 0 && (flags & IFF_LOOPBACK) == 0 {
                    var ipBuffer = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
                    let cast = UnsafeRawPointer(address).assumingMemoryBound(to: sockaddr_in.self)
                    var ipv4Address = cast.pointee.sin_addr
                    if inet_ntop(AF_INET, &ipv4Address, &ipBuffer, socklen_t(INET_ADDRSTRLEN)) != nil {
                        let ip = String(cString: ipBuffer)
                        if name == "en0" { return ip }
                        if first == nil { first = ip }
                    }
                }
            }
            item = info.ifa_next
        }
        return first
    }
}

/// Shared session credentials with a 15-attempt PIN limit.
private final class TransferCredentialGate {
    let token: String
    let pin: String
    private let lock = NSLock()
    private var failedAttempts = 0
    init(token: String, pin: String) { self.token = token; self.pin = pin }
    func pair(_ attempted: String) -> String? {
        lock.lock(); defer { lock.unlock() }
        guard failedAttempts < 15 else { return nil }
        guard attempted == pin else { failedAttempts += 1; return nil }
        failedAttempts = 0
        return token
    }
}

/// Handles a single HTTP/1.1 connection. Browser upload is a raw PNG body, streamed to disk.
/// Connections close after each request. No external server packages or OAuth SDKs.
private final class TransferHTTPConnection {
    let id = UUID()
    private let connection: NWConnection
    private let gate: TransferCredentialGate
    private let onClosed: (UUID) -> Void
    private let queue = DispatchQueue(label: "maskeditor.transfer.http", qos: .userInitiated)
    private var incoming = Data()
    private var headerParsed = false
    private var replied = false
    private var expectedBytes = 0
    private var receivedBytes = 0
    private var uploadDestination: URL?
    private var uploadTemporary: URL?
    private var uploadHandle: FileHandle?
    private var outputHandle: FileHandle?
    private var deleteAfterSend: URL?
    private var finished = false
    private static let maxUpload = 150 * 1024 * 1024

    init(connection: NWConnection, gate: TransferCredentialGate, onClosed: @escaping (UUID) -> Void) {
        self.connection = connection
        self.gate = gate
        self.onClosed = onClosed
    }

    func start() {
        connection.start(queue: queue)
        readNext()
    }

    func stop() {
        queue.async { self.finish() }
    }

    private func readNext() {
        guard !replied && !finished else { return }
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [self] bytes, _, complete, error in
            if error != nil { finish(); return }
            if let bytes, !bytes.isEmpty { accept(bytes) }
            if !replied && !finished {
                if complete { respond(status: 400, text: "Unexpected end of transfer") }
                else { readNext() }
            }
        }
    }

    private func accept(_ data: Data) {
        if !headerParsed {
            incoming.append(data)
            guard let divider = incoming.range(of: Data("\r\n\r\n".utf8)) else {
                if incoming.count > 64 * 1024 { respond(status: 431, text: "Request headers too large") }
                return
            }
            let head = incoming.subdata(in: 0..<divider.lowerBound)
            let body = incoming.subdata(in: divider.upperBound..<incoming.endIndex)
            incoming.removeAll(keepingCapacity: false)
            headerParsed = true
            parseRequest(head, firstBody: body)
        } else if uploadDestination != nil {
            acceptUpload(data)
        }
    }

    private func parseRequest(_ bytes: Data, firstBody: Data) {
        guard let string = String(data: bytes, encoding: .utf8) else {
            respond(status: 400, text: "Bad request"); return
        }
        let lines = string.components(separatedBy: "\r\n")
        let parts = (lines.first ?? "").split(separator: " ")
        guard parts.count >= 2, let components = URLComponents(string: "http://local\(parts[1])") else {
            respond(status: 400, text: "Invalid URL"); return
        }
        let method = String(parts[0]); let path = components.path
        func argument(_ name: String) -> String? {
            components.queryItems?.first(where: { $0.name == name })?.value
        }
        if method == "GET" && path == "/" {
            guard let path = Bundle.main.url(forResource: "transfer", withExtension: "html"),
                  let html = try? Data(contentsOf: path) else {
                respond(status: 500, text: "transfer.html not found"); return
            }
            sendData(html, contentType: "text/html; charset=utf-8")
            return
        }
        if method == "POST" && path == "/api/pair" {
            guard let pin = argument("pin"), let token = gate.pair(pin) else {
                respond(status: 403, text: "Incorrect PIN. Restart the server after 15 failed attempts.")
                return
            }
            let json = try? JSONSerialization.data(withJSONObject: ["token": token])
            sendData(json ?? Data(), contentType: "application/json")
            return
        }
        guard argument("key") == gate.token else {
            respond(status: 403, text: "Not authorized. Enter the PIN displayed on iPad.")
            return
        }
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let separator = line.firstIndex(of: ":") else { continue }
            headers[String(line[..<separator]).lowercased()] = String(line[line.index(after: separator)...]).trimmingCharacters(in: .whitespaces)
        }
        if method == "POST" && path == "/api/upload" {
            guard headers["transfer-encoding"] == nil,
                  let expected = Int(headers["content-length"] ?? ""),
                  expected > 0, expected <= Self.maxUpload else {
                respond(status: 413, text: "Content-Length required. Maximum file size 150 MB."); return
            }
            guard let relative = argument("path") else { respond(status: 400, text: "Filename missing"); return }
            do {
                let destination = try LibraryPaths.checkedURL(for: relative)
                let parent = destination.deletingLastPathComponent()
                try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
                let temp = parent.appendingPathComponent(".upload-\(UUID().uuidString)")
                guard FileManager.default.createFile(atPath: temp.path, contents: nil) else {
                    throw TransferError.invalidFile
                }
                uploadTemporary = temp; uploadDestination = destination
                uploadHandle = try FileHandle(forWritingTo: temp)
                expectedBytes = expected
                acceptUpload(firstBody)
            } catch { respond(status: 400, text: error.localizedDescription) }
            return
        }
        guard method == "GET" else { respond(status: 405, text: "Method not allowed"); return }
        switch path {
        case "/api/files":
            do {
                let files = try LibraryPaths.pngFiles()
                let response: [[String: Any]] = files.map { ["path": $0.relative, "bytes": $0.size,
                    "type": $0.relative.contains("__MASK__") ? "MASK" : ($0.relative.contains("__IMAGE__") ? "IMAGE" : "PNG")] }
                let json = try JSONSerialization.data(withJSONObject: ["files": response], options: [.sortedKeys])
                sendData(json, contentType: "application/json; charset=utf-8")
            } catch { respond(status: 500, text: error.localizedDescription) }
        case "/api/download":
            guard let relative = argument("path") else { respond(status: 400, text: "Path missing"); return }
            do {
                // Match the exact file enumerated for /api/files, rather than
                // constructing a fresh path from percent-decoded URL parameters.
                let file = try LibraryPaths.existingPNG(relativePath: relative)
                sendFile(file, name: file.lastPathComponent, temp: false)
            } catch { respond(status: 404, text: error.localizedDescription) }
        case "/api/export":
            do {
                let mode = argument("mode") == "masks" ? "masks" : "all"
                let batch = min(100000, max(0, Int(argument("batch") ?? "0") ?? 0))
                let archive = try ZIPExporter.create(mode: mode, batch: batch)
                sendFile(archive, name: "MaskEditor_\(mode)_\(batch + 1).zip", temp: true)
            } catch { respond(status: 400, text: error.localizedDescription) }
        default: respond(status: 404, text: "Page not found")
        }
    }

    private func acceptUpload(_ chunk: Data) {
        guard !replied, let handle = uploadHandle else { return }
        do {
            let remainder = expectedBytes - receivedBytes
            guard remainder >= 0, chunk.count <= remainder else { respond(status: 400, text: "Invalid PNG length"); return }
            try handle.write(contentsOf: chunk)
            receivedBytes += chunk.count
            if receivedBytes == expectedBytes {
                try handle.close(); uploadHandle = nil
                guard let temp = uploadTemporary, let destination = uploadDestination else { throw TransferError.invalidFile }
                let input = try FileHandle(forReadingFrom: temp)
                let signature = try input.read(upToCount: 8) ?? Data()
                try input.close()
                guard signature == Data([137,80,78,71,13,10,26,10]) else { throw TransferError.invalidFile }
                guard Darwin.rename(temp.path, destination.path) == 0 else {
                    throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
                }
                uploadTemporary = nil
                uploadDestination = nil
                let json = Data("{\"ok\":true}".utf8)
                sendData(json, contentType: "application/json")
            }
        } catch { respond(status: 400, text: error.localizedDescription) }
    }

    private func respond(status: Int, text: String) {
        sendData(Data(text.utf8), status: status, contentType: "text/plain; charset=utf-8")
    }

    private func sendData(_ data: Data, status: Int = 200, contentType: String) {
        guard !replied else { return }
        replied = true
        let reason = [200:"OK",400:"Bad Request",403:"Forbidden",404:"Not Found",405:"Method Not Allowed",413:"Payload Too Large",431:"Request Header Fields Too Large",500:"Internal Server Error"][status] ?? "Error"
        let head = "HTTP/1.1 \(status) \(reason)\r\nContent-Type: \(contentType)\r\nContent-Length: \(data.count)\r\nCache-Control: no-store\r\nX-Content-Type-Options: nosniff\r\nReferrer-Policy: no-referrer\r\nConnection: close\r\n\r\n"
        connection.send(content: Data(head.utf8) + data, isComplete: true, completion: .contentProcessed { [self] _ in finish() })
    }

    private func sendFile(_ file: URL, name: String, temp: Bool) {
        guard !replied else { return }
        do {
            outputHandle = try FileHandle(forReadingFrom: file)
            if temp { deleteAfterSend = file }
            let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            let filename = name.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? "download.png"
            let mime = name.lowercased().hasSuffix(".zip") ? "application/zip" : "image/png"
            let headers = "HTTP/1.1 200 OK\r\nContent-Type: \(mime)\r\nContent-Length: \(size)\r\nContent-Disposition: attachment; filename*=UTF-8''\(filename)\r\nCache-Control: no-store\r\nX-Content-Type-Options: nosniff\r\nConnection: close\r\n\r\n"
            replied = true
            connection.send(content: Data(headers.utf8), completion: .contentProcessed { [self] error in
                if error != nil { finish() } else { sendFileChunk() }
            })
        } catch { respond(status: 500, text: error.localizedDescription) }
    }

    private func sendFileChunk() {
        guard let outputHandle else { finish(); return }
        do {
            let data = try outputHandle.read(upToCount: 64 * 1024) ?? Data()
            if data.isEmpty {
                connection.send(content: nil, isComplete: true,
                    completion: .contentProcessed { [self] _ in finish() })
                return
            }
            connection.send(content: data, completion: .contentProcessed { [self] error in
                if error != nil { finish() } else { sendFileChunk() }
            })
        } catch { finish() }
    }

    private func finish() {
        guard !finished else { return }
        finished = true
        try? uploadHandle?.close()
        try? outputHandle?.close()
        if let uploadTemporary { try? FileManager.default.removeItem(at: uploadTemporary) }
        if let deleteAfterSend { try? FileManager.default.removeItem(at: deleteAfterSend) }
        connection.cancel()
        onClosed(id)
    }
}
