import Foundation

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// MARK: - Scrape envelope parsing
//
// Parses the Mori scraper envelope defensively. The bundle returns
// (see BUILD_SPEC.md):
//   success: {status: true, result: {...}}
//   failure: {status: false, message: "...", statusCode?: number}
// and the result is:
//   {title, author, thumbnail, type, downloads: [...], sourceUrl}
//
// Every field may be missing or empty, so parsing never throws for a
// missing field — it substitutes a default instead. Only a failure
// envelope, or JSON that is not an object at all, throws.

/// Parse raw envelope JSON data into a `ScrapeResult`.
///
/// - Throws: `MoriError.scrapeFailed` for a failure envelope or for JSON
///   that is not an object.
public func parseScrapeEnvelope(_ data: Data) throws -> ScrapeResult {
    let jsonObject: Any
    do {
        jsonObject = try JSONSerialization.jsonObject(with: data, options: [])
    } catch {
        throw MoriError.scrapeFailed("Invalid JSON: \(error.localizedDescription)")
    }
    guard let envelope = jsonObject as? [String: Any] else {
        throw MoriError.scrapeFailed("Unexpected response format")
    }
    return try parseScrapeEnvelope(envelope)
}

/// Parse an already-decoded envelope dictionary into a `ScrapeResult`.
public func parseScrapeEnvelope(_ envelope: [String: Any]) throws -> ScrapeResult {
    let status = envelope["status"] as? Bool ?? false
    guard status else {
        let message = envelope["message"] as? String
        let trimmed = message?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        throw MoriError.scrapeFailed(trimmed.isEmpty ? "Unknown error" : trimmed)
    }
    guard let result = envelope["result"] as? [String: Any] else {
        // `status: true` with no result object: treat as an empty result
        // rather than crashing the caller.
        return ScrapeResult()
    }
    return parseScrapeResult(result)
}

/// Parse a Mori `result` dictionary into a `ScrapeResult`.
///
/// Missing fields fall back to defaults (`""` / `.unknown` / `[]`).
/// `downloads` items are deduplicated by URL (first occurrence wins) and
/// items with an empty URL are dropped. `headers` dictionaries are kept
/// as-is (non-string values are stringified). `thumbnail` may be a `data:`
/// URI — it is kept as-is.
public func parseScrapeResult(_ result: [String: Any]) -> ScrapeResult {
    let title = stringField(result["title"])
    let author = stringField(result["author"])
    // Thumbnail may be a plain URL or a data: URI; keep as-is.
    let thumbnail = stringField(result["thumbnail"])
    let type = MediaKind(parsing: stringField(result["type"]))
    let sourceUrl = stringField(result["sourceUrl"])
    let downloads = parseDownloads(result["downloads"])
    return ScrapeResult(
        title: title,
        author: author,
        thumbnail: thumbnail,
        type: type,
        downloads: downloads,
        sourceUrl: sourceUrl
    )
}

/// Parse the `downloads` array, deduplicating by URL (first wins).
public func parseDownloads(_ value: Any?) -> [MediaItem] {
    guard let items = value as? [[String: Any]] else { return [] }
    var seenURLs = Set<String>()
    var downloads: [MediaItem] = []
    for item in items {
        guard let mediaItem = parseDownloadItem(item) else { continue }
        guard seenURLs.insert(mediaItem.url).inserted else { continue }
        downloads.append(mediaItem)
    }
    return downloads
}

/// Parse one download item. Returns `nil` when the item has no usable URL.
public func parseDownloadItem(_ item: [String: Any]) -> MediaItem? {
    let url = stringField(item["url"]).trimmingCharacters(in: .whitespacesAndNewlines)
    guard !url.isEmpty else { return nil }
    return MediaItem(
        type: stringField(item["type"], default: "VIDEO"),
        quality: optionalStringField(item["quality"]),
        url: url,
        thumbnail: optionalStringField(item["thumbnail"]),
        headers: stringDictionary(item["headers"]),
        isMirror: item["isMirror"] as? Bool ?? false
    )
}

// MARK: - Defensive field helpers

/// A field that may be a string, a number, or missing; numbers are
/// stringified, anything else (including `nil`/`NSNull`) becomes `default`.
public func stringField(_ value: Any?, default defaultValue: String = "") -> String {
    switch value {
    case let string as String:
        return string
    case let number as NSNumber:
        return number.stringValue
    case nil:
        return defaultValue
    default:
        return defaultValue
    }
}

/// Like `stringField`, but missing/empty values become `nil`.
public func optionalStringField(_ value: Any?) -> String? {
    let string = stringField(value)
    return string.isEmpty ? nil : string
}

/// A `[String: String]` dictionary; non-string values are stringified and
/// kept, non-dictionary values become `[:]`.
public func stringDictionary(_ value: Any?) -> [String: String] {
    guard let dict = value as? [String: Any] else { return [:] }
    var result: [String: String] = [:]
    result.reserveCapacity(dict.count)
    for (key, rawValue) in dict {
        switch rawValue {
        case let string as String:
            result[key] = string
        case let number as NSNumber:
            result[key] = number.stringValue
        default:
            result[key] = "\(rawValue)"
        }
    }
    return result
}
