// Run by index.html. window.checks resolves to { passed, failed: [names] }.

window.checks = (async () => {
  const list = document.getElementById("results");
  const failed = [];
  let passed = 0;

  function check(name, actual, expected) {
    const ok = JSON.stringify(actual) === JSON.stringify(expected);
    const line = document.createElement("li");
    line.textContent = ok ? `ok: ${name}` : `FAILED: ${name}: got ${JSON.stringify(actual)}, wanted ${JSON.stringify(expected)}`;
    if (!ok) line.className = "bad";
    list.append(line);
    ok ? passed += 1 : failed.push(line.textContent);
  }

  const wait = (ms) => new Promise((done) => setTimeout(done, ms));
  const best = (url) => ScoopFinder.upgrade(new URL(url))[0] ?? null;
  const local = (name) => `${location.origin}/ScoopSafari/Web/${name}`;

  // ---- Larger versions ----
  check("X, new address", best("https://pbs.twimg.com/media/AbC-1_x?format=jpg&name=small"),
    "https://pbs.twimg.com/media/AbC-1_x?format=jpg&name=orig");
  check("X, png", best("https://pbs.twimg.com/media/AbC?format=png&name=360x360"),
    "https://pbs.twimg.com/media/AbC?format=png&name=orig");
  check("X, old address", best("https://pbs.twimg.com/media/AbC.jpg:large"),
    "https://pbs.twimg.com/media/AbC?format=jpg&name=orig");
  check("X, webp asks for the uploaded formats", ScoopFinder.upgrade(new URL("https://pbs.twimg.com/media/A?format=webp&name=small")).slice(0, 2),
    ["https://pbs.twimg.com/media/A?format=jpg&name=orig", "https://pbs.twimg.com/media/A?format=png&name=orig"]);
  const pixiv = "https://i.pximg.net/img-original/img/2026/12/12/23/08/25/153160942_p1";
  check("pixiv", ScoopFinder.upgrade(new URL("https://i.pximg.net/c/540x540_70/img-master/img/2026/12/12/23/08/25/153160942_p1_master1200.jpg")),
    [`${pixiv}.jpg`, `${pixiv}.png`, `${pixiv}.gif`, "https://i.pximg.net/img-master/img/2026/12/12/23/08/25/153160942_p1_master1200.jpg"]);
  check("pixiv, square preview", best("https://i.pximg.net/c/250x250_80_a2/custom-thumb/img/2026/12/12/23/08/25/153160942_p1_custom1200.jpg"), `${pixiv}.jpg`);
  check("pixiv original left alone", best(`${pixiv}.png`), null);
  check("Reddit", best("https://preview.redd.it/my-title-here-v0-abc123def.jpg?width=640&crop=smart&auto=webp&s=ff"),
    "https://i.redd.it/abc123def.jpg");
  check("Bluesky", best("https://cdn.bsky.app/img/feed_thumbnail/plain/did:plc:abc/bafk@jpeg"),
    "https://cdn.bsky.app/img/feed_fullsize/plain/did:plc:abc/bafk@jpeg");
  check("Pinterest", best("https://i.pinimg.com/236x/aa/bb/cc/aabbcc.jpg"), "https://i.pinimg.com/originals/aa/bb/cc/aabbcc.jpg");
  check("Imgur thumbnail", best("https://i.imgur.com/AbCdEfGl.jpg"), "https://i.imgur.com/AbCdEfG.jpg");
  check("Imgur original left alone", best("https://i.imgur.com/AbCdEfG.jpg"), null);
  check("Wikimedia", best("https://upload.wikimedia.org/wikipedia/commons/thumb/a/a9/Name_x.jpg/330px-Name_x.jpg"),
    "https://upload.wikimedia.org/wikipedia/commons/a/a9/Name_x.jpg");
  check("Wikimedia, thumbnail server", best("https://thumb.wikimedia.org/wikipedia/commons/thumb/2/27/T_2023.jpg/500px-T_2023.jpg?utm_source=en"),
    "https://upload.wikimedia.org/wikipedia/commons/2/27/T_2023.jpg");
  check("Wikimedia drawing left alone", best("https://upload.wikimedia.org/wikipedia/commons/thumb/a/a9/Map.svg/330px-Map.svg.png"), null);
  check("WordPress", best("https://blog.example/wp-content/uploads/2026/01/cat-1024x768.jpg"),
    "https://blog.example/wp-content/uploads/2026/01/cat.jpg");
  check("Unknown site left alone", best("https://example.com/cat-1024x768.jpg"), null);
  check("srcset with commas in addresses", ScoopFinder.parseSrcset("https://e.com/w_100,h_50/a.jpg 100w, https://e.com/w_900,h_450/a.jpg 900w", 50),
    [{ url: "https://e.com/w_100,h_50/a.jpg", width: 100 }, { url: "https://e.com/w_900,h_450/a.jpg", width: 900 }]);
  check("srcset with 2x", ScoopFinder.parseSrcset("a.jpg, b.jpg 2x", 50), [{ url: "a.jpg", width: 50 }, { url: "b.jpg", width: 100 }]);

  // ---- Finding pictures ----
  await Promise.all([...document.images].map((image) => image.decode().catch(() => {})));
  window.scrollTo(0, 0);
  const firsts = (id) => ScoopFinder.picturesIn(document.getElementById(id)).map((picture) => picture.candidates[0]);
  check("X post: four pictures, once each, no avatar", firsts("x-post"), [1, 2, 3, 4].map((n) => local(`icon-512.png?x${n}`)));
  check("X's older design, once", firsts("old-post"), [local("icon-512.png?old")]);
  check("Largest srcset entry wins", firsts("glass-post"), [local("icon-512.png?glass"), local("icon-256.png?second")]);
  check("Pictures in a shadow root", firsts("shadow-post"), [local("icon-512.png?s1"), local("icon-512.png?s2")]);
  const page = ScoopFinder.collect();
  check("Whole page", page.pictures.length, 11);
  const bests = page.pictures.map((picture) => picture.candidates[0]);
  check("Thumbnail that links to the full picture", bests.includes(local("icon-512.png?linked")), true);
  check("<picture> source", bests.includes(local("icon-512.png?pic")), true);
  check("Tiny icon skipped", bests.some((url) => url.endsWith("?tiny")), false);

  let shared;
  ExtensionPreprocessingJS.run({ completionFunction: (result) => { shared = result; } });
  check("Share button gets the same list", shared.pictures.length, 11);
  check("...in a form Safari can pass on", JSON.parse(JSON.stringify(shared)), shared);

  // ---- Holding ----
  const sheet = () => [...document.documentElement.children].find((element) => element.shadowRoot)?.shadowRoot;
  const tiles = () => [...sheet().querySelectorAll(".tile")];
  const text = (selector) => sheet()?.querySelector(selector)?.textContent ?? null;

  async function touch(element, { ms = 600, move = 0 } = {}) {
    element.scrollIntoView({ block: "center" });
    await wait(30);
    const rect = element.getBoundingClientRect();
    const x = rect.left + rect.width / 2;
    const y = rect.top + rect.height / 2;
    let target = document.elementFromPoint(x, y);
    while (target.shadowRoot?.elementFromPoint(x, y)) target = target.shadowRoot.elementFromPoint(x, y);
    const send = (type, dy = 0) => {
      const finger = new Touch({ identifier: 1, target, clientX: x, clientY: y + dy });
      const event = new TouchEvent(type, {
        bubbles: true, cancelable: true, composed: true, changedTouches: [finger], touches: type === "touchend" ? [] : [finger],
      });
      target.dispatchEvent(event);
      return event;
    };
    send("touchstart");
    if (move) send("touchmove", move);
    await wait(ms);
    return send("touchend", move);
  }

  document.getElementById("x-post").scrollIntoView();
  await wait(100);
  check("Links laid over pictures are marked", document.querySelectorAll("#x-grid a[data-scoop-cover]").length, 4);
  check("...and other links aren't", document.getElementById("words").hasAttribute("data-scoop-cover"), false);
  const late = document.querySelector("#x-grid .photo").cloneNode(true);
  late.querySelector("a").removeAttribute("data-scoop-cover");
  document.getElementById("x-post").append(late);
  await wait(200);
  check("...also on pictures added later", late.querySelector("a").hasAttribute("data-scoop-cover"), true);
  late.remove();

  const photo = document.querySelector("#x-grid .photo:nth-child(2)");
  let end = await touch(photo, { ms: 200 });
  check("Quick tap does nothing", [sheet() ?? null, end.defaultPrevented], [null, false]);
  await touch(photo, { move: 40 });
  check("Scrolling does nothing", sheet() ?? null, null);
  await touch(document.getElementById("plain"));
  check("Holding text does nothing", sheet() ?? null, null);

  end = await touch(photo);
  check("Holding a picture opens the post's four", text("strong"), "4 pictures");
  check("Letting go doesn't open the link", end.defaultPrevented, true);
  check("Both scopes are offered", [...sheet().querySelectorAll(".scope button")].map((button) => button.textContent),
    ["This post (4)", "Whole page (11)"]);
  check("Save button counts them", text(".save"), "Save 4 to Photos");
  tiles()[0].click();
  check("Unticking one", text(".save"), "Save 3 to Photos");
  sheet().querySelector("[data-scope=page]").click();
  check("Whole page", [text("strong"), text(".save")], ["11 pictures", "Save 11 to Photos"]);
  sheet().querySelector("[data-scope=post]").click();
  check("Back to the post, ticks kept", text(".save"), "Save 3 to Photos");

  window.sent.length = 0;
  sheet().querySelector(".save").click();
  await wait(400);
  check("Sends the ticked ones in order", window.sent.map((message) => message.candidates[0]), [2, 3, 4].map((n) => local(`icon-512.png?x${n}`)));
  check("Says so", text(".message"), "Saved 3 pictures to Photos.");
  check("Shows the saved size", tiles()[1].querySelector(".size").textContent, "2048 × 1536");
  await wait(1600);
  check("Closes by itself", sheet() ?? null, null);

  await touch(document.getElementById("glass-img"));
  check("Picture under a see-through layer", text("strong"), "2 pictures");
  window.failNext = { code: "download", error: "The site refused the download (error 403)." };
  sheet().querySelector(".save").click();
  await wait(300);
  check("One failure is reported", text(".message"), "Saved 1 of 2. The site refused the download (error 403).");
  check("...and can be tried again", text(".save"), "Save 1 to Photos");
  window.failNext = { code: "photos" };
  sheet().querySelector(".save").click();
  await wait(200);
  check("No Photos access: link to the app", sheet().querySelector(".message a").getAttribute("href"), "scoop://photos");
  check("Offers Files in the app, for this page", sheet().querySelector("a.files").getAttribute("href"),
    `scoop://open?link=${encodeURIComponent(location.href)}`);
  sheet().querySelector(".top button").click();
  check("Cancel closes", sheet() ?? null, null);

  // Answers that never come. The real limit is 15 seconds, so make that one timer short.
  const setTimer = window.setTimeout;
  window.setTimeout = (work, ms, ...rest) => setTimer(work, ms === 15_000 ? 60 : ms, ...rest);
  await touch(document.getElementById("glass-img"));
  let before = window.sent.length;
  window.loseAnswers = 2;
  sheet().querySelector(".save").click();
  await wait(1700);
  check("Two lost answers: still saved, and only once each", [text(".message"), window.sent.length - before], ["Saved 2 pictures to Photos.", 2]);
  await wait(1600);

  await touch(document.getElementById("glass-img"));
  window.loseAnswers = 1000;
  sheet().querySelector(".save").click();
  await wait(1700);
  window.loseAnswers = 0;
  window.setTimeout = setTimer;
  check("No answer at all: says so and stops waiting", text(".message").startsWith("Scoop's app part didn't answer."), true);
  check("...and can be tried again", [text(".save"), sheet().querySelector(".save").disabled], ["Save 2 to Photos", false]);
  sheet().querySelector(".top button").click();

  await touch(document.getElementById("shadow-post"), {});
  check("Holding inside a shadow root", text("strong"), "2 pictures");
  sheet().querySelector(".top button").click();

  window.pressToolbarButton();
  check("Toolbar button shows the whole page", [text("strong"), sheet().querySelectorAll(".scope button").length], ["11 pictures", 0]);
  sheet().querySelector(".top button").click();

  // ---- Videos ----
  const clips = document.createElement("article");
  clips.innerHTML = `
    <video id="clip" style="width:200px;height:150px" preload="none" poster="/ScoopSafari/Web/icon-256.png?poster" title="A clip">
      <source src="/clips/a.m3u8" type="application/x-mpegURL">
      <source src="/clips/a-small.mp4" type="video/mp4" label="480p">
      <source src="/clips/a-1920x1080.mp4" type="video/mp4">
      <source src="/clips/a.webm" type="video/webm" size="2160">
      <source src="/clips/a-720p.mp4" type="video/mp4">
    </video>
    <video id="stream" style="width:200px;height:150px" preload="none" src="/clips/b.m3u8"></video>`;
  document.body.prepend(clips);
  window.scrollTo(0, 0);
  const clip = document.getElementById("clip");
  const file = (name) => `${location.origin}/clips/${name}`;
  const [found] = ScoopFinder.picturesIn(clips);
  check("Video: every file that can be saved, best first", found.versions, [
    { url: file("a-1920x1080.mp4"), width: 1920, height: 1080 },
    { url: file("a-720p.mp4"), height: 720 },
    { url: file("a-small.mp4"), height: 480 },
  ]);
  check("...with its still and name", [found.thumb, found.alt], [local("icon-256.png?poster"), "A clip"]);
  check("Streamed video is counted, not offered", [ScoopFinder.picturesIn(clips).length, ScoopFinder.videosLeftOut(clips)], [1, 1]);
  check("Share button gets both", [ScoopFinder.collect().pictures.length, ScoopFinder.collect().videosLeftOut], [12, 1]);
  check("Size in an address", [ScoopFinder.videoQuality({ width: 720, height: 1280 }), ScoopFinder.videoQuality({})], [720, 0]);

  await touch(clip);
  await wait(120);
  const menu = () => sheet().querySelector(".quality select");
  check("Holding a video opens it", [text("strong"), text(".save")], ["1 video", "Save 1 to Photos"]);
  check("Says that the other can't be saved", text(".message").startsWith("A video here can't be saved"), true);
  check("Quality menu, with sizes", [...menu().options].map((option) => option.textContent), ["Best (1080p) · 24 MB", "720p · 3.2 MB", "480p · 3.2 MB"]);
  check("Starts at the best", tiles()[0].querySelector(".size").textContent, "1920 × 1080");
  menu().value = "720";
  menu().dispatchEvent(new Event("change"));
  await wait(20);
  before = window.sent.length;
  sheet().querySelector(".save").click();
  await wait(30);
  check("Shows how far it is", text(".save"), "Saving 1 of 1 · 42%");
  await wait(200);
  check("Saves the chosen quality, then smaller, then larger", window.sent[before].candidates, [file("a-720p.mp4"), file("a-small.mp4"), file("a-1920x1080.mp4")]);
  check("...as a video", [window.sent[before].isVideo, text(".message")], [true, "Saved 1 video to Photos."]);
  await wait(1600);

  await touch(clip);
  check("Remembers the quality", menu().value, "720");
  window.keepSaving = true;
  sheet().querySelector(".save").click();
  await wait(100);
  sheet().querySelector(".top button").click();
  await wait(60);
  window.keepSaving = false;
  check("Cancel stops a save that's under way", [window.cancelled.length, sheet() ?? null], [1, null]);

  await touch(clip);
  window.keepRestarting = 1;
  sheet().querySelector(".save").click();
  await wait(700);
  window.keepRestarting = 0;
  check("Gives up on a save that keeps starting over", [text(".message").startsWith("The download kept getting cut off."), window.cancelled.length], [true, 2]);
  sheet().querySelector(".top button").click();

  const still = document.createElement("img");
  still.style.cssText = "width:200px;height:150px";
  still.src = "https://pbs.twimg.com/ext_tw_video_thumb/1/pu/img/v.jpg";
  clips.append(still);
  check("X's still of a video isn't a picture", [ScoopFinder.picturesIn(clips).length, ScoopFinder.hasVideo(clips)], [1, true]);
  await touch(still);
  check("...but can be held", sheet() != null, true);
  sheet()?.querySelector(".top button").click();
  still.remove();

  await touch(document.getElementById("stream"));
  check("Holding a streamed video says so", text(".message").startsWith("A video here can't be saved"), true);
  sheet().querySelector(".top button").click();
  await browser.storage.local.set({ videoQuality: null });

  // ---- What X's own website got (xpage.js) ----
  if (document.readyState === "loading") await new Promise((done) => document.addEventListener("DOMContentLoaded", done));
  const kept = (id) => JSON.parse(scoopXPage.get(id));
  check("Post in the page that X's server built", [kept("77")?.media_entities2[0].media_url_https, kept("77")?.details.full_text],
    ["https://pbs.twimg.com/media/SSR.jpg", "a <b>"]);
  const xAnswer = await fetch("/ci/web/graphql/TweetDetail.json");
  check("X's website still gets its answer", Boolean((await xAnswer.json()).data), true);
  await wait(50);
  check("Post the website asked for, with a notice on it", [kept("88")?.__typename, kept("88")?.legacy.extended_entities.media.length], ["Tweet", 1]);
  check("Post that X won't show", kept("89")?.__typename, "TweetTombstone");
  const older = new XMLHttpRequest();
  older.open("GET", "/ci/web/graphql/TweetResultByRestId.json");
  older.responseType = "json";
  await new Promise((done) => { older.onload = done; older.send(); });
  check("Post asked for the older way", kept("90")?.media_entities2[0].media_url_https, "https://pbs.twimg.com/media/XHR.jpg");
  check("A shorter copy doesn't replace the full one", kept("88")?.legacy.extended_entities.media.length, 1);
  check("Post it hasn't seen", scoopXPage.get("1"), null);
  let toldContent = null;
  const hear = (event) => { toldContent = JSON.parse(event.detail); };
  document.addEventListener("scoop-x-post", hear);
  document.dispatchEvent(new CustomEvent("scoop-x-ask", { detail: "90" }));
  document.removeEventListener("scoop-x-post", hear);
  check("Answers content.js", [toldContent?.id, JSON.parse(toldContent?.post ?? "null")?.rest_id], ["90", "90"]);
  await fetch("/ci/web/graphql/UserMedia.json");
  await wait(50);
  const taken = (name) => JSON.parse(scoopXPage.take(name)).map((post) => post.rest_id);
  check("A profile's posts with pictures, newest first, any capitals", taken("pics"), ["1003", "101"]);
  check("...each handed on once", taken("Pics"), []);
  check("...someone else's are theirs", taken("other"), ["102"]);
  check("...and an older answer's post by the same account", taken("b"), ["88"]);
  // The Media tab's grid: posts without "rest_id", pictures without "type", videos without files.
  await fetch("/ci/web/graphql/UserMediaGrid.json");
  await wait(50);
  check("Grid: posts known by their ID or their place, not a repost inside", taken("grid"), ["202", "201"]);
  check("...holding back the videos that came without their files", scoopXPage.get("203") != null, true);
  await fetch("/ci/web/graphql/UserMediaVideos.json");
  await wait(50);
  check("...until another answer brings them", taken("grid"), ["203"]);
  check("...which replace the grid's copy", JSON.parse(scoopXPage.get("203")).media_entities2[0].video_info.variants.length, 1);
  await wait(4100);
  check("...or a while has gone by", taken("grid"), ["204"]);

  // As on X, where only the app part can tell where the video is.
  const realLink = ScoopFinder.postLink;
  ScoopFinder.postLink = () => "https://x.com/i/status/5";
  window.looksUp = { ok: true, note: "", pictures: [
    { candidates: [file("x-1280x720.mp4"), file("x-640x360.mp4")], thumb: local("icon-128.png?still"), alt: "", ticked: true, seconds: 65.2,
      versions: [{ url: file("x-1280x720.mp4"), width: 1280, height: 720 }, { url: file("x-640x360.mp4"), width: 640, height: 360 }] },
    { candidates: [local("icon-512.png?quoted")], thumb: local("icon-128.png?quoted"), alt: "", ticked: false },
  ] };
  await touch(document.getElementById("stream"));
  await wait(80);
  check("Looks the post up", window.lookedUp, ["https://x.com/i/status/5"]);
  check("...with nothing from the page, which hasn't got it", "post" in window.lookUps[0], false);
  check("...and shows what's in it", [text("strong"), text(".save"), text(".message")], ["2 items", "Save 1 to Photos", ""]);
  check("...next to the whole page", [...sheet().querySelectorAll(".scope button")].map((button) => button.textContent), ["This post (2)", "Whole page (14)"]);
  check("Length of the video", tiles()[0].querySelector(".length").textContent.endsWith("1:05"), true);
  sheet().querySelector(".top button").click();

  // The first answer gets lost, as happens when iOS is slow to start the app part.
  window.setTimeout = (work, ms, ...rest) => setTimer(work, ms === 15_000 ? 60 : ms, ...rest);
  // Two: the question about file sizes goes out first, then the look-up.
  window.loseAnswers = 2;
  await touch(document.getElementById("stream"));
  check("Says what it's doing, and shows what the page has", [text(".message"), text("strong")], ["Looking for the video…", "1 video"]);
  await wait(900);
  window.setTimeout = setTimer;
  check("A lost answer to a look-up doesn't matter", [text("strong"), window.lookedUp.length], ["2 items", 2]);
  sheet().querySelector(".top button").click();

  window.looksUp = null;
  await touch(clip);
  await wait(80);
  check("Post that can't be looked up: the page's own list stays", [text("strong"), text(".message").startsWith("The site didn't hand out")], ["1 video", true]);
  sheet().querySelector(".top button").click();

  // Safari may be signed in to X: what X's website got for the post goes along, for the app part to read.
  ScoopFinder.postLink = () => "https://x.com/i/status/77";
  await touch(clip);
  await wait(80);
  check("Sends what X's website got for the post", JSON.parse(window.lookUps.at(-1).post ?? "null")?.rest_id, "77");
  sheet().querySelector(".top button").click();

  // And to pixiv: the work's pages, as pixiv lists them for this page.
  const realFetch = window.fetch;
  window.fetch = async (address, ...rest) => String(address).endsWith("/ajax/illust/123/pages")
    ? new Response('{"error":false,"body":[]}') : realFetch(address, ...rest);
  ScoopFinder.postLink = () => "https://www.pixiv.net/artworks/123";
  await touch(clip);
  await wait(80);
  window.fetch = realFetch;
  check("Sends pixiv's list of the work's pages", [text(".message").startsWith("The site didn't hand out"), window.lookUps.at(-1).work],
    [true, '{"error":false,"body":[]}']);
  sheet().querySelector(".top button").click();
  ScoopFinder.postLink = realLink;
  clips.remove();

  await browser.storage.local.set({ offSites: [location.hostname] });
  await wait(20);
  await touch(photo);
  check("Switched off for this site", [sheet() ?? null, document.documentElement.hasAttribute("data-scoop-hold")], [null, false]);
  await browser.storage.local.set({ offSites: [] });

  window.scrollTo(0, 0);
  return { passed, failed };
})();
