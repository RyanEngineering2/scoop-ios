import Foundation
import UniformTypeIdentifiers

var failures = 0

func check<T: Equatable>(_ name: String, _ actual: T, _ expected: T) {
    if actual == expected {
        print("ok: \(name)")
    } else {
        failures += 1
        print("FAILED: \(name): got \(actual), wanted \(expected)")
    }
}

func error(of work: () throws -> Void) -> String {
    do { try work(); return "none" } catch { return "\(error)" }
}

func fails(_ work: () async throws -> Void) async -> Bool {
    do { try await work(); return false } catch { return true }
}

// MARK: Links

func id(_ link: String) -> String? { XPost.id(in: URL(string: link)!) }
check("post link", id("https://x.com/name/status/894001459754180609?s=46&t=abc"), "894001459754180609")
check("photo link", id("https://x.com/name/status/123/photo/2"), "123")
check("old and mobile addresses", [id("https://twitter.com/a/status/5"), id("https://mobile.twitter.com/a/statuses/6")], ["5", "6"])
check("link without a name", id("https://x.com/i/web/status/77"), "77")
check("profile", id("https://x.com/name"), nil)
check("status with no number", id("https://x.com/name/status/"), nil)
check("another site that looks similar", id("https://notx.com/a/status/5"), nil)
check("token", XPost.token(for: "894001459754180609"), "26l6l8q7is")

// MARK: Answers (made up, in the shape X sends)

let page = URL(string: "https://x.com/a/status/1")!

func answer(media: String, quoted: String = "null") -> Data {
    Data("""
    {"__typename":"Tweet","text":"hi","user":{"name":"A","screen_name":"a","verified":false},
     "mediaDetails":\(media),"quoted_tweet":\(quoted)}
    """.utf8)
}

func photo(_ name: String, _ format: String = "jpg") -> String {
    """
    {"type":"photo","media_url_https":"https://pbs.twimg.com/media/\(name).\(format)",
     "original_info":{"width":4096,"height":2304,"focus_rects":[]}}
    """
}
let still = #""media_url_https":"https://pbs.twimg.com/ext_tw_video_thumb/1/pu/img/v.jpg","original_info":{"width":720,"height":1280}"#
func file(_ path: String, _ bitrate: Int) -> String {
    #"{"bitrate":\#(bitrate),"content_type":"video/mp4","url":"https://video.twimg.com/\#(path).mp4"}"#
}
let stream = #"{"content_type":"application/x-mpegURL","url":"https://video.twimg.com/a/pl/v.m3u8"}"#
let files = [stream, file("a/vid/avc1/480x852/b", 950_000), file("a/vid/avc1/720x1280/c", 2_176_000), file("a/vid/320x568/a", 632_000)]
let video = #"{"type":"video",\#(still),"video_info":{"duration_millis":65200,"variants":[\#(files.joined(separator: ","))]}}"#
let gif = #"{"type":"animated_gif",\#(still),"video_info":{"variants":[\#(file("tweet_video/g", 0))]}}"#
let streamOnly = #"{"type":"video",\#(still),"video_info":{"duration_millis":1000,"variants":[\#(stream)]}}"#

let two = try XPost.pictures(from: answer(media: "[\(photo("AA")),\(photo("B-_b", "png"))]"), page: page)
check("best versions", two.pictures.map(\.candidates[0].absoluteString), [
    "https://pbs.twimg.com/media/AA?format=jpg&name=orig",
    "https://pbs.twimg.com/media/B-_b?format=png&name=orig",
])
check("fallbacks", two.pictures[0].candidates.dropFirst().map(\.absoluteString), [
    "https://pbs.twimg.com/media/AA?format=jpg&name=4096x4096",
    "https://pbs.twimg.com/media/AA?format=jpg&name=large",
])
check("size and title", "\(two.pictures[0].pixelWidth!)x\(two.pictures[0].pixelHeight!) \(two.title)", "4096x2304 A (@a)")
check("no note", two.note, nil)
check("may be saved straight away", two.isOnePost, true)
check("named after the post in Files", two.pictures.map(\.fileName), ["1_1", "1_2"])
check("...in the account's folder", two.account, "@a")

