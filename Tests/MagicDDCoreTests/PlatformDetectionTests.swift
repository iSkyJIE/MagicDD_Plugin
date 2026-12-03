import XCTest
@testable import MagicDDCore

final class PlatformDetectionTests: XCTestCase {

    private func assertPlatform(_ url: String, _ expected: MoriPlatform, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(supportedPlatform(for: url), expected, url, file: file, line: line)
    }

    func testYouTube() {
        assertPlatform("https://www.youtube.com/watch?v=dQw4w9WgXcQ", .youTube)
        assertPlatform("https://youtu.be/dQw4w9WgXcQ", .youTube)
        assertPlatform("https://music.youtube.com/watch?v=dQw4w9WgXcQ", .youTube)
        assertPlatform("https://www.youtube.com/shorts/dQw4w9WgXcQ", .youTube)
    }

    func testTikTok() {
        assertPlatform("https://www.tiktok.com/@user/video/7350000000000000000", .tikTok)
        assertPlatform("https://vt.tiktok.com/abc123/", .tikTok)
        assertPlatform("https://vm.tiktok.com/abc123/", .tikTok)
    }

    func testInstagram() {
        assertPlatform("https://www.instagram.com/reel/ABC123/", .instagram)
        assertPlatform("https://www.instagram.com/p/ABC123/", .instagram)
    }

    func testTwitterAndX() {
        assertPlatform("https://twitter.com/user/status/123", .twitter)
        assertPlatform("https://x.com/user/status/123", .twitter)
        assertPlatform("https://mobile.twitter.com/user/status/123", .twitter)
    }

    func testSpotify() {
        assertPlatform("https://open.spotify.com/track/abc123", .spotify)
    }

    func testBilibili() {
        assertPlatform("https://www.bilibili.com/video/BV1xx411c7mD", .bilibili)
        assertPlatform("https://b23.tv/abc123", .bilibili)
        assertPlatform("https://www.bilibili.tv/video/123", .bilibili)
    }

    func testPixiv() {
        assertPlatform("https://www.pixiv.net/artworks/12345678", .pixiv)
    }

    func testRedNote() {
        assertPlatform("https://www.xiaohongshu.com/explore/abc123", .redNote)
        assertPlatform("https://www.rednote.com/explore/abc123", .redNote)
        assertPlatform("https://xhslink.com/abc123", .redNote)
    }

    func testDouyin() {
        assertPlatform("https://www.douyin.com/video/7350000000000000000", .douyin)
        assertPlatform("https://v.douyin.com/abc123/", .douyin)
    }

    func testThreads() {
        assertPlatform("https://www.threads.net/@user/post/abc123", .threads)
    }

    func testPinterest() {
        assertPlatform("https://www.pinterest.com/pin/123456789/", .pinterest)
        assertPlatform("https://pin.it/abc123", .pinterest)
    }

    func testAppleMusic() {
        assertPlatform("https://music.apple.com/us/album/abc/123", .appleMusic)
    }

    func testFacebook() {
        assertPlatform("https://www.facebook.com/watch/?v=123", .facebook)
        assertPlatform("https://fb.watch/abc123/", .facebook)
    }

    func testBandcampSubdomain() {
        assertPlatform("https://artistname.bandcamp.com/album/abc", .bandcamp)
        assertPlatform("https://bandcamp.com/album/abc", .bandcamp)
    }

    func testReddit() {
        assertPlatform("https://www.reddit.com/r/videos/comments/abc/title/", .reddit)
        assertPlatform("https://old.reddit.com/r/videos/comments/abc/title/", .reddit)
    }

    func testTeraBox() {
        assertPlatform("https://www.terabox.com/s/abc123", .teraBox)
        assertPlatform("https://1024tera.com/s/abc123", .teraBox)
        assertPlatform("https://mirrobox.com/s/abc123", .teraBox)
    }

    func testSoundCloud() {
        assertPlatform("https://soundcloud.com/artist/track-name", .soundCloud)
    }

    func testWeibo() {
        assertPlatform("https://weibo.com/1234567890/AbCdEfG", .weibo)
    }

    func testUnsupportedHostReturnsNil() {
        XCTAssertNil(supportedPlatform(for: "https://example.com/video/123"))
        XCTAssertNil(supportedPlatform(for: "https://www.google.com/search?q=video"))
        XCTAssertNil(supportedPlatform(for: "https://notyoutube.com/watch?v=123"))
    }

    func testEmptyAndGarbageReturnsNil() {
        XCTAssertNil(supportedPlatform(for: ""))
        XCTAssertNil(supportedPlatform(for: "   "))
        XCTAssertNil(supportedPlatform(for: "not a url at all"))
    }

    func testSchemelessURLWorks() {
        assertPlatform("www.tiktok.com/@user/video/7350000000000000000", .tikTok)
        assertPlatform("youtu.be/dQw4w9WgXcQ", .youTube)
    }

    func testUppercaseHostWorks() {
        assertPlatform("https://WWW.YOUTUBE.COM/watch?v=dQw4w9WgXcQ", .youTube)
    }

    func testAllPlatformsHaveDisplayNameAndScrapeFunction() {
        XCTAssertEqual(MoriPlatform.allCases.count, 18)
        for platform in MoriPlatform.allCases {
            XCTAssertFalse(platform.displayName.isEmpty, "\(platform)")
            XCTAssertTrue(platform.scrapeFunctionName.hasPrefix("scrape"), "\(platform)")
            XCTAssertFalse(platform.hosts.isEmpty, "\(platform)")
        }
        // Scrape function names are unique per platform.
        let names = MoriPlatform.allCases.map(\.scrapeFunctionName)
        XCTAssertEqual(Set(names).count, names.count)
    }
}
