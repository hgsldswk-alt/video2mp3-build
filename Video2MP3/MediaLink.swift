import Foundation
import UniformTypeIdentifiers

enum MediaLink {
    static func parse(_ text: String) -> URL? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.utf8.count <= 8_192,
              let parts = URLComponents(string: trimmed), parts.scheme?.lowercased() == "https",
              let host = parts.host, !host.isEmpty, parts.user == nil, parts.password == nil else { return nil }
        return parts.url
    }

    static func filename(_ response: HTTPURLResponse) throws -> (String, UTType?) {
        guard (200..<300).contains(response.statusCode), response.statusCode != 206 else {
            throw MediaProblem.linkDownload
        }
        let mime = response.mimeType?.lowercased()
        let type = mime.flatMap { UTType(mimeType: $0) }
        let suggested = response.suggestedFilename ?? "Media"
        let ext = (suggested as NSString).pathExtension.lowercased()
        let byName = UTType(filenameExtension: ext)
        if ["m3u", "m3u8", "mpd", "html", "htm"].contains(ext)
            || mime?.hasPrefix("text/") == true || mime?.contains("mpegurl") == true || mime?.contains("dash+xml") == true {
            throw MediaProblem.linkMedia
        }
        if let type, type.conforms(to: .audio) || type.conforms(to: .movie) { return (suggested, type) }
        if mime == nil || mime == "application/octet-stream" || mime == "binary/octet-stream",
           let byName, byName.conforms(to: .audio) || byName.conforms(to: .movie) { return (suggested, byName) }
        if mime == nil || mime == "application/octet-stream" || mime == "binary/octet-stream" {
            return (suggested, nil)
        }
        throw MediaProblem.linkMedia
    }

    static func download(_ url: URL) async throws -> SourceVideo {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }
        let transfer: (URL, URLResponse)
        do { transfer = try await session.download(from: url) }
        catch {
            try Task.checkCancellation()
            if MediaProblem.isDiskFull(error) { throw MediaProblem.notEnoughSpace }
            throw MediaProblem.linkDownload
        }
        let (temporary, response) = transfer
        defer { try? MediaFiles.fm.removeItem(at: temporary) }
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse, http.url?.scheme?.lowercased() == "https" else {
            throw MediaProblem.linkDownload
        }
        let (name, type) = try filename(http)
        return try MediaFiles.stage(temporary, preferredType: type, suggestedName: name)
    }
}
