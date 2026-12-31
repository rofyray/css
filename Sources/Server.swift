import Foundation
import Network

/// A tiny web server for the control page. Every API call needs the private key from the link.
final class ControlServer {
    static let port: UInt16 = 8787
    let key: String
    private let engine: Engine
    private var listener: NWListener?

    /// `failed` is called on the main thread if the page can't be served, usually because the port is taken.
    init(engine: Engine, failed: @escaping (String) -> Void) {
        self.engine = engine
        if let saved = UserDefaults.standard.string(forKey: "key") {
            key = saved
        } else {
            key = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
            UserDefaults.standard.set(key, forKey: "key")
        }
        do {
            let listener = try NWListener(using: .tcp, on: NWEndpoint.Port(rawValue: Self.port)!)
            listener.newConnectionHandler = { [weak self] connection in
                connection.start(queue: .main)
                self?.receive(connection, Data())
                DispatchQueue.main.asyncAfter(deadline: .now() + 15) { connection.cancel() }
            }
            listener.stateUpdateHandler = { state in
                if case .failed(let error) = state { failed(error.localizedDescription) }
            }
            listener.start(queue: .main)
            self.listener = listener
        } catch {
            DispatchQueue.main.async { failed(error.localizedDescription) }
        }
    }

    func link(host: String) -> String { "http://\(host):\(Self.port)/#\(key)" }

    private func receive(_ connection: NWConnection, _ soFar: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { [weak self] data, _, done, error in
            guard let self, error == nil else { connection.cancel(); return }
            var buffer = soFar
            if let data { buffer.append(data) }
            if buffer.count > 32_768 { connection.cancel(); return }

            if let end = buffer.range(of: Data("\r\n\r\n".utf8)) {
                let lines = String(decoding: buffer[..<end.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
                var headers: [String: String] = [:]
                for line in lines.dropFirst() {
                    if let colon = line.firstIndex(of: ":") {
                        headers[line[..<colon].lowercased()] =
                            line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                    }
                }
                let length = Int(headers["content-length"] ?? "0") ?? 0
                guard (0...16_384).contains(length) else { connection.cancel(); return }
                let body = buffer[end.upperBound...]
                if body.count >= length {
                    let request = lines[0].split(separator: " ").map(String.init)
                    guard request.count >= 2 else { connection.cancel(); return }
                    self.answer(connection, request[0], request[1], headers, Data(body.prefix(length)))
                    return
                }
            }
            if done { connection.cancel() } else { self.receive(connection, buffer) }
        }
    }

    private func answer(_ connection: NWConnection, _ method: String, _ path: String,
                        _ headers: [String: String], _ body: Data) {
        if method == "GET", path == "/" {
            send(connection, 200, "text/html; charset=utf-8", Data(controlPage.utf8))
            return
        }
        // The browser tab and the iPhone's Home Screen ask for this without the key.
        if method == "GET", path == "/icon.png",
           let icon = Bundle.main.url(forResource: "phone-icon", withExtension: "png"), let data = try? Data(contentsOf: icon) {
            send(connection, 200, "image/png", data)
            return
        }
        guard path.hasPrefix("/api/") else { json(connection, 404, ["error": "Not found"]); return }
        guard headers["x-key"] == key else {
            json(connection, 403, ["error": "Open the link from the CSS menu on the Mac"])
            return
        }
        let input = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:]

        switch (method, path) {
        case ("GET", "/api/state"):
            json(connection, 200, engine.state)
        case ("POST", "/api/mode"):
            engine.choose(SourceMode(rawValue: input["mode"] as? String ?? ""))
            json(connection, 200, engine.state)
        case ("POST", "/api/speaker"):
            let found = engine.update(uid: input["uid"] as? String ?? "") { setting in
                if let v = input["enabled"] as? Bool { setting.enabled = v }
                if let v = input["volume"] as? NSNumber { setting.volume = v.floatValue }
                if let v = input["trimMs"] as? NSNumber { setting.trimMs = v.doubleValue }
                if let v = input["channel"] as? NSNumber { setting.channel = v.intValue }
            }
            json(connection, found ? 200 : 404, found ? engine.state : ["error": "Speaker not found"])
        case ("POST", "/api/airplay"):
            switch input["action"] as? String {
            case "search": engine.searchNetwork()
            case "pair": engine.pair(host: input["host"] as? String ?? "")
            case "code": engine.enterCode(input["pin"] as? String ?? "")
            case "cancel": engine.cancelPairing()
            case "forget": engine.forget(uid: input["uid"] as? String ?? "")
            default: break
            }
            json(connection, 200, engine.state)
        default:
            json(connection, 404, ["error": "Not found"])
        }
    }

    private func json(_ connection: NWConnection, _ status: Int, _ value: [String: Any]) {
        let data = (try? JSONSerialization.data(withJSONObject: value)) ?? Data("{}".utf8)
        send(connection, status, "application/json", data)
    }

    private func send(_ connection: NWConnection, _ status: Int, _ type: String, _ body: Data) {
        let reason = [200: "OK", 403: "Forbidden", 404: "Not Found"][status] ?? "OK"
        var response = Data("""
        HTTP/1.1 \(status) \(reason)\r
        Content-Type: \(type)\r
        Content-Length: \(body.count)\r
        Cache-Control: no-store\r
        X-Frame-Options: DENY\r
        Referrer-Policy: no-referrer\r
        Connection: close\r
        \r

        """.utf8)
        response.append(body)
        connection.send(content: response, completion: .contentProcessed { _ in connection.cancel() })
    }
}
