// Hold a picture -> a sheet with every picture in the post (or page) -> one Save button.
// Finding the pictures is collect.js's job; downloading and adding to Photos is done by
// SafariWebExtensionHandler.swift, one picture per message so the sheet can show progress.

(() => {
  "use strict";

  if (window.scoopIsLoaded) return;
  window.scoopIsLoaded = true;

  const HOLD_MS = 450;    // Safari's own menu would appear at about 500
  const MOVE_LIMIT = 10;  // px; further than this is a scroll, not a hold
  const ANSWER_LIMIT = 90_000;  // ms for one picture; a big original on a slow connection needs a while
  const site = location.hostname.replace(/^www\./, "");

  let holdIsOn = false;
  let hold = null;   // { x, y, timer, fired } while a finger is down on a picture
  let sheet = null;

  // ---- On/off for this site ---------------------------------------------------------------

  async function readSetting() {
    let offSites = [];
    try {
      offSites = (await browser.storage.local.get("offSites")).offSites || [];
    } catch (error) { /* keep the default, on */ }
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
    if (root.tagName === "IMG") nearScreen.observe(root);
    else root.querySelectorAll?.("img").forEach((image) => nearScreen.observe(image));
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

  // The toolbar button's "Show pictures on this page".
  browser.runtime.onMessage.addListener((message) => {
    if (message?.type === "show-page" && !sheet) openSheet(null);
  });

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
    .bottom { padding: 12px 16px max(16px, env(safe-area-inset-bottom)); }
    .message { font-size: 14px; color: var(--dim); text-align: center; padding-bottom: 10px; }
    .message:empty { display: none; }
    .message.bad { color: var(--bad); }
    .message a { color: var(--accent); }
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

  const plural = (count) => `${count} picture${count === 1 ? "" : "s"}`;

  // held: the picture under the finger, or null to start with the whole page.
  function openSheet(held) {
    const post = held && ScoopFinder.postAround(held.element);
    const lists = { post: post ? ScoopFinder.picturesIn(post) : [], page: ScoopFinder.picturesIn(document) };
    // Keep the choice only when it is one: the post must be smaller than the page.
    const hasPost = lists.post.length > 0 && lists.post.length < lists.page.length;
    const ticked = {
      post: new Set(lists.post.map((picture) => picture.candidates[0])),
      page: new Set(lists.page.map((picture) => picture.candidates[0])),
    };
    const states = new Map();  // best URL -> { state, width, height, error }
    let scope = hasPost ? "post" : "page";
    let saving = false;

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
    const save = make("button", "save");
    bottom.append(message, save);
    card.append(top, ...(hasPost ? [scopes] : []), grid, bottom);
    backdrop.append(card);
    root.append(backdrop);

    const key = (picture) => picture.candidates[0];
    const chosen = () => lists[scope].filter((picture) => ticked[scope].has(key(picture)));
    const unsaved = () => chosen().filter((picture) => states.get(key(picture))?.state !== "saved");

    if (hasPost) {
      for (const [name, label] of [["post", "This post"], ["page", "Whole page"]]) {
        const button = make("button", "", `${label} (${lists[name].length})`);
        button.dataset.scope = name;
        button.onclick = () => {
          if (saving) return;
          scope = name;
          drawGrid();
        };
        scopes.append(button);
      }
    }

    function drawGrid() {
      grid.replaceChildren(...lists[scope].map((picture, index) => {
        const tile = make("button", "tile");
        tile.setAttribute("aria-label", picture.alt || `Picture ${index + 1}`);
        const image = make("img");
        image.src = picture.thumb;
        image.alt = "";
        tile.append(image, make("span", "mark"), make("span", "size"));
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
        const { state = "", width, height } = states.get(key(picture)) || {};
        const isTicked = ticked[scope].has(key(picture));
        tile.setAttribute("aria-pressed", isTicked);
        tile.dataset.state = state;
        tile.querySelector(".mark").textContent =
          state === "saving" ? "" : state === "failed" ? "!" : isTicked ? "✓" : "";
        tile.querySelector(".size").textContent = width ? `${width} × ${height}` : "";
      });
      for (const button of scopes.children) {
        button.setAttribute("aria-pressed", button.dataset.scope === scope);
      }
      title.textContent = plural(pictures.length);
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
      saving = true;
      save.disabled = true;
      say("");
      let saved = 0;
      let problem = null;

      for (const [index, picture] of queue.entries()) {
        if (!sheet) return;  // closed part-way
        save.textContent = `Saving ${index + 1} of ${queue.length}…`;
        states.set(key(picture), { state: "saving" });
        update();

        let answer;
        try {
          // Safari can drop the answer, which would leave this waiting for good.
          answer = await Promise.race([
            browser.runtime.sendMessage({
              type: "save", candidates: picture.candidates, page: location.href,
            }),
            new Promise((resolve) => setTimeout(resolve, ANSWER_LIMIT)),
          ]);
        } catch (error) {
          answer = { code: "no-app", error: "Scoop's app part didn't answer." };
        }
        if (answer?.ok) {
          saved += 1;
          states.set(key(picture), { state: "saved", width: answer.width, height: answer.height });
        } else {
          problem = answer || { code: "no-app", error: "Scoop's app part didn't answer." };
          states.set(key(picture), { state: "failed" });
          // These would fail the same way for every other picture.
          if (problem.code === "photos" || problem.code === "no-app") break;
        }
      }

      saving = false;
      update();
      if (!problem) {
        say(`Saved ${plural(saved)} to Photos.`);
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
    if (lists.page.length || lists.post.length) {
      drawGrid();
    } else {
      update();
      say("No pictures were found on this page.");
    }
  }
})();
