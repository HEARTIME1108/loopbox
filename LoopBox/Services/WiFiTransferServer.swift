import Foundation
import Network
import Combine
import Darwin

/// 同一 Wi-Fi 下的文件互传服务：手机开启一个极简 HTTP 服务，电脑浏览器访问即可上传 / 下载。
final class WiFiTransferServer: ObservableObject {
    static let shared = WiFiTransferServer()

    @Published private(set) var isRunning = false
    @Published private(set) var port: UInt16 = 0
    @Published private(set) var receivedCount = 0
    @Published private(set) var lastError: String?

    /// 上传的文件统一放进资料库的这个文件夹
    let transferFolder = "传输"

    private var listener: NWListener?
    private var connections: [ObjectIdentifier: NWConnection] = [:]
    private var buffers: [ObjectIdentifier: Data] = [:]
    private let queue = DispatchQueue(label: "com.example.loopbox.transfer")

    var address: String? {
        guard isRunning, let ip = WiFiTransferServer.localWiFiAddress() else { return nil }
        return "http://\(ip):\(port)"
    }

    // MARK: - 启停

    func start() {
        guard !isRunning else { return }
        lastError = nil
        tryListen([8080, 8088, 8090, 9090])
    }

    private func tryListen(_ ports: [UInt16]) {
        guard let candidate = ports.first, let nwPort = NWEndpoint.Port(rawValue: candidate) else {
            DispatchQueue.main.async {
                self.isRunning = false
                self.lastError = "端口被占用，请稍后重试"
            }
            return
        }
        do {
            let params = NWParameters.tcp
            params.allowLocalEndpointReuse = true
            let listener = try NWListener(using: params, on: nwPort)
            listener.stateUpdateHandler = { [weak self] state in
                guard let self else { return }
                switch state {
                case .ready:
                    self.listener = listener
                    listener.newConnectionHandler = { [weak self] connection in
                        self?.accept(connection)
                    }
                    DispatchQueue.main.async {
                        self.port = candidate
                        self.isRunning = true
                    }
                case .failed, .cancelled:
                    listener.cancel()
                    self.tryListen(Array(ports.dropFirst()))
                default:
                    break
                }
            }
            listener.start(queue: queue)
        } catch {
            tryListen(Array(ports.dropFirst()))
        }
    }

    func stop() {
        listener?.stateUpdateHandler = nil
        listener?.newConnectionHandler = nil
        listener?.cancel()
        listener = nil
        queue.async {
            self.connections.values.forEach { $0.cancel() }
            self.connections.removeAll()
            self.buffers.removeAll()
            DispatchQueue.main.async {
                self.isRunning = false
            }
        }
    }

    func resetCounter() {
        receivedCount = 0
    }

    // MARK: - 连接处理

