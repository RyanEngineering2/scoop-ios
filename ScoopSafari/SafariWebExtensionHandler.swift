import Foundation
import os
import Photos
import SafariServices

/// Shows up in the simulator test's log of this extension.
private let log = Logger(subsystem: "com.ryanengineering2.scoop", category: "safari")

/// Answers content.js, whose messages come in through background.js.
///
/// - `save`: saves one picture or video.
/// - `cancel`: stops a save.
/// - `look-up`: lists what's in a post on X or pixiv, whose pages don't say where their videos
///   and other pages are.
/// - `sizes`: how large some files are.
///
/// Safari can drop an answer that takes long. So apart from `cancel`, every message names a `job`,
/// and is answered within about a second: with the result, or with `waiting`. The page then sends
/// the same message again. The first one starts the job, the others find it under way or done.
final class SafariWebExtensionHandler: NSObject, NSExtensionRequestHandling {
    func beginRequest(with context: NSExtensionContext) {
        let item = context.inputItems.first as? NSExtensionItem
        let message = item?.userInfo?[SFExtensionMessageKey] as? [String: Any]
        Task {
            let answer = await Self.answer(to: message ?? [:])
            let response = NSExtensionItem()
            response.userInfo = [SFExtensionMessageKey: answer]
            context.completeRequest(returningItems: [response])
        }
    }

    /// An answer is `waiting`, or `ok`, or has an `error` to show and a `code` that content.js understands.
    private static func answer(to message: [String: Any]) async -> [String: Any] {
        let page = (message["page"] as? String).flatMap(URL.init(string:))
        let job = message["job"] as? String ?? ""

        switch message["type"] as? String {
        case "save":
            let addresses = webAddresses(message["candidates"])
            guard !job.isEmpty, !addresses.isEmpty else {
                return ["code": "download", "error": "There was nothing to download."]
            }
            let isVideo = message["isVideo"] as? Bool ?? false
            return await Saves.shared.save(job, from: addresses, page: page, isVideo: isVideo).message
        case "cancel":
            await Saves.shared.cancel(job)
            return ["ok": true]
        case "look-up":
            let link = webAddresses([message["link"] as? String ?? ""]).first
            let post = message["post"] as? String
            let work = message["work"] as? String
            return await Questions.shared.answer(job) {
                Answer(message: await lookUp(link, post: post, work: work))
            }.message
        case "sizes":
            let addresses = webAddresses(message["urls"])
            return await Questions.shared.answer(job) {
                Answer(message: ["ok": true, "sizes": await sizes(of: addresses, page: page)])
            }.message
        default:
            return ["code": "download", "error": "Scoop doesn't know this request."]
        }
    }

    private static func webAddresses(_ value: Any?) -> [URL] {
        (value as? [String] ?? [])
            .compactMap(URL.init(string:))
            .filter { ["http", "https"].contains($0.scheme?.lowercased() ?? "") }
    }

    // MARK: - Posts

    /// - Parameters:
    ///   - post: the post as X's own website got it in Safari, where the person may be signed in.
    ///   - work: the same for a pixiv work's pages.
    private static func lookUp(_ link: URL?, post: String?, work: String?) async -> [String: Any] {
        do {
            let found: FoundPictures
            if let link, let id = XPost.id(in: link) {
                if let post, let seen = try? XPost.pictures(fromWebsite: Data(post.utf8), id: id, page: link) {
                    log.notice("X post: read what the page got")
                    found = seen
                } else {
                    log.notice("X post: asking X (the page had \(post == nil ? "nothing" : "no pictures", privacy: .public))")
                    found = try await XPost.lookUp(id: id, page: link)
                }
            } else if let link, let id = PixivWork.id(in: link) {
                if let work, let seen = try? PixivWork.pictures(from: Data(work.utf8), id: id) {
                    log.notice("pixiv work: read what the page got")
                    found = seen
                } else {
                    found = try await PixivWork.lookUp(id: id)
                }
            } else {
                return ["code": "look-up", "error": "Scoop can't look up this post."]
            }
            // Safari doesn't make GIFs: it saves X's GIFs as the videos they are, and a pixiv animation's first frame.
            let hasFrames = found.pictures.contains { picture in
                guard case .frames? = picture.animation?.source else { return false }
                return true
            }
            let note = hasFrames
                ? "This work is an animation. Here Scoop saves its first frame; the Scoop app saves it as a GIF."
                : found.note ?? ""
            return ["ok": true, "pictures": found.pictures.map(describe), "note": note]
        } catch {
            return ["code": "look-up", "error": error.localizedDescription]
        }
    }

