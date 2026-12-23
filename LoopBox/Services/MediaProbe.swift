import Foundation

struct ProbedMedia: Identifiable, Hashable {
    var id = UUID()
    var url: URL
    var title: String
    var kind: MediaKind
    var isStream: Bool
    var contentType: String?
}

enum ProbeError: LocalizedError {
    case invalidLink
    case nothingFound
    case requestFailed(String)

    var errorDescription: String? {
        switch self {
        case .invalidLink: return "链接格式不正确"
        case .nothingFound: return "该页面没有检测到可下载的媒体，试试播放一下视频再检测"
        case .requestFailed(let message): return "请求失败：\(message)"
        }
    }
}

/// 从一个网页 / 媒体链接里提取可下载的媒体地址。
enum MediaProbe {
    static let userAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1"

    static let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 20
        config.timeoutIntervalForResource = 60
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.httpAdditionalHeaders = ["User-Agent": userAgent]
        return URLSession(configuration: config)
    }()

    static func normalizedURL(from input: String) -> URL? {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if let url = URL(string: text), url.scheme != nil, url.host != nil {
            return url
        }
        if text.contains(".") && !text.contains(" ") {
            return URL(string: "https://" + text)
        }
        return nil
    }

    static func probe(_ url: URL) async throws -> [ProbedMedia] {
        if let kind = mediaKindFromExtension(url.pathExtension) {
            return [ProbedMedia(url: url, title: suggestedTitle(for: url), kind: kind, isStream: isStreamURL(url), contentType: nil)]
        }

        let head = try? await request(url: url, method: "HEAD")
        if let response = head?.1 {
            let mime = response.mimeType?.lowercased() ?? ""
            if let kind = mediaKindFromMime(mime) {
                return [ProbedMedia(url: url, title: suggestedTitle(for: url), kind: kind, isStream: mime.contains("mpegurl"), contentType: mime)]
            }
        }

        let get: (Data, HTTPURLResponse)
        do {
            if let result = try await request(url: url, method: "GET") {
                get = result
            } else {
                throw ProbeError.requestFailed("无响应")
            }
        } catch let error as ProbeError {
            throw error
        } catch {
            throw ProbeError.requestFailed(error.localizedDescription)
        }

        let mime = get.1.mimeType?.lowercased() ?? ""
        if let kind = mediaKindFromMime(mime) {
            return [ProbedMedia(url: url, title: suggestedTitle(for: url), kind: kind, isStream: mime.contains("mpegurl"), contentType: mime)]
        }

        let raw = String(decoding: get.0.prefix(4_000_000), as: UTF8.self)
        let pageTitle = extractTitle(from: raw) ?? suggestedTitle(for: url)
        let candidates = extractCandidates(from: raw, base: url)
        guard !candidates.isEmpty else { throw ProbeError.nothingFound }

        var seen = Set<String>()
        var results: [ProbedMedia] = []
        for candidate in candidates {
            guard !seen.contains(candidate.absoluteString) else { continue }
            seen.insert(candidate.absoluteString)
            let kind = mediaKindFromExtension(candidate.pathExtension) ?? .other
            results.append(
                ProbedMedia(
                    url: candidate,
                    title: pageTitle,
                    kind: kind,
                    isStream: isStreamURL(candidate),
                    contentType: nil
                )
            )
        }
        results.sort { lhs, rhs in
            if lhs.kind != rhs.kind { return lhs.kind == .video }
            return lhs.url.absoluteString < rhs.url.absoluteString
        }
        return Array(results.prefix(40))
    }

    // MARK: - 内部

    private static func request(url: URL, method: String) async throws -> (Data, HTTPURLResponse)? {
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8", forHTTPHeaderField: "Accept")
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { return nil }
        return (data, http)
    }

    private static func mediaKindFromExtension(_ ext: String) -> MediaKind? {
        let kind = MediaKind.from(fileExtension: ext)
        switch kind {
        case .video, .audio, .image:
            return ext.isEmpty ? nil : kind
        default:
            return nil
        }
    }

    private static func mediaKindFromMime(_ mime: String) -> MediaKind? {
        if mime.hasPrefix("video/") || mime.contains("mpegurl") { return .video }
        if mime.hasPrefix("audio/") { return .audio }
        if mime.hasPrefix("image/") { return .image }
        return nil
    }

    private static func isStreamURL(_ url: URL) -> Bool {
        url.pathExtension.lowercased() == "m3u8" || url.absoluteString.lowercased().contains(".m3u8")
    }

    private static func suggestedTitle(for url: URL) -> String {
        let last = url.lastPathComponent
        return last.isEmpty ? (url.host ?? "媒体") : last
    }

    private static func extractTitle(from html: String) -> String? {
        let pattern = "<title[^>]*>(.*?)</title>"
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive, .dotMatchesLineSeparators]) else {
            return nil
        }
        let range = NSRange(html.startIndex..., in: html)
        guard let match = regex.firstMatch(in: html, options: [], range: range),
              let titleRange = Range(match.range(at: 1), in: html) else { return nil }
        let title = html[titleRange]
            .replacingOccurrences(of: "&amp;", with: "&")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return title.isEmpty ? nil : String(title.prefix(80))
    }

    private static func extractCandidates(from html: String, base: URL) -> [URL] {
        let normalized = html.replacingOccurrences(of: "\\/", with: "/")
        let patterns = [
            #"https?://[^\s"'<>\\]+?\.(?:mp4|m3u8|webm|mov|m4v|mp3|m4a|aac|flv|mkv)(?:\?[^\s"'<>\\]*)?"#,
            #"//[^\s"'<>\\]+?\.(?:mp4|m3u8|webm|mov|m4v|mp3|m4a|aac|flv|mkv)(?:\?[^\s"'<>\\]*)?"#,
            #"/[^\s"'<>\\]+?\.(?:mp4|m3u8|webm|mov|m4v|mp3|m4a|aac)(?:\?[^\s"'<>\\]*)?"#
        ]

        var found: [URL] = []
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { continue }
            let range = NSRange(normalized.startIndex..., in: normalized)
            regex.enumerateMatches(in: normalized, options: [], range: range) { match, _, _ in
                guard let match, let swiftRange = Range(match.range, in: normalized) else { return }
                let text = String(normalized[swiftRange])
                if text.hasPrefix("https://") || text.hasPrefix("http://") {
                    if let url = URL(string: text) { found.append(url) }
                } else if text.hasPrefix("//") {
                    if let url = URL(string: (base.scheme ?? "https") + ":" + text) { found.append(url) }
                } else if text.hasPrefix("/"), let url = URL(string: text, relativeTo: base) {
                    found.append(url.absoluteURL)
                }
            }
        }
        return found
    }
}
