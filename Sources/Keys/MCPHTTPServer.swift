import Foundation
import KeysCore
import Network

/// Loopback-only (`127.0.0.1`) Streamable HTTP MCP server hosted while the Keys app is running
/// or started from the CLI via `keys mcp --http`.
final class MCPHTTPServer: @unchecked Sendable {
    let server: AgentServer
    private let requestedPort: UInt16
    private let queue = DispatchQueue(label: "com.sanil.keys.mcp-http")
    private let stateLock = NSLock()

    private var listener: NWListener?
    private var sessions: [String: Caller] = [:]
    private(set) var actualPort: UInt16 = 0
    var onStateChange: (@Sendable () -> Void)?

    init(service: Service, port: UInt16 = 27182, onActivity: (@Sendable () -> Void)? = nil) {
        self.server = AgentServer(service, onActivity: onActivity)
        self.requestedPort = port
    }

    var isRunning: Bool {
        stateLock.withLock { listener != nil && actualPort != 0 }
    }

    var urlString: String? {
        let port = stateLock.withLock { actualPort }
        return port == 0 ? nil : "http://127.0.0.1:\(port)/mcp"
    }

    func start() throws {
        stop()

        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        let endpointPort: NWEndpoint.Port = requestedPort == 0 ? .any : (NWEndpoint.Port(rawValue: requestedPort) ?? .any)
        params.requiredLocalEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: endpointPort)

        let newListener = try NWListener(using: params)
        let ready = DispatchSemaphore(value: 0)
        var startupError: Error?
        var signaled = false

