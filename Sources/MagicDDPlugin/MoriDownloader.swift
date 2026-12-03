import Foundation

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// MARK: - MoriDownloader: direct download of a resolved MediaItem
//
// Mirrors the template's DownloadService (delegate-based URLSession
// downloadTask so progress works on iOS; the file is moved, not copied,
// from the temporary location). Differences from the template:
//   * Input is a Mori `MediaItem` (direct media URL + optional headers
//     dict — Referer/Cookie headers MUST be sent when present, the
//     scrapers only return URLs that work with them).
//   * Filename comes from a user template + FilenameSanitizer, not from
//     a yt-dlp-style video/format pair.
//   * Foreground only: no background session, no resume data.
//
// Filename template placeholders (all components sanitized):
//   %(title)s   — the result title passed by the caller
//   %(id)s     — the source id passed by the caller (last path component
//                 of the source URL, e.g. a short-video id); "media" if
//                 none is supplied
//   %(type)s    — the MediaItem type label (e.g. MP4, MP3, 720p)
//   %(quality)s — the MediaItem quality, if any
//   %(ext)s     — file extension, from FilenameSanitizer.fileExtension
// Default template when none is supplied: "%(title)s-%(id)s.%(ext)s"
// (same default the home view uses). If the expanded name has no
// extension, ".%(ext)s" is appended.

public final class MoriDownloader: NSObject {

    public typealias ProgressHandler = @Sendable (Double) -> Void

    /// Default filename template (Settings stores the user's template
    /// in preferences; pass it in, or nil for this default).
    public static let defaultFilenameTemplate = "%(title)s-%(id)s.%(ext)s"

    private var session: URLSession!
    private let lock = NSLock()
    private var progressHandlers: [Int: ProgressHandler] = [:]
    private var completions: [Int: CheckedContinuation<URL, Error>] = [:]
    private var destinations: [Int: URL] = [:]

    public override init() {
        super.init()
        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = 60
        configuration.timeoutIntervalForResource = 60 * 60 * 24
        session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
    }

    /// Download `item` into `directory`. Returns the saved file URL.
    /// If the exact file already exists it is returned without
    /// re-downloading (yt-dlp-style, same as the template).
    public func download(
        _ item: MediaItem,
        title: String,
        sourceID: String? = nil,
        filenameTemplate: String? = nil,
        to directory: URL,
        progress: @escaping ProgressHandler = { _ in }
    ) async throws -> URL {
        guard let url = item.urlValue, url.scheme == "http" || url.scheme == "https" else {
            throw MoriError.scrapeFailed("Invalid media URL")
        }
        let filename = Self.filename(for: item, title: title, sourceID: sourceID, template: filenameTemplate)
        let destination = directory.appendingPathComponent(filename)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        if FileManager.default.fileExists(atPath: destination.path) {
            return destination
        }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        for (key, value) in item.headers {
            request.setValue(value, forHTTPHeaderField: key)
        }

        return try await withCheckedThrowingContinuation { continuation in
            let task = session.downloadTask(with: request)
            lock.lock()
            progressHandlers[task.taskIdentifier] = progress
            completions[task.taskIdentifier] = continuation
            destinations[task.taskIdentifier] = destination
            lock.unlock()
            task.resume()
        }
    }

    public func cancelAll() {
        session.getAllTasks { tasks in
            tasks.forEach { $0.cancel() }
        }
    }

    // MARK: Filename

    public static func filename(for item: MediaItem, title: String, sourceID: String? = nil, template: String?) -> String {
        let ext = FilenameSanitizer.fileExtension(for: item)
        let rawTemplate = (template?.isEmpty == false) ? template! : defaultFilenameTemplate
        let quality = (item.quality?.isEmpty == false) ? FilenameSanitizer.sanitize(item.quality!) : ""
        let id = (sourceID?.isEmpty == false) ? FilenameSanitizer.sanitize(sourceID!) : "media"
        var name = rawTemplate
            .replacingOccurrences(of: "%(title)s", with: FilenameSanitizer.sanitize(title))
            .replacingOccurrences(of: "%(id)s", with: id)
            .replacingOccurrences(of: "%(type)s", with: FilenameSanitizer.sanitize(item.type))
            .replacingOccurrences(of: "%(quality)s", with: quality)
            .replacingOccurrences(of: "%(ext)s", with: ext)
        if URL(fileURLWithPath: name).pathExtension.isEmpty {
            name += ".\(ext)"
        }
        return name
    }

    // MARK: Delegate state

    private func takeState(for taskIdentifier: Int) -> (ProgressHandler?, CheckedContinuation<URL, Error>?, URL?) {
        lock.lock()
        defer { lock.unlock() }
        return (
            progressHandlers[taskIdentifier],
            completions[taskIdentifier],
            destinations[taskIdentifier]
        )
    }

    private func clearState(for taskIdentifier: Int) {
        lock.lock()
        defer { lock.unlock() }
        progressHandlers.removeValue(forKey: taskIdentifier)
        completions.removeValue(forKey: taskIdentifier)
        destinations.removeValue(forKey: taskIdentifier)
    }
}

extension MoriDownloader: URLSessionDownloadDelegate {

    public func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        guard totalBytesExpectedToWrite > 0 else { return }
        let (handler, _, _) = takeState(for: downloadTask.taskIdentifier)
        handler?(Double(totalBytesWritten) / Double(totalBytesExpectedToWrite))
    }

    public func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        let (_, _, destination) = takeState(for: downloadTask.taskIdentifier)
        guard let destination else { return }
        // Move into place now; the temp file is deleted after this call.
        try? FileManager.default.removeItem(at: destination)
        do {
            try FileManager.default.moveItem(at: location, to: destination)
        } catch {
            let (_, continuation, _) = takeState(for: downloadTask.taskIdentifier)
            clearState(for: downloadTask.taskIdentifier)
            continuation?.resume(throwing: error)
        }
    }

    public func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let (_, continuation, destination) = takeState(for: task.taskIdentifier)
        clearState(for: task.taskIdentifier)
        guard let continuation else { return }
        if let error {
            continuation.resume(throwing: error)
        } else if let destination, FileManager.default.fileExists(atPath: destination.path) {
            continuation.resume(returning: destination)
        } else {
            continuation.resume(throwing: MoriError.scrapeFailed("Download finished without a file"))
        }
    }
}