    /// The same form as collect.js uses.
    private static func describe(_ picture: Picture) -> [String: Any] {
        var entry: [String: Any] = [
            "candidates": picture.candidates.map(\.absoluteString),
            "alt": picture.altText,
            "ticked": picture.startsSelected,
        ]
        if let thumbnail = picture.thumbnail { entry["thumb"] = thumbnail.absoluteString }
        if case .video(let url)? = picture.animation?.source { entry["versions"] = [["url": url.absoluteString]] }
        if let video = picture.video {
            if let seconds = video.seconds { entry["seconds"] = seconds }
            entry["versions"] = video.versions.map { version -> [String: Any] in
                var described: [String: Any] = ["url": version.url.absoluteString]
                if let width = version.width { described["width"] = width }
                if let height = version.height { described["height"] = height }
                return described
            }
        }
        return entry
    }

    private static func sizes(of addresses: [URL], page: URL?) async -> [String: Int] {
        await withTaskGroup(of: (String, Int?).self) { group in
            for address in addresses.prefix(24) {
                group.addTask { (address.absoluteString, await PictureSaver.size(of: address, page: page)) }
            }
            var sizes: [String: Int] = [:]
            for await (address, size) in group { sizes[address] = size }
            return sizes
        }
    }
}

/// Plain values only, so it's safe to hand from one task to another.
private struct Answer: @unchecked Sendable {
    var message: [String: Any]
}

/// The look-ups and file sizes being found, and those that were.
private actor Questions {
    static let shared = Questions()

    private var started: Set<String> = []
    private var answers: [String: Answer] = [:]

    func answer(_ job: String, _ find: @escaping @Sendable () async -> Answer) async -> Answer {
        if started.insert(job).inserted {
            Task { answers[job] = await find() }
        }
        for _ in 0..<10 {
            if let answer = answers[job] { return answer }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return answers[job] ?? Answer(message: ["waiting": true])
    }
}

/// The saves under way, and those that finished.
private actor Saves {
    enum State {
        case saving(progress: Double)
        case saved(width: Int, height: Int)
        case failed(code: String, error: String)

        var message: [String: Any] {
            switch self {
            case .saving(let progress): ["waiting": true, "progress": progress]
            case .saved(let width, let height): ["ok": true, "width": width, "height": height]
            case .failed(let code, let error): ["code": code, "error": error]
            }
        }
    }

    static let shared = Saves()

    private var states: [String: State] = [:]
    private var tasks: [String: Task<Void, Never>] = [:]

    func save(_ job: String, from addresses: [URL], page: URL?, isVideo: Bool) async -> State {
        if states[job] == nil {
            states[job] = .saving(progress: 0)
            tasks[job] = Task { await run(job, from: addresses, page: page, isVideo: isVideo) }
        }
        // Answer as soon as it's done, so that small pictures don't take a whole second each.
        for _ in 0..<10 {
            guard case .saving = states[job] else { break }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return states[job] ?? .saving(progress: 0)
    }

    func cancel(_ job: String) {
        tasks[job]?.cancel()
    }

    private func run(_ job: String, from addresses: [URL], page: URL?, isVideo: Bool) async {
        do {
            try await PictureSaver.askForPhotos()
            let download = try await PictureSaver.download(addresses, page: page, isVideo: isVideo) { fraction in
                Task { await Saves.shared.report(fraction, for: job) }
            }
            try Task.checkCancellation()
            try await PictureSaver.addToPhotos(download)
            states[job] = .saved(width: download.width, height: download.height)
        } catch PictureSaver.SaveError.photosDenied {
            states[job] = .failed(code: "photos", error: PictureSaver.SaveError.photosDenied.localizedDescription)
        } catch {
            states[job] = .failed(code: "download", error: error.localizedDescription)
        }
        tasks[job] = nil
    }

    private func report(_ fraction: Double, for job: String) {
        if case .saving = states[job] { states[job] = .saving(progress: fraction) }
    }
}