        newListener.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready:
                let bound = newListener.port?.rawValue ?? self.requestedPort
                self.stateLock.withLock { self.actualPort = bound }
                self.onStateChange?()
                if !signaled { signaled = true; ready.signal() }
            case .failed(let error):
                self.stateLock.withLock {
                    self.listener = nil
                    self.actualPort = 0
                }
                self.onStateChange?()
                if !signaled {
                    startupError = error
                    signaled = true
                    ready.signal()
                }
            case .cancelled:
                self.stateLock.withLock {
                    self.listener = nil
                    self.actualPort = 0
                }
                self.onStateChange?()
                if !signaled { signaled = true; ready.signal() }
            default:
                break
            }
        }

        newListener.newConnectionHandler = { [weak self] conn in
            self?.handleConnection(conn)
        }

        stateLock.withLock { self.listener = newListener }
        newListener.start(queue: queue)
        _ = ready.wait(timeout: .now() + 5)

        if let startupError {
            throw KeysError("Cannot start MCP HTTP server on 127.0.0.1:\(requestedPort): \(startupError.localizedDescription)")
        }
        if actualPort == 0 {
            stop()
            throw KeysError("Timed out starting MCP HTTP server on 127.0.0.1:\(requestedPort).")
        }
    }

    func stop() {
        let existing: NWListener? = stateLock.withLock {
            let l = listener
            listener = nil
            actualPort = 0
            sessions.removeAll()
            return l
        }
        existing?.cancel()
        server.stopAllChildren()
        onStateChange?()
    }

    // MARK: - HTTP Framing

    private func handleConnection(_ connection: NWConnection) {
        connection.start(queue: queue)
        receiveLoop(connection: connection, buffer: Data())
    }

    private func receiveLoop(connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            guard let self else { connection.cancel(); return }
            if error != nil {
                connection.cancel()
                return
            }
            var nextBuffer = buffer
            if let data { nextBuffer.append(data) }

            if let parsed = self.extractRequest(from: &nextBuffer) {
                switch parsed {
                case .badRequest(let reason):
                    self.sendHTTP(connection: connection, status: 400, statusText: "Bad Request", body: Data(reason.utf8), close: true)
                    return
                case .request(let req):
                    let remaining = nextBuffer
                    let shouldClose = req.headers["connection"]?.lowercased() == "close"
                    self.route(req) { status, statusText, extraHeaders, body in
                        self.sendHTTP(
                            connection: connection,
                            status: status,
                            statusText: statusText,
                            headers: extraHeaders,
                            body: body,
                            close: shouldClose
                        ) {
                            if !shouldClose && !isComplete {
                                self.receiveLoop(connection: connection, buffer: remaining)
                            }
                        }
                    }
                    return
                }
            }

            if nextBuffer.count > 4_200_000 {
                self.sendHTTP(connection: connection, status: 413, statusText: "Payload Too Large", body: Data(), close: true)
                return
            }
            if isComplete {
                connection.cancel()
            } else {
                self.receiveLoop(connection: connection, buffer: nextBuffer)
            }
        }
    }

    private struct HTTPRequest {
        let method: String
        let path: String
        let headers: [String: String]
        let body: Data
    }

    private enum ExtractResult {
        case request(HTTPRequest)
        case badRequest(String)
    }

    private func extractRequest(from buffer: inout Data) -> ExtractResult? {
        let sep = Data("\r\n\r\n".utf8)
        guard let headerEnd = buffer.range(of: sep) else {
            if buffer.count > 65536 { return .badRequest("Headers too large") }
            return nil
        }

        let headerText = String(decoding: buffer[..<headerEnd.lowerBound], as: UTF8.self)
        let lines = headerText.components(separatedBy: "\r\n")
        guard let requestLine = lines.first else { return .badRequest("Empty request") }
        let parts = requestLine.split(separator: " ", omittingEmptySubsequences: true)
        guard parts.count >= 2 else { return .badRequest("Malformed request line") }

        let method = String(parts[0]).uppercased()
        let rawTarget = String(parts[1])
        let path = rawTarget.split(separator: "?", maxSplits: 1).first.map(String.init) ?? rawTarget

        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            if let colon = line.firstIndex(of: ":") {
                let name = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
                let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                headers[name] = value
            }
        }

        let contentLength = headers["content-length"].flatMap(Int.init) ?? 0
        guard contentLength >= 0 && contentLength <= 4_000_000 else {
            return .badRequest("Invalid Content-Length")
        }

        let totalNeeded = headerEnd.upperBound + contentLength
        guard buffer.count >= totalNeeded else { return nil }

        let body = Data(buffer[headerEnd.upperBound..<totalNeeded])
        buffer.removeSubrange(..<totalNeeded)
        return .request(HTTPRequest(method: method, path: path, headers: headers, body: body))
    }

    private func sendHTTP(
        connection: NWConnection,
        status: Int,
        statusText: String,
        headers: [String: String] = [:],
        body: Data,
        close: Bool,
        afterSend: (() -> Void)? = nil
    ) {
        var allHeaders = headers
        if allHeaders["Content-Type"] == nil && !body.isEmpty {
            allHeaders["Content-Type"] = "application/json; charset=utf-8"
        }
        allHeaders["Content-Length"] = "\(body.count)"
        allHeaders["Cache-Control"] = "no-store"
        allHeaders["Connection"] = close ? "close" : "keep-alive"

        var head = "HTTP/1.1 \(status) \(statusText)\r\n"
        for (k, v) in allHeaders.sorted(by: { $0.key < $1.key }) {
            head += "\(k): \(v)\r\n"
        }
        head += "\r\n"

        var packet = Data(head.utf8)
        packet.append(body)

        connection.send(content: packet, completion: .contentProcessed { _ in
            if close {
                connection.cancel()
            } else {
                afterSend?()
            }
        })
    }

    // MARK: - Routing & MCP Handling

    private func route(_ req: HTTPRequest, reply: @escaping (Int, String, [String: String], Data) -> Void) {
        // Block browser / cross-origin / DNS-rebinding calls.
        if req.headers["origin"] != nil {
            let err = #"{"error":"Cross-origin browser requests are not allowed."}"#
            reply(403, "Forbidden", [:], Data(err.utf8))
            return
        }
        if let host = req.headers["host"]?.lowercased() {
            let hostOnly = host.hasPrefix("[")
                ? host
                : String(host.split(separator: ":").first ?? Substring(host))
            guard hostOnly == "127.0.0.1" || hostOnly == "localhost" || hostOnly.hasPrefix("[::1]") else {
                let err = #"{"error":"Invalid Host header."}"#
                reply(403, "Forbidden", [:], Data(err.utf8))
                return
            }
        }

        switch (req.method, req.path) {
        case ("GET", "/health"), ("GET", "/"):
            let payload: [String: Any] = [
                "status": "ok",
                "server": "keys",
                "url": urlString ?? "",
            ]
            let data = (try? JSONSerialization.data(withJSONObject: payload, options: .withoutEscapingSlashes)) ?? Data("{}".utf8)
            reply(200, "OK", [:], data)

        case ("GET", "/mcp"):
            reply(405, "Method Not Allowed", ["Allow": "POST, DELETE"], Data(#"{"error":"Use POST /mcp for JSON-RPC requests."}"#.utf8))

        case ("DELETE", "/mcp"):
            if let sid = req.headers["mcp-session-id"] {
                server.stopSession(sid)
                stateLock.withLock { _ = sessions.removeValue(forKey: sid) }
            }
            reply(200, "OK", [:], Data())

        case ("POST", "/mcp"):
            guard let message = try? JSONSerialization.jsonObject(with: req.body) as? [String: Any] else {
                let err: [String: Any] = ["jsonrpc": "2.0", "id": NSNull(), "error": ["code": -32700, "message": "Not JSON"]]
                let data = (try? JSONSerialization.data(withJSONObject: err)) ?? Data()
                reply(400, "Bad Request", [:], data)
                return
            }

            let method = message["method"] as? String
            var sessionID = req.headers["mcp-session-id"]
            var extraHeaders: [String: String] = [:]

            if method == "initialize" {
                let newID = UUID().uuidString.lowercased()
                let params = message["params"] as? [String: Any]
                let clientInfo = params?["clientInfo"] as? [String: Any]
                let caller = AgentServer.caller(fromClientInfo: clientInfo, userAgent: req.headers["user-agent"], sessionID: newID)
                stateLock.withLock { sessions[newID] = caller }
                sessionID = newID
                extraHeaders["Mcp-Session-Id"] = newID
            }

            let caller: Caller = stateLock.withLock {
                if let sessionID, let found = sessions[sessionID] { return found }
                return AgentServer.caller(fromClientInfo: nil, userAgent: req.headers["user-agent"], sessionID: sessionID)
            }

            server.handleAsync(message, caller: caller, sessionID: sessionID) { response in
                guard let response else {
                    reply(202, "Accepted", extraHeaders, Data())
                    return
                }
                let data = (try? JSONSerialization.data(withJSONObject: response, options: .withoutEscapingSlashes)) ?? Data()
                reply(200, "OK", extraHeaders, data)
            }

        default:
            reply(404, "Not Found", [:], Data(#"{"error":"Not found"}"#.utf8))
        }
    }
}