    private func accept(_ connection: NWConnection) {
        let key = ObjectIdentifier(connection)
        connections[key] = connection
        buffers[key] = Data()
        connection.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .failed, .cancelled:
                self.drop(connection)
            default:
                break
            }
        }
        connection.start(queue: queue)
        receive(connection)
    }

    private func drop(_ connection: NWConnection) {
        let key = ObjectIdentifier(connection)
        connections[key] = nil
        buffers[key] = nil
    }

    private func receive(_ connection: NWConnection) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 256 * 1024) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            if let data, !data.isEmpty {
                let key = ObjectIdentifier(connection)
                var buffer = self.buffers[key] ?? Data()
                buffer.append(data)
                self.buffers[key] = buffer
                self.process(connection)
            }
            if isComplete || error != nil {
                connection.cancel()
                self.drop(connection)
                return
            }
            self.receive(connection)
        }
    }

    private func process(_ connection: NWConnection) {
        let key = ObjectIdentifier(connection)
        guard let buffer = buffers[key] else { return }
        let bytes = [UInt8](buffer)

        guard let headerEnd = WiFiTransferServer.findHeaderEnd(bytes) else { return }
        let headerText = String(decoding: bytes[0..<headerEnd], as: UTF8.self)
        guard let request = HTTPRequest(raw: headerText) else {
            send(status: "400 Bad Request", body: Data("Bad Request".utf8), on: connection)
            return
        }

        let bodyStart = headerEnd + 4
        let available = bytes.count - bodyStart
        if available < request.contentLength { return }

        let bodyBytes = bodyStart < bytes.count ? Array(bytes[bodyStart..<(bodyStart + request.contentLength)]) : []
        let body = Data(bodyBytes)
        let remainder = (bodyStart + request.contentLength) < bytes.count
            ? Data(bytes[(bodyStart + request.contentLength)..<bytes.count])
            : Data()
        buffers[key] = remainder

        route(request: request, body: body, on: connection)
    }

    private static func findHeaderEnd(_ bytes: [UInt8]) -> Int? {
        guard bytes.count >= 4 else { return nil }
        var i = 0
        while i <= bytes.count - 4 {
            if bytes[i] == 13, bytes[i + 1] == 10, bytes[i + 2] == 13, bytes[i + 3] == 10 {
                return i
            }
            i += 1
        }
        return nil
    }

    // MARK: - 路由

    private func route(request: HTTPRequest, body: Data, on connection: NWConnection) {
        let path = request.path

        if request.method == "GET", path == "/" || path == "/index.html" {
            send(status: "200 OK", contentType: "text/html; charset=utf-8", body: Data(Self.page.utf8), on: connection)
            return
        }

        if request.method == "GET", path == "/api/list" {
            let items = libraryItems()
            let objects: [[String: Any]] = items.map { item in
                [
                    "name": item.name,
                    "size": item.size,
                    "url": "/file/" + (item.name.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "")
                ]
            }
            let payload = (try? JSONSerialization.data(withJSONObject: objects, options: [])) ?? Data("[]".utf8)
            send(status: "200 OK", contentType: "application/json; charset=utf-8", body: payload, on: connection)
            return
        }

        if request.method == "GET", path.hasPrefix("/file/") {
            let encoded = String(path.dropFirst("/file/".count))
            let name = encoded.removingPercentEncoding ?? encoded
            if let item = libraryItems().first(where: { $0.name == name }),
               let data = try? Data(contentsOf: item.url) {
                send(
                    status: "200 OK",
                    contentType: "application/octet-stream",
                    body: data,
                    extraHeaders: ["Content-Disposition": "attachment; filename=\"\(item.name)\""],
                    on: connection
                )
            } else {
                send(status: "404 Not Found", body: Data("Not Found".utf8), on: connection)
            }
            return
        }

        if request.method == "POST", path == "/upload" {
            handleUpload(request: request, body: body, on: connection)
            return
        }

        send(status: "404 Not Found", body: Data("Not Found".utf8), on: connection)
    }

    private func handleUpload(request: HTTPRequest, body: Data, on connection: NWConnection) {
        guard let boundary = request.multipartBoundary else {
            send(status: "400 Bad Request", body: Data("missing boundary".utf8), on: connection)
            return
        }
        let parts = MultipartParser.parse(body: body, boundary: boundary)
        let files = parts.filter { $0.filename != nil }
        guard !files.isEmpty else {
            send(status: "400 Bad Request", body: Data("no file".utf8), on: connection)
            return
        }

        let inbox = LibraryStore.shared.inboxRoot
        for part in files {
            guard let filename = part.filename, !part.data.isEmpty else { continue }
            let safeName = filename.components(separatedBy: CharacterSet(charactersIn: "/\\:*?\"<>|")).joined(separator: "-")
            let temp = inbox.appendingPathComponent(UUID().uuidString + "-" + safeName)
            do {
                try part.data.write(to: temp, options: .atomic)
                DispatchQueue.main.async {
                    if let item = try? LibraryStore.shared.addFile(
                        from: temp,
                        name: safeName,
                        folder: self.transferFolder
                    ) {
                        _ = item
                        self.receivedCount += 1
                    }
                    try? FileManager.default.removeItem(at: temp)
                }
            } catch {
                continue
            }
        }

        let response = #"{"ok":true}"#
        send(
            status: "200 OK",
            contentType: "application/json; charset=utf-8",
            body: Data(response.utf8),
            on: connection
        )
    }

    private func libraryItems() -> [MediaItem] {
        if Thread.isMainThread {
            return LibraryStore.shared.items(in: transferFolder)
        }
        return DispatchQueue.main.sync {
            LibraryStore.shared.items(in: transferFolder)
        }
    }

    private func send(
        status: String,
        contentType: String = "text/plain; charset=utf-8",
        body: Data,
        extraHeaders: [String: String] = [:],
        on connection: NWConnection
    ) {
        var header = "HTTP/1.1 \(status)\r\n"
        header += "Content-Type: \(contentType)\r\n"
        header += "Content-Length: \(body.count)\r\n"
        header += "Cache-Control: no-store\r\n"
        header += "Connection: close\r\n"
        for (key, value) in extraHeaders {
            header += "\(key): \(value)\r\n"
        }
        header += "\r\n"

        var payload = Data(header.utf8)
        payload.append(body)
        connection.send(content: payload, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }

    // MARK: - 本机 IP

    static func localWiFiAddress() -> String? {
        var address: String?
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, ifaddr != nil else { return nil }
        defer { freeifaddrs(ifaddr) }

        var pointer = ifaddr
        while pointer != nil {
            guard let interface = pointer?.pointee else { break }
            let family = interface.ifa_addr.pointee.sa_family
            if family == UInt8(AF_INET) {
                let name = String(cString: interface.ifa_name)
                if name == "en0" || name == "en1" {
                    var hostname = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                    getnameinfo(
                        interface.ifa_addr,
                        socklen_t(interface.ifa_addr.pointee.sa_len),
                        &hostname,
                        socklen_t(hostname.count),
                        nil,
                        0,
                        NI_NUMERICHOST
                    )
                    address = String(cString: hostname)
                }
            }
            pointer = interface.ifa_next
        }
        return address
    }
}

