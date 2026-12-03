import XCTest
@testable import MagicDDCore

final class UtilityTests: XCTestCase {

    // MARK: - FilenameSanitizer

    func testSanitizerStripsIllegalCharacters() {
        XCTAssertEqual(FilenameSanitizer.sanitize("a/b\\c:d*e?f\"g<h>i|j"), "a_b_c_d_e_f_g_h_i_j")
    }

    func testSanitizerCollapsesUnderscoreRuns() {
        XCTAssertEqual(FilenameSanitizer.sanitize("a///b"), "a_b")
    }

    func testSanitizerEmptyBecomesVideo() {
        XCTAssertEqual(FilenameSanitizer.sanitize(""), "video")
        XCTAssertEqual(FilenameSanitizer.sanitize("///"), "video")
        XCTAssertEqual(FilenameSanitizer.sanitize("___"), "video")
        XCTAssertEqual(FilenameSanitizer.sanitize("..."), "video")
    }

    func testSanitizerStripsLeadingTrailingDotsAndSpaces() {
        XCTAssertEqual(FilenameSanitizer.sanitize("  .My Video.  "), "My Video")
    }

    func testSanitizerCapsAt200Characters() {
        let long = String(repeating: "a", count: 300)
        XCTAssertEqual(FilenameSanitizer.sanitize(long).count, 200)
    }

    func testSanitizerKeepsOrdinaryNames() {
        XCTAssertEqual(FilenameSanitizer.sanitize("Never Gonna Give You Up"), "Never Gonna Give You Up")
    }

    func testFilenamePreservesExtensionFromURL() {
        let result = ScrapeResult(title: "My Video", type: .video)
        let item = MediaItem(type: "MP4", url: "https://cdn.example.com/video-720p.mp4")
        XCTAssertEqual(FilenameSanitizer.filename(for: result, item: item), "My Video.mp4")
    }

    func testFilenameInfersExtensionFromTypeLabel() {
        let result = ScrapeResult(title: "Song", type: .audio)
        let mp3 = MediaItem(type: "MP3", url: "https://cdn.example.com/audio")
        XCTAssertEqual(FilenameSanitizer.filename(for: result, item: mp3), "Song.mp3")
        let photo = MediaItem(type: "PHOTO", url: "https://cdn.example.com/photo")
        XCTAssertEqual(FilenameSanitizer.filename(for: result, item: photo), "Song.jpg")
    }

    func testFilenameWithEmptyTitleBecomesVideo() {
        let result = ScrapeResult(title: "", type: .video)
        let item = MediaItem(type: "MP4", url: "https://cdn.example.com/v.mp4")
        XCTAssertEqual(FilenameSanitizer.filename(for: result, item: item), "video.mp4")
    }

    func testFilenameWithIDShape() {
        let item = MediaItem(type: "MP4", url: "https://cdn.example.com/v.mp4")
        XCTAssertEqual(
            FilenameSanitizer.filename(title: "My/Video", id: "abc:123", item: item),
            "My_Video-abc_123.mp4"
        )
    }

    // MARK: - BundleVersion

    func testVersionCompareNumericNotLexicographic() {
        XCTAssertEqual(compareVersions("4.10.0", "4.9.0"), .orderedDescending)
        XCTAssertEqual(compareVersions("4.9.0", "4.10.0"), .orderedAscending)
        XCTAssertEqual(compareVersions("4.7.0", "4.7.0"), .orderedSame)
    }

    func testVersionCompareMissingComponentsCountAsZero() {
        XCTAssertEqual(compareVersions("4.7", "4.7.0"), .orderedSame)
        XCTAssertEqual(compareVersions("4.7.1", "4.7"), .orderedDescending)
    }

    func testVersionCompareStripsVPrefix() {
        XCTAssertEqual(compareVersions("v4.7.0", "4.7.0"), .orderedSame)
        XCTAssertEqual(normalizedVersion("v4.7.0"), "4.7.0")
        XCTAssertEqual(normalizedVersion("  V4.8.1 "), "4.8.1")
    }

    func testIsNewerVersion() {
        XCTAssertTrue(isNewerVersion("4.8.0", than: "4.7.0"))
        XCTAssertTrue(isNewerVersion("v4.8.1", than: "4.7.0"))
        XCTAssertFalse(isNewerVersion("4.7.0", than: "4.7.0"))
        XCTAssertFalse(isNewerVersion("4.6.9", than: "4.7.0"))
    }

    func testParseVersionHandlesNonNumericComponents() {
        XCTAssertEqual(parseVersion("4.7.0"), [4, 7, 0])
        XCTAssertEqual(parseVersion("v4.7"), [4, 7])
        XCTAssertEqual(parseVersion("4.x.1"), [4, 0, 1])
    }

    // MARK: - Models / errors

    func testMoriErrorDescriptions() {
        XCTAssertNotNil(MoriError.unsupportedPlatform.errorDescription)
        XCTAssertEqual(MoriError.scrapeFailed("boom").errorDescription, "Scrape failed: boom")
        XCTAssertEqual(MoriError.noMedia.errorDescription, "No downloadable media found")
        XCTAssertEqual(MoriError.engineNotReady("no bundle").errorDescription, "Scraper engine not ready: no bundle")
    }

    func testBundleSourceVersion() {
        XCTAssertNil(BundleSource.bundled.version)
        XCTAssertEqual(BundleSource.cached("4.7.0").version, "4.7.0")
        XCTAssertEqual(BundleSource.updated("4.8.0").version, "4.8.0")
    }
}