let mixed = try XPost.pictures(from: answer(media: "[\(photo("AA")),\(video)]"), page: page)
check("photo and video", mixed.pictures.map { $0.video == nil }, [true, false])
let clip = mixed.pictures[1]
check("video qualities, best first", clip.video!.versions.map(\.quality), [720, 480, 320])
check("video size, length and still", "\(clip.pixelWidth!)x\(clip.pixelHeight!) \(clip.video!.seconds!) \(clip.thumbnail!)",
      "720x1280 65.2 https://pbs.twimg.com/ext_tw_video_thumb/1/pu/img/v?format=jpg&name=small")
func names(_ quality: Int?) -> [String] {
    clip.video!.addresses(upTo: quality).map { $0.deletingPathExtension().lastPathComponent }
}
check("best quality first", names(nil), ["c", "b", "a"])
check("chosen quality, then smaller, then larger", names(480), ["b", "a", "c"])
check("quality that isn't there: next one down", names(500), ["b", "a", "c"])
check("everything is larger: the smallest", names(100), ["a", "b", "c"])
let moving = try XPost.pictures(from: answer(media: "[\(gif)]"), page: page)
check("GIF is a video of the original's size", moving.pictures.map { $0.video?.versions.first?.quality }, [720])
let partly = try XPost.pictures(from: answer(media: "[\(photo("AA")),\(streamOnly)]"), page: page)
check("video without a file is mentioned", [partly.pictures.count, partly.note == nil ? 0 : 1], [1, 1])
check("...and counted", [partly.leftOut, mixed.leftOut], [1, 0])

