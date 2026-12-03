import XCTest
@testable import MagicDDCore

final class ScrapeParsingTests: XCTestCase {

    private func fixtureData(_ name: String) throws -> Data {
        guard let url = Bundle.module.url(
            forResource: name, withExtension: "json", subdirectory: "Fixtures"
        ) else {
            XCTFail("Missing fixture \(name).json")
            return Data()
        }
        return try Data(contentsOf: url)
    }

    private func jsonData(_ string: String) -> Data {
        Data(string.utf8)
    }

    // MARK: - Success envelopes

    func testYouTubeSuccessFixture() throws {
        let result = try parseScrapeEnvelope(try fixtureData("youtube-success"))
        XCTAssertEqual(result.title, "Never Gonna Give You Up")
        XCTAssertEqual(result.author, "Rick Astley")
        XCTAssertEqual(result.type, .video)
        XCTAssertEqual(result.sourceUrl, "https://www.youtube.com/watch?v=dQw4w9WgXcQ")
        XCTAssertEqual(result.thumbnail, "https://i.ytimg.com/vi/dQw4w9WgXcQ/hqdefault.jpg")
        XCTAssertTrue(result.hasMedia)
    }

    func testYouTubeDownloadsDedupedByURL() throws {
        // The fixture lists 4 downloads; the last repeats the first URL.
        let result = try parseScrapeEnvelope(try fixtureData("youtube-success"))
        XCTAssertEqual(result.downloads.count, 3)
        let urls = result.downloads.map(\.url)
        XCTAssertEqual(Set(urls).count, urls.count)
        // First occurrence wins: the 720p MP4 keeps its headers.
        let mp4 = result.downloads.first { $0.url == "https://cdn.example.com/video-720p.mp4" }
        XCTAssertEqual(mp4?.quality, "720p")
    }

    func testYouTubeHeadersKept() throws {
        let result = try parseScrapeEnvelope(try fixtureData("youtube-success"))
        let mp4 = result.downloads.first { $0.type == "MP4" }
        XCTAssertEqual(mp4?.headers["Referer"], "https://www.youtube.com/")
        XCTAssertEqual(mp4?.headers["User-Agent"], "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36")
        let mp3 = result.downloads.first { $0.type == "MP3" }
        XCTAssertEqual(mp3?.headers["Referer"], "https://www.youtube.com/")
        XCTAssertEqual(mp3?.quality, "128kbps")
    }

    func testTikTokPhotoListFixture() throws {
        let result = try parseScrapeEnvelope(try fixtureData("tiktok-photos"))
        XCTAssertEqual(result.type, .image)
        XCTAssertEqual(result.title, "Sunset photo dump")
        XCTAssertEqual(result.author, "travel.diaries")
        XCTAssertEqual(result.downloads.count, 3)
        XCTAssertTrue(result.downloads.allSatisfy { $0.type == "PHOTO" })
        XCTAssertEqual(result.downloads[2].isMirror, true)
        XCTAssertEqual(result.downloads[1].thumbnail, "https://cdn.example.com/photo-2-thumb.jpg")
    }

    func testTikTokDataURIThumbnailKeptAsIs() throws {
        let result = try parseScrapeEnvelope(try fixtureData("tiktok-photos"))
        XCTAssertTrue(result.thumbnail.hasPrefix("data:image/jpeg;base64,"))
        XCTAssertEqual(result.thumbnail, "data:image/jpeg;base64,/9j/4AAQSkZJRgABAQEASABIAAD")
    }

    // MARK: - Failure envelopes

    func testFailureFixtureThrowsScrapeFailed() throws {
        let data = try fixtureData("failure")
        XCTAssertThrowsError(try parseScrapeEnvelope(data)) { error in
            XCTAssertEqual(error as? MoriError, .scrapeFailed("Video not found or removed"))
        }
    }

    func testFailureEnvelopeWithoutMessage() {
        let data = jsonData(#"{"status": false}"#)
        XCTAssertThrowsError(try parseScrapeEnvelope(data)) { error in
            XCTAssertEqual(error as? MoriError, .scrapeFailed("Unknown error"))
        }
    }

    func testMissingStatusTreatedAsFailure() {
        let data = jsonData(#"{"result": {"title": "x"}}"#)
        XCTAssertThrowsError(try parseScrapeEnvelope(data)) { error in
            XCTAssertEqual(error as? MoriError, .scrapeFailed("Unknown error"))
        }
    }

    func testNonObjectJSONThrows() {
        let data = jsonData(#"[1, 2, 3]"#)
        XCTAssertThrowsError(try parseScrapeEnvelope(data)) { error in
            XCTAssertEqual(error as? MoriError, .scrapeFailed("Unexpected response format"))
        }
    }

    func testInvalidJSONThrowsScrapeFailed() {
        let data = jsonData("not json at all")
        XCTAssertThrowsError(try parseScrapeEnvelope(data)) { error in
            guard case .scrapeFailed = error as? MoriError else {
                return XCTFail("Expected scrapeFailed, got \(error)")
            }
        }
    }

    // MARK: - Missing fields / defensive parsing

    func testMissingFieldsDefaultToEmpty() throws {
        let data = jsonData(#"{"status": true, "result": {}}"#)
        let result = try parseScrapeEnvelope(data)
        XCTAssertEqual(result.title, "")
        XCTAssertEqual(result.author, "")
        XCTAssertEqual(result.thumbnail, "")
        XCTAssertEqual(result.type, .unknown)
        XCTAssertEqual(result.sourceUrl, "")
        XCTAssertEqual(result.downloads, [])
        XCTAssertFalse(result.hasMedia)
    }

    func testSuccessWithoutResultObjectReturnsEmptyResult() throws {
        let data = jsonData(#"{"status": true}"#)
        let result = try parseScrapeEnvelope(data)
        XCTAssertEqual(result.title, "")
        XCTAssertEqual(result.downloads, [])
    }

    func testUnknownResultTypeMapsToUnknown() throws {
        let data = jsonData(#"{"status": true, "result": {"type": "slideshow"}}"#)
        let result = try parseScrapeEnvelope(data)
        XCTAssertEqual(result.type, .unknown)
    }

    func testDownloadItemWithEmptyURLIsDropped() {
        let downloads = parseDownloads([
            ["type": "MP4", "url": ""],
            ["type": "MP4", "url": "https://cdn.example.com/a.mp4"],
            ["type": "MP4"],
        ])
        XCTAssertEqual(downloads.count, 1)
        XCTAssertEqual(downloads[0].url, "https://cdn.example.com/a.mp4")
    }

    func testDownloadItemDefaults() {
        let item = parseDownloadItem(["url": "https://cdn.example.com/a.mp4"])
        XCTAssertEqual(item?.type, "VIDEO")
        XCTAssertNil(item?.quality)
        XCTAssertEqual(item?.headers, [:])
        XCTAssertEqual(item?.isMirror, false)
    }

    func testStringFieldCoercesNumbers() {
        XCTAssertEqual(stringField(NSNumber(value: 42)), "42")
        XCTAssertEqual(stringField(nil), "")
        XCTAssertEqual(stringField(NSNull()), "")
    }
}