// MARK: - 极简 HTTP 请求模型

struct HTTPRequest {
    let method: String
    let path: String
    private let headers: [String: String]

    var contentLength: Int {
        Int(headers["content-length"] ?? "0") ?? 0
    }

    var multipartBoundary: String? {
        guard let type = headers["content-type"],
              let range = type.range(of: "boundary=") else { return nil }
        var boundary = String(type[range.upperBound...])
        if let semicolon = boundary.firstIndex(of: ";") {
            boundary = String(boundary[..<semicolon])
        }
        boundary = boundary.trimmingCharacters(in: .whitespaces)
        boundary = boundary.replacingOccurrences(of: "\"", with: "")
        return boundary.isEmpty ? nil : boundary
    }

    init?(raw: String) {
        let lines = raw.components(separatedBy: "\r\n")
        guard let requestLine = lines.first else { return nil }
        let parts = requestLine.split(separator: " ")
        guard parts.count >= 2 else { return nil }
        method = String(parts[0]).uppercased()
        let target = String(parts[1])
        path = target.components(separatedBy: "?").first ?? target

        var parsed: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = String(line[..<colon]).trimmingCharacters(in: .whitespaces).lowercased()
            let value = String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
            parsed[key] = value
        }
        headers = parsed
    }
}

// MARK: - multipart 解析

struct MultipartPart {
    var name: String
    var filename: String?
    var data: Data
}

enum MultipartParser {
    static func parse(body: Data, boundary: String) -> [MultipartPart] {
        let delimiter = Data(("--" + boundary).utf8)
        var ranges: [Range<Data.Index>] = []
        var searchStart = body.startIndex
        while let range = body.range(of: delimiter, in: searchStart..<body.endIndex) {
            ranges.append(range)
            if range.upperBound >= body.endIndex { break }
            searchStart = range.upperBound
        }
        guard ranges.count > 1 else { return [] }

        var parts: [MultipartPart] = []
        for index in 0..<(ranges.count - 1) {
            let start = ranges[index].upperBound
            let end = ranges[index + 1].lowerBound
            guard start < end else { continue }
            var segment = Data(body.subdata(in: start..<end))
            // 去掉段首尾的 \r\n
            if segment.count >= 2, segment[segment.startIndex] == 13, segment[segment.startIndex + 1] == 10 {
                segment = Data(segment.dropFirst(2))
            }
            if segment.count >= 2, segment[segment.endIndex - 2] == 13, segment[segment.endIndex - 1] == 10 {
                segment = Data(segment.dropLast(2))
            }
            guard let separator = segment.range(of: Data("\r\n\r\n".utf8)) else { continue }
            let headerText = String(decoding: segment[segment.startIndex..<separator.lowerBound], as: UTF8.self)
            let content = segment.subdata(in: separator.upperBound..<segment.endIndex)

            var name = ""
            var filename: String?
            for line in headerText.components(separatedBy: "\r\n") {
                let lower = line.lowercased()
                if lower.hasPrefix("content-disposition:") {
                    name = value(of: "name", in: line) ?? ""
                    filename = value(of: "filename", in: line)
                }
            }
            guard !name.isEmpty || filename != nil else { continue }
            parts.append(MultipartPart(name: name, filename: filename, data: content))
        }
        return parts
    }

    private static func value(of key: String, in line: String) -> String? {
        guard let range = line.range(of: key + "=\"") else { return nil }
        let rest = line[range.upperBound...]
        guard let end = rest.firstIndex(of: "\"") else { return nil }
        return String(rest[..<end])
    }
}