let quoting = try XPost.pictures(
    from: answer(media: "[\(photo("AA"))]", quoted: #"{"mediaDetails":[\#(photo("QQ"))]}"#), page: page)
check("quoted pictures offered but not ticked", quoting.pictures.map(\.startsSelected), [true, false])
let onlyQuoted = try XPost.pictures(
    from: answer(media: "null", quoted: #"{"mediaDetails":[\#(photo("QQ"))]}"#), page: page)
check("ticked when they're all there is", onlyQuoted.pictures.map(\.startsSelected), [true])

check("only video without a file", error { _ = try XPost.pictures(from: answer(media: "[\(streamOnly)]"), page: page) }, "videoUnavailable")
check("only words", error { _ = try XPost.pictures(from: answer(media: "null"), page: page) }, "noPictures")
check("restricted", error {
    _ = try XPost.pictures(from: Data(#"{"__typename":"TweetTombstone","tombstone":{}}"#.utf8), page: page)
}, "unavailable")
check("not JSON", error { _ = try XPost.pictures(from: Data("<html>".utf8), page: page) }, "unavailable")

// MARK: Posts as X's own website gets them (made up, in the shapes X sends; see xpage.js)

// December 2026: media in "media_entities2", the name in the user's "core", the quote in "quoted_tweet_results".
let website = Data(#"""
{"__typename":"Tweet","rest_id":"1",
 "core":{"user_results":{"result":{"__typename":"User","core":{"name":"A","screen_name":"a"}}}},
 "legacy":{"possibly_sensitive":true},
 "media_entities2":[\#(photo("AA")),\#(video)],
 "quoted_tweet_results":{"result":{"__typename":"Tweet","rest_id":"2","media_entities2":[\#(photo("QQ"))]}}}
"""#.utf8)
let onWebsite = try XPost.pictures(fromWebsite: website, id: "1", page: page)
check("website: photo, video and quote", onWebsite.pictures.map { $0.video == nil }, [true, false, true])
check("website: the quote unticked", onWebsite.pictures.map(\.startsSelected), [true, true, false])
check("website: name and qualities", "\(onWebsite.title) \(onWebsite.pictures[1].video!.versions.map { $0.quality ?? 0 })", "A (@a) [720, 480, 320]")
check("website: may be saved straight away", onWebsite.isOnePost, true)

// Before: media in "legacy.extended_entities", the name in the user's "legacy", the quote in "quoted_status_result".
let olderWebsite = Data(#"""
{"__typename":"Tweet","rest_id":"3",
 "core":{"user_results":{"result":{"legacy":{"name":"B","screen_name":"b"}}}},
 "legacy":{"extended_entities":{"media":[\#(gif)]}},
 "quoted_status_result":{"result":{"__typename":"TweetWithVisibilityResults","tweet":{"rest_id":"4",
   "legacy":{"extended_entities":{"media":[\#(photo("QQ"))]}}}}}}
"""#.utf8)
let older = try XPost.pictures(fromWebsite: olderWebsite, id: "3", page: page)
check("older website: GIF and quote", [older.pictures.count, older.pictures[0].video == nil ? 0 : 1], [2, 1])
check("older website: name", older.title, "B (@b)")
check("website: another post", error { _ = try XPost.pictures(fromWebsite: website, id: "2", page: page) }, "unavailable")
check("website: post X won't show", error {
    _ = try XPost.pictures(fromWebsite: Data(#"{"__typename":"TweetTombstone","tombstone":{}}"#.utf8), id: "1", page: page)
}, "unavailable")
check("website: words only", error {
    _ = try XPost.pictures(fromWebsite: Data(#"{"__typename":"Tweet","rest_id":"5","legacy":{}}"#.utf8), id: "5", page: page)
}, "noPictures")

// MARK: pixiv

func work(_ link: String) -> String? { PixivWork.id(in: URL(string: link)!) }
check("work links", [
    work("https://www.pixiv.net/artworks/152819011"),
    work("https://www.pixiv.net/en/artworks/152819011?p=2#3"),
    work("https://www.pixiv.net/i/5"),
    work("https://www.pixiv.net/member_illust.php?mode=medium&illust_id=6"),
], ["152819011", "152819011", "5", "6"])
check("not work links", [
    work("https://www.pixiv.net/en/users/11"),
    work("https://www.pixiv.net/artworks/"),
    work("https://www.pixiv.net/novel/show.php?id=7"),
    work("https://notpixiv.net/artworks/8"),
    work("https://x.com/a/status/9"),
], [nil, nil, nil, nil, nil])

func pixivPage(_ file: String) -> String {
    let base = "https:\\/\\/i.pximg.net"  // pixiv writes its slashes like this
    return """
    {"urls":{"thumb_mini":"\(base)/c/128x128/img-master/img/1_p0_square1200.jpg",
     "small":"\(base)/c/540x540_70/img-master/img/1_p0_master1200.jpg",
     "regular":"\(base)/img-master/img/1_p0_master1200.jpg",
     "original":"\(base)/img-original/img/\(file)"},"width":2542,"height":2694}
    """
}
func pixivAnswer(_ pages: String) -> Data { Data(#"{"error":false,"message":"","body":[\#(pages)]}"#.utf8) }

let drawing = try PixivWork.pictures(from: pixivAnswer(pixivPage("1_p0.png") + "," + pixivPage("1_p1.jpg")), id: "1")
check("pixiv pages, originals first", drawing.pictures.map { $0.candidates.map(\.absoluteString) }, [
    ["https://i.pximg.net/img-original/img/1_p0.png", "https://i.pximg.net/img-master/img/1_p0_master1200.jpg"],
    ["https://i.pximg.net/img-original/img/1_p1.jpg", "https://i.pximg.net/img-master/img/1_p0_master1200.jpg"],
])
check("pixiv pages named as pixiv names them, in Files", drawing.pictures.map(\.fileName), ["1_p0", "1_p1"])
check("pixiv preview", drawing.pictures[0].thumbnail?.absoluteString,
      "https://i.pximg.net/c/540x540_70/img-master/img/1_p0_master1200.jpg")
check("pixiv downloads name the site", drawing.page.host, "www.pixiv.net")
check("pixiv may be saved straight away", [drawing.isOnePost, drawing.note == nil], [true, true])
let animation = try PixivWork.pictures(from: pixivAnswer(pixivPage("1_ugoira0.jpg")), id: "1")
check("pixiv animation: asks first and says why", [animation.isOnePost, animation.note == nil], [false, false])
let hidden = #"{"urls":{"thumb_mini":null,"small":null,"regular":null,"original":null},"width":1,"height":1}"#
check("pixiv work it won't show", error { _ = try PixivWork.pictures(from: pixivAnswer(hidden), id: "1") }, "unavailable")
check("pixiv error", error { _ = try PixivWork.pictures(from: pixivAnswer(""), id: "1") }, "unavailable")

// MARK: Which cookies go where

func cookie(_ domain: String, path: String = "/", expires: Date? = nil) -> HTTPCookie {
    var properties: [HTTPCookiePropertyKey: Any] = [.name: "PHPSESSID", .value: "1_a", .domain: domain, .path: path]
    if let expires { properties[.expires] = expires }
    return HTTPCookie(properties: properties)!
}
let ajax = URL(string: "https://www.pixiv.net/ajax/illust/1/pages")!
check("cookie for all of pixiv", cookie(".pixiv.net").validFor(ajax), true)
check("cookie for www only", [cookie("www.pixiv.net").validFor(ajax), cookie("accounts.pixiv.net").validFor(ajax)], [true, false])
check("cookie for another site", [cookie(".x.com").validFor(ajax), cookie(".notpixiv.net").validFor(ajax)], [false, false])
check("expired cookie", cookie(".pixiv.net", expires: Date(timeIntervalSinceNow: -60)).validFor(ajax), false)
check("cookie for another path", cookie(".pixiv.net", path: "/novel").validFor(ajax), false)

// MARK: Profiles

func handle(_ link: String) -> String? { XPost.profileHandle(in: URL(string: link)!) }
check("X profile links", [
    handle("https://x.com/NASA"), handle("https://x.com/NASA/media"), handle("https://twitter.com/a_b1?s=21&t=x"),
    handle("https://mobile.twitter.com/NASA/with_replies"),
], ["NASA", "NASA", "a_b1", "NASA"])
check("not X profile links", [
    handle("https://x.com/home"), handle("https://x.com/NASA/status/1"), handle("https://x.com/i/status/1"),
    handle("https://x.com/search?q=cats"), handle("https://x.com/"), handle("https://x.com/NASA/likes"),
    handle("https://x.com/name_that_is_far_too_long"), handle("https://notx.com/NASA"),
], [String?](repeating: nil, count: 8))

let profilePost = try JSONSerialization.jsonObject(with: website) as! [String: Any]
let ownPictures = XPost.ownPictures(fromWebsite: profilePost)
check("a profile's post: its own pictures and videos, not the quote's",
      ownPictures.map { "\($0.id) \($0.account ?? "-") \($0.pictures.compactMap(\.fileName))" }, #"1 @a ["1_1", "1_2"]"#)
check("a profile's post without pictures", XPost.ownPictures(fromWebsite: ["__typename": "Tweet", "rest_id": "5"]) == nil, true)

func artist(_ link: String) -> String? { PixivWork.artistID(in: URL(string: link)!) }
check("pixiv artist links", [
    artist("https://www.pixiv.net/en/users/34037353"), artist("https://www.pixiv.net/users/5/illustrations"),
    artist("https://www.pixiv.net/member.php?id=6"), artist("https://www.pixiv.net/member_illust.php?id=7"),
], ["34037353", "5", "6", "7"])
check("not pixiv artist links", [
    artist("https://www.pixiv.net/artworks/5"), artist("https://www.pixiv.net/member_illust.php?mode=medium&illust_id=6"),
    artist("https://www.pixiv.net/users/"), artist("https://x.com/users/5"),
], [String?](repeating: nil, count: 4))
let artistWorks = try PixivWork.workIDs(fromProfile: Data(#"""
{"error":false,"body":{"illusts":{"9":null,"100":null,"20":null},"manga":{"55":null},"novels":[]}}
"""#.utf8))
check("an artist's works, newest first", artistWorks, ["100", "55", "20", "9"])
let noManga = try PixivWork.workIDs(fromProfile: Data(#"{"error":false,"body":{"illusts":{"3":null},"manga":[]}}"#.utf8))
check("...with no manga", noManga, ["3"])
check("...or no artist", error { _ = try PixivWork.workIDs(fromProfile: Data(#"{"error":true,"message":"","body":[]}"#.utf8)) },
      "noArtist")

// MARK: Files

check("safe names", [
    FilesFolder.safeName("a/b:c"), FilesFolder.safeName("..hidden"), FilesFolder.safeName("  "),
    FilesFolder.safeName("花月 (pixiv)"),
], ["a-b-c", "hidden", "Scoop", "花月 (pixiv)"])
let shelf = FileManager.default.temporaryDirectory.appending(path: "scoop-check-\(UUID().uuidString)")
func download(_ text: String) throws -> PictureSaver.Download {
    let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".jpg")
    try Data(text.utf8).write(to: file)
    return PictureSaver.Download(file: file, type: .jpeg, width: 1, height: 1, name: "orig.jpg")
}
let shelfFolder = OpenFolder(url: shelf)
let firstSaved = try shelfFolder.add(download("one"), account: "@a", name: "1_1")
let savedAgain = try shelfFolder.add(download("one"), account: "@a", name: "1_1")
try shelfFolder.add(download("two!"), account: "@a", name: "1_1")
let unnamed = try shelfFolder.add(download("three"), account: nil, name: nil)
check("saved into the account's folder", firstSaved.path.hasSuffix("/@a/1_1.jpg"), true)
check("the same file isn't saved twice, another one is",
      try FileManager.default.contentsOfDirectory(atPath: shelf.appending(path: "@a").path).sorted(), ["1_1 2.jpg", "1_1.jpg"])
check("...and is where the first one went", savedAgain.lastPathComponent, "1_1.jpg")
check("no name of its own: the site's, outside any account's folder", unnamed.lastPathComponent, "orig.jpg")
try? FileManager.default.removeItem(at: shelf)

// MARK: What collect.js sends

let collected = FoundPictures(collected: [
    "url": "https://e.com/p", "title": "T",
    "pictures": [
        ["candidates": ["https://e.com/big.jpg", "https://e.com/small.jpg"], "thumb": "https://e.com/small.jpg", "alt": "Cat"],
        ["candidates": [String]()],
    ],
])
check("collected page", collected?.pictures.map(\.candidates.count), [2])
check("a whole page is never saved straight away", collected?.isOnePost, false)
let collectedVideo = FoundPictures(collected: [
    "url": "https://e.com/v", "videosLeftOut": 2,
    "pictures": [["candidates": ["https://e.com/v.mp4"], "seconds": 12.5, "versions": [
        ["url": "https://e.com/small.mp4", "height": 480], ["url": "https://e.com/v.mp4", "width": 1920, "height": 1080],
    ]] as [String: Any]],
])
check("collected video", collectedVideo?.pictures[0].video?.versions.map(\.quality), [1080, 480])
check("...without a still", collectedVideo?.pictures[0].thumbnail, nil)
check("...and the ones left out", collectedVideo?.note?.hasPrefix("2 videos on this page"), true)

if CommandLine.arguments.contains("--live") {
    let link = URL(string: "https://x.com/perrypumas/status/894001459754180609")!
    let live = try await XPost.lookUp(id: XPost.id(in: link)!, page: link)
    check("live post", live.pictures.count, 4)
    let liveWork = try await PixivWork.lookUp(id: "152819011")
    check("live pixiv work", liveWork.pictures.count, 4)
    check("live pixiv work's artist, for the folder", liveWork.account?.hasSuffix(" (pixiv)"), true)
    let liveArtist = try await PixivWork.works(ofArtist: "34037353", cookies: [])
    check("live pixiv artist: works and name", [liveArtist.ids.count >= 40, liveArtist.name != nil], [true, true])

    // The whole way for a video, except adding it to Photos.
    let videoLink = URL(string: "https://x.com/i/status/1577855540407197696")!
    let videoPost = try await XPost.lookUp(id: XPost.id(in: videoLink)!, page: videoLink)
    check("live photo and video", videoPost.pictures.map { $0.video == nil }, [true, false])
    let liveVideo = videoPost.pictures[1].video!
    check("live qualities", liveVideo.versions.map(\.quality), [720, 480, 320])
    let addresses = liveVideo.addresses(upTo: 480)
    let expected = await PictureSaver.size(of: addresses[0], page: videoLink)
    final class Seen: @unchecked Sendable { var fractions: [Double] = [] }
    let seen = Seen()
    let saved = try await PictureSaver.download(addresses, page: videoLink, isVideo: true) { seen.fractions.append($0) }
    check("downloads the chosen size", [saved.width, saved.height], [480, 600])
    check("file size known beforehand", try FileManager.default.attributesOfItem(atPath: saved.file.path)[.size] as? Int, expected)
    check("reports progress", (seen.fractions.max() ?? 0) > 0.5, true)
    check("a web page isn't a video", await fails { _ = try await PictureSaver.download([URL(string: "https://x.com/")!], page: nil, isVideo: true) }, true)
}

print(failures == 0 ? "All good." : "\(failures) failed.")
exit(failures == 0 ? 0 : 1)
