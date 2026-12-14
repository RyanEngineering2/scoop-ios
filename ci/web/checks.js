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
  sheet().querySelector(".top button").click();
  check("Cancel closes", sheet() ?? null, null);

  // An answer that never comes. The real limit is 90 seconds, so make that one timer short.
  await touch(document.getElementById("glass-img"));
  const setTimer = window.setTimeout;
  window.setTimeout = (work, ms, ...rest) => setTimer(work, ms === 90_000 ? 100 : ms, ...rest);
  window.saveDelay = 100_000_000;
  sheet().querySelector(".save").click();
  await wait(300);
  window.setTimeout = setTimer;
  delete window.saveDelay;
  check("No answer: says so and stops waiting", text(".message").startsWith("Scoop's app part didn't answer."), true);
  check("...and can be tried again", [text(".save"), sheet().querySelector(".save").disabled], ["Save 2 to Photos", false]);
  sheet().querySelector(".top button").click();

  await touch(document.getElementById("shadow-post"), {});
  check("Holding inside a shadow root", text("strong"), "2 pictures");
  sheet().querySelector(".top button").click();

  window.pressToolbarButton();
  check("Toolbar button shows the whole page", [text("strong"), sheet().querySelector(".scope")], ["11 pictures", null]);
  sheet().querySelector(".top button").click();

  await browser.storage.local.set({ offSites: [location.hostname] });
  await wait(20);
  await touch(photo);
  check("Switched off for this site", [sheet() ?? null, document.documentElement.hasAttribute("data-scoop-hold")], [null, false]);
  await browser.storage.local.set({ offSites: [] });

  window.scrollTo(0, 0);
  return { passed, failed };
})();
