import Foundation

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
let video = #"{"type":"video","media_url_https":"https://pbs.twimg.com/ext_tw_video_thumb/1/pu/img/v.jpg"}"#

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
check("may be saved straight away", two.isXPost, true)

let mixed = try XPost.pictures(from: answer(media: "[\(photo("AA")),\(video)]"), page: page)
check("video left out and mentioned", [mixed.pictures.count, mixed.note == nil ? 0 : 1], [1, 1])

let quoting = try XPost.pictures(
    from: answer(media: "[\(photo("AA"))]", quoted: #"{"mediaDetails":[\#(photo("QQ"))]}"#), page: page)
check("quoted pictures offered but not ticked", quoting.pictures.map(\.startsSelected), [true, false])
let onlyQuoted = try XPost.pictures(
    from: answer(media: "null", quoted: #"{"mediaDetails":[\#(photo("QQ"))]}"#), page: page)
check("ticked when they're all there is", onlyQuoted.pictures.map(\.startsSelected), [true])

check("only video", error { _ = try XPost.pictures(from: answer(media: "[\(video)]"), page: page) }, "onlyVideo")
check("only words", error { _ = try XPost.pictures(from: answer(media: "null"), page: page) }, "noPictures")
check("restricted", error {
    _ = try XPost.pictures(from: Data(#"{"__typename":"TweetTombstone","tombstone":{}}"#.utf8), page: page)
}, "unavailable")
check("not JSON", error { _ = try XPost.pictures(from: Data("<html>".utf8), page: page) }, "unavailable")

// MARK: What collect.js sends

let collected = FoundPictures(collected: [
    "url": "https://e.com/p", "title": "T",
    "pictures": [
        ["candidates": ["https://e.com/big.jpg", "https://e.com/small.jpg"], "thumb": "https://e.com/small.jpg", "alt": "Cat"],
        ["candidates": [String]()],
    ],
])
check("collected page", collected?.pictures.map(\.candidates.count), [2])
check("a whole page is never saved straight away", collected?.isXPost, false)

if CommandLine.arguments.contains("--live") {
    let link = URL(string: "https://x.com/perrypumas/status/894001459754180609")!
    let live = try await XPost.lookUp(id: XPost.id(in: link)!, page: link)
    check("live post", live.pictures.count, 4)
}

print(failures == 0 ? "All good." : "\(failures) failed.")
exit(failures == 0 ? 0 : 1)
