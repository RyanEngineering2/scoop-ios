// Hold a picture or video -> a sheet with everything in the post (or page) -> one Save button.
// Finding the pictures is collect.js's job; looking posts up, downloading and adding to Photos
// is done by SafariWebExtensionHandler.swift. "Pictures" below means videos too.

(() => {
  "use strict";

  if (window.scoopIsLoaded) return;
  window.scoopIsLoaded = true;

  const HOLD_MS = 450;    // Safari's own menu would appear at about 500
  const MOVE_LIMIT = 10;  // px; further than this is a scroll, not a hold
  const ANSWER_LIMIT = 15_000;  // ms; the app part answers within about a second, done or not
  const STUCK_LIMIT = 180_000;  // ms without any progress; downloads that stall fail by themselves before that
  const NO_ANSWER = { code: "no-app", error: "Scoop's app part didn't answer." };
  const site = location.hostname.replace(/^www\./, "");

  let holdIsOn = false;
  let videoLimit = null;  // the largest quality to save videos at, e.g. 720; null is the best there is
  let hold = null;   // { x, y, timer, fired } while a finger is down on a picture
  let sheet = null;

  // ---- On/off for this site ---------------------------------------------------------------

  async function readSetting() {
    let offSites = [];
    try {
      offSites = (await browser.storage.local.get("offSites")).offSites || [];
      videoLimit = (await browser.storage.local.get("videoQuality")).videoQuality || null;
    } catch (error) { /* keep the defaults */ }
    holdIsOn = !offSites.includes(site);
    document.documentElement.toggleAttribute("data-scoop-hold", holdIsOn);
  }

  browser.storage.onChanged.addListener(readSetting);
  readSetting();

  // ---- Links laid over pictures -----------------------------------------------------------

  // content.css stops Safari's own hold menu on pictures and on links around them. Some sites
  // (X is one) put an empty link next to the picture and stretch it on top instead, which CSS
  // can't recognise, so those links get a mark as their picture comes near the screen.
  function markCover(image) {
    const rect = image.getBoundingClientRect();
    const size = rect.width * rect.height;
    if (!size) return;
    const x = rect.left + rect.width / 2;
    const y = rect.top + rect.height / 2;
    let node = image.parentElement;
    for (let level = 0; node && level < 6; level += 1, node = node.parentElement) {
      const around = node.getBoundingClientRect();
      if (around.width * around.height > 3 * size) return;
      for (const link of node.querySelectorAll("a[href]:not([data-scoop-cover])")) {
        const cover = link.getBoundingClientRect();
        const overMiddle = x >= cover.left && x <= cover.right && y >= cover.top && y <= cover.bottom;
        if (overMiddle && cover.width * cover.height >= size / 2) link.setAttribute("data-scoop-cover", "");
      }
    }
  }

  const nearScreen = new IntersectionObserver((entries) => {
    for (const entry of entries) if (entry.isIntersecting) markCover(entry.target);
  }, { rootMargin: "300px" });

  function watchImages(root) {
    if (root.tagName === "IMG" || root.tagName === "VIDEO") nearScreen.observe(root);
    else root.querySelectorAll?.("img, video").forEach((image) => nearScreen.observe(image));
  }

  watchImages(document);
  new MutationObserver((changes) => {
    for (const change of changes) change.addedNodes.forEach(watchImages);
  }).observe(document.documentElement, { childList: true, subtree: true });

  // ---- Holding a picture ------------------------------------------------------------------

  function forgetHold() {
    if (hold) clearTimeout(hold.timer);
    hold = null;
  }

  document.addEventListener("touchstart", (event) => {
    forgetHold();
    if (!holdIsOn || sheet || event.touches.length !== 1) return;
    const { clientX: x, clientY: y } = event.touches[0];
    const held = ScoopFinder.pictureAt(x, y);
    if (!held) return;
    markCover(held.element);
    hold = { x, y, fired: false };
    hold.timer = setTimeout(() => {
      hold.fired = true;
      openSheet(held);
    }, HOLD_MS);
  }, { capture: true, passive: true });

  document.addEventListener("touchmove", (event) => {
    if (!hold || hold.fired) return;
    const { clientX, clientY } = event.touches[0];
    if (Math.hypot(clientX - hold.x, clientY - hold.y) > MOVE_LIMIT) forgetHold();
  }, { capture: true, passive: true });

  document.addEventListener("touchend", (event) => {
    if (hold?.fired) {
      // The finger lifting after a hold must not also open the link under it.
      event.preventDefault();
      event.stopImmediatePropagation();
    }
    forgetHold();
  }, { capture: true, passive: false });

  document.addEventListener("touchcancel", forgetHold, { capture: true, passive: true });

  // The toolbar button's "Show everything on this page".
  browser.runtime.onMessage.addListener((message) => {
    if (message?.type === "show-page" && !sheet) openSheet(null);
  });

  // ---- Talking to the app part ------------------------------------------------------------

  // Safari can drop an answer, which would otherwise leave this waiting for good.
  async function askOnce(message) {
    try {
      const answer = await Promise.race([
        browser.runtime.sendMessage({ ...message, page: location.href }),
        new Promise((resolve) => setTimeout(resolve, ANSWER_LIMIT)),
      ]);
      return answer || NO_ANSWER;
    } catch (error) {
      return NO_ANSWER;
    }
  }

  const newJob = () => `${Date.now()}-${Math.random()}`;

  // Asks again and again until the app part is done with it. Repeating the same job never does it
  // twice: the app part starts it once and then only says how it's going.
  // Null if the sheet was closed part-way.
  async function ask(message, isOpen, showProgress = () => {}) {
    const { job, candidates = [] } = message;
    let silent = 0;
    let restarts = 0;
    let last = 0;
    let lastChange = Date.now();
    for (;;) {
      const answer = await askOnce(message);
      if (!isOpen()) return null;
      if (answer.waiting) {
        const { progress = 0 } = answer;
        silent = 0;
        if (progress < last) restarts += 1;
        if (progress !== last) lastChange = Date.now();
        last = progress;
        // Each address is tried twice at most, so more starts mean that iOS keeps stopping the app part.
        if (restarts > 2 * candidates.length || Date.now() - lastChange > STUCK_LIMIT) {
          askOnce({ type: "cancel", job });
          return { code: "no-app", error: "The download kept getting cut off." };
        }
        showProgress(progress);
      } else if (answer.code !== "no-app" || (silent += 1) >= 3) {
        return answer;
      } else {
        await new Promise((resolve) => setTimeout(resolve, 500));
      }
    }
  }

  // ---- What the site already gave this page -----------------------------------------------

  // Safari is signed in where the app part isn't, so a post's details are fetched here when they
  // can be, and handed to the app part to read.

  // The post as X's own website got it (see xpage.js), as JSON text, or null.
  function postOnPage(id) {
    return new Promise((resolve) => {
      const finish = (post) => {
        document.removeEventListener("scoop-x-post", listen);
        clearTimeout(timer);
        resolve(post);
      };
      const listen = (event) => {
        try {
          const answer = JSON.parse(event.detail);
          if (answer.id === id) finish(answer.post);
        } catch (error) { /* someone else's event */ }
      };
      const timer = setTimeout(() => finish(null), 500);
      document.addEventListener("scoop-x-post", listen);
      document.dispatchEvent(new CustomEvent("scoop-x-ask", { detail: id }));
    });
  }

  // pixiv's list of a work's pages, as JSON text, or null.
  async function pagesOnPixiv(id) {
    try {
      const answer = await Promise.race([
        fetch(`${location.origin}/ajax/illust/${id}/pages`, { credentials: "include" }),
        new Promise((resolve, reject) => setTimeout(reject, 8000)),
      ]);
      return answer.ok ? await answer.text() : null;
    } catch (error) {
      return null;
    }
  }

  // Extra fields for a look-up: { post } on X, { work } on pixiv, or nothing.
  async function seenHere(link) {
    const post = link.match(/\/status\/(\d+)/)?.[1];
    if (post) {
      const found = await postOnPage(post);
      return found ? { post: found } : {};
    }
    // postLink only gives a pixiv link on pixiv itself.
    const work = link.match(/\/artworks\/(\d+)/)?.[1];
    if (work) {
      const found = await pagesOnPixiv(work);
      return found ? { work: found } : {};
    }
    return {};
  }

  // ---- Video quality ----------------------------------------------------------------------

  // The same choices as Video in Picture.swift: the best version up to the limit, or else the smallest.
  function versionIndex(versions, limit) {
    if (!limit) return 0;
    const index = versions.findIndex((version) => ScoopFinder.videoQuality(version) <= limit);
    return index < 0 ? versions.length - 1 : index;
  }

  // Where to get a picture, with the other versions after it in case it fails: smaller ones first.
  function addresses(picture) {
    if (!picture.versions) return picture.candidates;
    const index = versionIndex(picture.versions, videoLimit);
    return [...picture.versions.slice(index), ...picture.versions.slice(0, index).reverse()].map(({ url }) => url);
  }

  function megabytes(bytes) {
    const amount = bytes / 1e6;
    return amount < 1 ? `${Math.max(1, Math.round(bytes / 1e3))} KB` : `${amount < 10 ? amount.toFixed(1) : Math.round(amount)} MB`;
  }

  function minutes(seconds) {
    const whole = Math.round(seconds);
    return `${Math.floor(whole / 60)}:${String(whole % 60).padStart(2, "0")}`;
  }

  // ---- The sheet --------------------------------------------------------------------------

  const STYLE = `
    :host { all: initial; }
    * { box-sizing: border-box; margin: 0; }
    .backdrop {
      --card: #fff; --text: #111; --dim: #6b6b70; --fill: #ececf0; --accent: #0b8a86; --bad: #c8321f;
      position: fixed; inset: 0; z-index: 2147483647; display: flex; align-items: flex-end; justify-content: center;
      background: rgba(0, 0, 0, .45); font: 16px/1.35 -apple-system, system-ui, sans-serif; color: var(--text);
      -webkit-user-select: none; user-select: none; -webkit-touch-callout: none; -webkit-tap-highlight-color: transparent;
    }
    @media (prefers-color-scheme: dark) {
      .backdrop { --card: #1c1c1e; --text: #f5f5f7; --dim: #a0a0a6; --fill: #34343a; --accent: #17a39e; --bad: #ff6b57; }
    }
    .card {
      display: flex; flex-direction: column; width: 100%; max-width: 640px; max-height: 82%;
      background: var(--card); border-radius: 16px 16px 0 0; overflow: hidden;
    }
    button { font: inherit; color: inherit; background: none; border: 0; padding: 0; cursor: pointer; touch-action: manipulation; }
    button:focus-visible { outline: 3px solid var(--accent); outline-offset: -3px; }
    .top { display: flex; align-items: center; justify-content: space-between; padding: 4px 8px; }
    .top button { min-height: 44px; min-width: 88px; padding: 0 8px; color: var(--accent); }
    .top button:first-child { text-align: left; }
    .top button:last-child { text-align: right; }
    .top strong { font-weight: 600; }
    .scope { display: flex; gap: 2px; margin: 0 12px 10px; padding: 2px; border-radius: 10px; background: var(--fill); }
    .scope button { flex: 1; min-height: 40px; border-radius: 8px; font-size: 15px; }
    .scope button[aria-pressed=true] { background: var(--card); font-weight: 600; }
    .grid {
      display: grid; grid-template-columns: repeat(auto-fill, minmax(104px, 1fr)); gap: 3px;
      overflow-y: auto; overscroll-behavior: contain; -webkit-overflow-scrolling: touch;
    }
    .tile { position: relative; aspect-ratio: 1; background: var(--fill); overflow: hidden; }
    .tile img { width: 100%; height: 100%; object-fit: cover; display: block; opacity: .4; pointer-events: none; }
    .tile[aria-pressed=true] img { opacity: 1; }
    .mark {
      position: absolute; top: 6px; right: 6px; width: 24px; height: 24px; border-radius: 50%;
      display: grid; place-items: center; font-size: 14px; font-weight: 700; color: #fff;
      background: rgba(0, 0, 0, .35); border: 2px solid #fff;
    }
    .tile[aria-pressed=true] .mark { background: var(--accent); }
    .tile[data-state=failed] .mark { background: var(--bad); }
    .tile[data-state=saving] .mark { border-right-color: transparent; background: rgba(0, 0, 0, .55); animation: turn .8s linear infinite; }
    @keyframes turn { to { transform: rotate(1turn); } }
    .size {
      position: absolute; left: 5px; bottom: 5px; padding: 2px 5px; border-radius: 4px;
      font-size: 11px; font-variant-numeric: tabular-nums; color: #fff; background: rgba(0, 0, 0, .55);
    }
    .size:empty { display: none; }
    .length { position: absolute; left: 5px; top: 5px; padding: 2px 5px; border-radius: 4px; font-size: 11px; color: #fff; background: rgba(0, 0, 0, .55); }
    .quality { display: flex; align-items: center; justify-content: space-between; min-height: 44px; padding-bottom: 8px; font-size: 15px; }
    .quality[hidden] { display: none; }
    .quality select { font: inherit; color: var(--accent); background: var(--fill); border: 0; border-radius: 8px; padding: 8px 10px; max-width: 65%; }
    .bottom { padding: 12px 16px max(16px, env(safe-area-inset-bottom)); }
    .message { font-size: 14px; color: var(--dim); text-align: center; padding-bottom: 10px; }
    .message:empty { display: none; }
    .message.bad { color: var(--bad); }
    .message a { color: var(--accent); }
    .files { display: block; text-align: center; font-size: 14px; color: var(--accent); padding-top: 12px; text-decoration: none; }
    .save { width: 100%; min-height: 50px; border-radius: 12px; background: var(--accent); color: #fff; font-weight: 600; font-size: 17px; }
    .save:disabled { opacity: .5; }
  `;

  function make(tag, className, text) {
    const element = document.createElement(tag);
    if (className) element.className = className;
    if (text) element.textContent = text;
    if (tag === "button") element.type = "button";
    return element;
  }

  function plural(pictures) {
    const videos = pictures.filter((picture) => picture.versions).length;
    const kind = !videos ? "picture" : videos === pictures.length ? "video" : "item";
    return `${pictures.length} ${kind}${pictures.length === 1 ? "" : "s"}`;
  }

  // held: the picture under the finger, or null to start with the whole page.
  function openSheet(held) {
    const isOpen = () => sheet === host;
    const key = (picture) => picture.candidates[0];
    const missingFrom = (pictures) => {
      const known = new Set(pictures.flatMap((picture) => picture.candidates));
      return (picture) => !picture.candidates.some((url) => known.has(url));
    };
    const startTicked = (pictures) => new Set(pictures.filter((picture) => picture.ticked !== false).map(key));
    const post = held && ScoopFinder.postAround(held.element);
    const lists = { post: post ? ScoopFinder.picturesIn(post) : [], page: ScoopFinder.picturesIn(document) };
    const ticked = { post: startTicked(lists.post), page: startTicked(lists.page) };
    const states = new Map();     // best URL -> { state, width, height, error }
    const fileSizes = new Map();  // URL of a video's version -> bytes
    let scope = "page";
    let saving = null;            // the job being saved

    const host = make("div");
    const root = host.attachShadow({ mode: "open" });
    try {
      const style = new CSSStyleSheet();
      style.replaceSync(STYLE);
      root.adoptedStyleSheets = [style];
    } catch (error) {
      root.append(make("style", "", STYLE));
    }

    const backdrop = make("div", "backdrop");
    const card = make("div", "card");
    card.setAttribute("role", "dialog");
    card.setAttribute("aria-label", "Save pictures");
    const top = make("div", "top");
    const cancel = make("button", "", "Cancel");
    const title = make("strong");
    const all = make("button");
    top.append(cancel, title, all);
    const scopes = make("div", "scope");
    const grid = make("div", "grid");
    const bottom = make("div", "bottom");
    const message = make("div", "message");
    message.setAttribute("role", "status");
    const quality = make("label", "quality", "Video quality");
    const qualities = make("select");
    quality.append(qualities);
    const save = make("button", "save");
    // Safari's part of Scoop can only add to Photos; the app can save to Files.
    const files = make("a", "files", "Save to Files in the Scoop app");
    files.href = `scoop://open?link=${encodeURIComponent(location.href)}`;
    bottom.append(message, quality, save, files);
    card.append(top, scopes, grid, bottom);
    backdrop.append(card);
    root.append(backdrop);

    const chosen = () => lists[scope].filter((picture) => ticked[scope].has(key(picture)));
    const unsaved = () => chosen().filter((picture) => states.get(key(picture))?.state !== "saved");

    // The post is only worth offering next to the page if the page has more than the post.
    function drawScopes() {
      const isChoice = lists.post.length > 0 && lists.page.some(missingFrom(lists.post));
      scope = lists.post.length ? "post" : "page";
      scopes.style.display = isChoice ? "" : "none";
      scopes.replaceChildren(...(isChoice ? [["post", "This post"], ["page", "Whole page"]] : []).map(([name, label]) => {
        const button = make("button", "", `${label} (${lists[name].length})`);
        button.dataset.scope = name;
        button.onclick = () => {
          if (saving) return;
          scope = name;
          drawGrid();
        };
        return button;
      }));
    }

    // Offers every quality that the ticked videos come in.
    function drawQualities() {
      const videos = chosen().filter((picture) => picture.versions);
      const all = new Set(videos.flatMap((picture) => picture.versions.map(ScoopFinder.videoQuality)).filter(Boolean));
      quality.hidden = all.size < 2;
      if (quality.hidden) return;
      const offered = [...all].sort((a, b) => b - a);
      const best = offered[0];
      const limits = [null, ...offered.slice(1)];
      qualities.replaceChildren(...limits.map((limit) => {
        const bytes = videos.map(({ versions }) => fileSizes.get(versions[versionIndex(versions, limit)].url));
        const size = bytes.every(Boolean) ? ` · ${megabytes(bytes.reduce((sum, one) => sum + one, 0))}` : "";
        const option = make("option", "", `${limit ? `${limit}p` : `Best (${best}p)`}${size}`);
        option.value = limit || "";
        return option;
      }));
      const current = videoLimit && videoLimit < best ? offered.find((one) => one <= videoLimit) || offered.at(-1) : "";
      qualities.value = String(current);
      qualities.disabled = Boolean(saving);
    }

    qualities.onchange = () => {
      videoLimit = Number(qualities.value) || null;
      browser.storage.local.set({ videoQuality: videoLimit });
      // A video that was saved at another quality can be saved again at this one.
      for (const picture of [...lists.post, ...lists.page]) if (picture.versions) states.delete(key(picture));
      update();
    };

    async function findFileSizes() {
      const urls = [...lists.post, ...lists.page].flatMap((picture) => (picture.versions || []).map(({ url }) => url));
      const unknown = [...new Set(urls)].filter((url) => !fileSizes.has(url)).slice(0, 24);
      if (!unknown.length) return;
      const answer = await ask({ type: "sizes", job: newJob(), urls: unknown }, isOpen);
      for (const [url, bytes] of Object.entries(answer?.sizes || {})) fileSizes.set(url, bytes);
      if (answer && !saving) drawQualities();
    }

    // Asks the app part what's in the post, where the page itself doesn't tell (see postLink).
    async function lookUp(link) {
      say(link.includes("pixiv.net") ? "Looking for the other pages…" : "Looking for the video…");
      const seen = await seenHere(link);
      if (!isOpen()) return;
      const answer = await ask({ type: "look-up", job: newJob(), link, ...seen }, isOpen);
      if (!answer || saving) return;
      if (!answer.ok) {
        say(answer.code === "no-app" ? answer.error : "The site didn't hand out the rest of this post. " +
          "It may be private or age-restricted. You can still save what's shown here.", true);
        return;
      }
      lists.post = answer.pictures;
      lists.page = [...lists.post, ...lists.page.filter(missingFrom(lists.post))];
      ticked.post = startTicked(lists.post);
      ticked.page = startTicked(lists.page);
      say(answer.note || "");
      drawScopes();
      drawGrid();
      findFileSizes();
    }

    function drawGrid() {
      grid.replaceChildren(...lists[scope].map((picture, index) => {
        const tile = make("button", "tile");
        const kind = picture.versions ? "Video" : "Picture";
        tile.setAttribute("aria-label", picture.alt || `${kind} ${index + 1}`);
        if (picture.thumb) {
          const image = make("img");
          image.src = picture.thumb;
          image.alt = "";
          tile.append(image);
        }
        tile.append(make("span", "mark"), make("span", "size"));
        if (picture.versions) {
          tile.append(make("span", "length", picture.seconds ? `▶︎ ${minutes(picture.seconds)}` : "▶︎"));
        }
        tile.onclick = () => {
          if (saving) return;
          const set = ticked[scope];
          if (!set.delete(key(picture))) set.add(key(picture));
          update();
        };
        return tile;
      }));
      grid.scrollTop = 0;
      update();
    }

    function update() {
      const pictures = lists[scope];
      pictures.forEach((picture, index) => {
        const tile = grid.children[index];
        const version = picture.versions?.[versionIndex(picture.versions, videoLimit)];
        const { state = "", width = version?.width, height = version?.height } = states.get(key(picture)) || {};
        const isTicked = ticked[scope].has(key(picture));
        tile.setAttribute("aria-pressed", isTicked);
        tile.dataset.state = state;
        tile.querySelector(".mark").textContent =
          state === "saving" ? "" : state === "failed" ? "!" : isTicked ? "✓" : "";
        tile.querySelector(".size").textContent = width && height ? `${width} × ${height}` : "";
      });
      drawQualities();
      for (const button of scopes.children) {
        button.setAttribute("aria-pressed", button.dataset.scope === scope);
      }
      title.textContent = pictures.length ? plural(pictures) : "Scoop";
      all.textContent = ticked[scope].size === pictures.length ? "Select None" : "Select All";
      all.style.visibility = pictures.length > 1 ? "visible" : "hidden";
      if (!saving) {
        const count = unsaved().length;
        save.textContent = count ? `Save ${count} to Photos` : "Save";
        save.disabled = count === 0;
      }
    }

    function say(text, isBad = false) {
      message.className = isBad ? "message bad" : "message";
      message.replaceChildren(text);
    }

    function offerApp(link, label) {
      const anchor = make("a", "", label);
      anchor.href = link;
      message.append(" ", anchor);
    }

    all.onclick = () => {
      if (saving) return;
      const pictures = lists[scope];
      const selectAll = ticked[scope].size !== pictures.length;
      ticked[scope] = new Set(selectAll ? pictures.map(key) : []);
      update();
    };

    save.onclick = async () => {
      const queue = unsaved();
      if (saving || !queue.length) return;
      save.disabled = true;
      say("");
      let saved = 0;
      let problem = null;

      for (const [index, picture] of queue.entries()) {
        saving = newJob();
        const label = `Saving ${index + 1} of ${queue.length}`;
        save.textContent = `${label}…`;
        states.set(key(picture), { state: "saving" });
        update();

        const isVideo = Boolean(picture.versions);
        const answer = await ask({ type: "save", job: saving, candidates: addresses(picture), isVideo }, isOpen, (progress) => {
          if (isVideo && progress > 0) save.textContent = `${label} · ${Math.floor(progress * 100)}%`;
        });
        if (!answer) return;
        if (answer.ok) {
          saved += 1;
          states.set(key(picture), { state: "saved", width: answer.width, height: answer.height });
        } else {
          problem = answer;
          states.set(key(picture), { state: "failed" });
          // These would fail the same way for every other picture.
          if (problem.code === "photos" || problem.code === "no-app") break;
        }
      }

      saving = null;
      update();
      if (!problem) {
        say(`Saved ${plural(queue)} to Photos.`);
        save.textContent = "Saved";
        save.disabled = true;
        setTimeout(close, 1400);
      } else if (problem.code === "photos") {
        say("Scoop can't add to Photos yet.", true);
        offerApp("scoop://photos", "Open Scoop to allow it");
      } else if (problem.code === "no-app") {
        say(problem.error, true);
        offerApp(`scoop://open?link=${encodeURIComponent(location.href)}`, "Open this page in Scoop");
      } else {
        say(`Saved ${saved} of ${queue.length}. ${problem.error || ""}`, true);
      }
    };

    function close() {
      if (saving) askOnce({ type: "cancel", job: saving });
      host.remove();
      sheet = null;
    }

    cancel.onclick = close;
    backdrop.addEventListener("click", (event) => {
      if (event.target === backdrop && !saving) close();
    });
    // The page underneath must not react to taps meant for the sheet.
    for (const type of ["click", "touchstart", "touchend", "pointerdown", "pointerup", "mousedown", "mouseup", "keydown"]) {
      host.addEventListener(type, (event) => event.stopPropagation());
    }

    sheet = host;
    document.documentElement.append(host);
    drawScopes();
    drawGrid();
    const leftOut = ScoopFinder.videosLeftOut(scope === "post" ? post : document);
    if (leftOut) {
      say(`${leftOut === 1 ? "A video here" : `${leftOut} videos here`} can't be saved: ` +
        "the site doesn't offer a file that iPhones can keep.");
    } else if (!lists[scope].length) {
      say("Nothing to save was found on this page.");
    }
    const link = held && ScoopFinder.postLink(held.element);
    if (link) files.href = `scoop://open?link=${encodeURIComponent(link)}`;
    // On X, only a post with a video needs it.
    if (link && (link.includes("pixiv.net") || ScoopFinder.hasVideo(post || document))) lookUp(link);
    findFileSizes();
  }
})();