extension WiFiTransferServer {
    static let page = #"""
    <!DOCTYPE html>
    <html lang="zh-CN">
    <head>
    <meta charset="utf-8">
    <meta name="viewport" content="width=device-width, initial-scale=1, maximum-scale=1">
    <title>LoopBox 无线传输</title>
    <style>
      :root { color-scheme: light dark; }
      * { box-sizing: border-box; }
      body { margin: 0; font-family: -apple-system, "PingFang SC", "Segoe UI", sans-serif;
             background: #0f1115; color: #f2f4f8; }
      .wrap { max-width: 720px; margin: 0 auto; padding: 24px 18px 60px; }
      h1 { font-size: 22px; margin: 8px 0 4px; }
      p.sub { color: #8c94a3; font-size: 14px; margin: 0 0 22px; }
      .card { background: #181b22; border: 1px solid #262b35; border-radius: 16px; padding: 18px; margin-bottom: 18px; }
      .drop { border: 1.5px dashed #3a4150; border-radius: 14px; padding: 26px 16px; text-align: center; cursor: pointer; }
      .drop.hot { border-color: #3c7aff; background: rgba(60,122,255,.08); }
      .drop b { display: block; margin-bottom: 6px; }
      .drop span { color: #8c94a3; font-size: 13px; }
      input[type=file] { display: none; }
      button { appearance: none; border: 0; border-radius: 10px; padding: 11px 18px; font-size: 15px;
               background: #3c7aff; color: #fff; font-weight: 600; }
      button:disabled { background: #2a3040; color: #6f7889; }
      .bar { height: 6px; border-radius: 3px; background: #262b35; overflow: hidden; margin-top: 14px; }
      .bar > i { display: block; height: 100%; width: 0%; background: #3c7aff; transition: width .15s; }
      ul { list-style: none; margin: 0; padding: 0; }
      li { display: flex; align-items: center; gap: 10px; padding: 11px 0; border-bottom: 1px solid #232833; font-size: 14px; }
      li:last-child { border-bottom: 0; }
      li a { color: #7aa7ff; text-decoration: none; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
      li .size { margin-left: auto; color: #8c94a3; font-size: 12px; flex: none; }
      .empty { color: #8c94a3; font-size: 14px; padding: 8px 0; }
      .log { font-size: 13px; color: #8c94a3; margin-top: 12px; min-height: 18px; }
    </style>
    </head>
    <body>
    <div class="wrap">
      <h1>LoopBox 无线传输</h1>
      <p class="sub">同一 Wi-Fi 下与 iPhone 互传文件，无需账号。</p>

      <div class="card">
        <div class="drop" id="drop">
          <b>点击选择文件，或拖拽到这里</b>
          <span>支持视频、图片、文档等任意格式</span>
        </div>
        <input type="file" id="picker" multiple>
        <div class="bar"><i id="bar"></i></div>
        <div class="log" id="log"></div>
      </div>

      <div class="card">
        <ul id="list"><li class="empty">加载中…</li></ul>
      </div>
    </div>

    <script>
    var drop = document.getElementById('drop');
    var picker = document.getElementById('picker');
    var bar = document.getElementById('bar');
    var log = document.getElementById('log');

    function human(n) {
      if (!n) return '0 B';
      var u = ['B','KB','MB','GB','TB'], i = Math.floor(Math.log(n) / Math.log(1024));
      return (n / Math.pow(1024, i)).toFixed(i ? 1 : 0) + ' ' + u[i];
    }

    function refresh() {
      fetch('/api/list').then(function (r) { return r.json(); }).then(function (items) {
        var list = document.getElementById('list');
        if (!items.length) { list.innerHTML = '<li class="empty">还没有文件</li>'; return; }
        list.innerHTML = items.map(function (it) {
          return '<li><a href="' + it.url + '" download>' + it.name + '</a><span class="size">' + human(it.size) + '</span></li>';
        }).join('');
      }).catch(function () {
        document.getElementById('list').innerHTML = '<li class="empty">读取失败</li>';
      });
    }

    function upload(files) {
      if (!files || !files.length) return;
      var form = new FormData();
      for (var i = 0; i < files.length; i++) { form.append('file', files[i], files[i].name); }
      var xhr = new XMLHttpRequest();
      xhr.open('POST', '/upload');
      xhr.upload.onprogress = function (e) {
        if (e.lengthComputable) { bar.style.width = (e.loaded / e.total * 100).toFixed(1) + '%'; }
      };
      xhr.onload = function () {
        log.textContent = xhr.status === 200 ? '上传完成' : '上传失败（' + xhr.status + '）';
        bar.style.width = '0%';
        refresh();
      };
      xhr.onerror = function () { log.textContent = '网络错误'; bar.style.width = '0%'; };
      log.textContent = '上传中…';
      xhr.send(form);
    }

    drop.addEventListener('click', function () { picker.click(); });
    picker.addEventListener('change', function () { upload(picker.files); picker.value = ''; });
    ['dragenter','dragover'].forEach(function (t) {
      drop.addEventListener(t, function (e) { e.preventDefault(); drop.classList.add('hot'); });
    });
    ['dragleave','drop'].forEach(function (t) {
      drop.addEventListener(t, function (e) { e.preventDefault(); drop.classList.remove('hot'); });
    });
    drop.addEventListener('drop', function (e) { upload(e.dataTransfer.files); });

    refresh();
    setInterval(refresh, 5000);
    </script>
    </body>
    </html>
    """#
}
