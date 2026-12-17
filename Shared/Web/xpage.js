// Keeps the posts that X's own website receives, so that Scoop can find a post's pictures and
// videos as X shows them to whoever is signed in there, posts marked sensitive included.
// It runs inside X's page, not in an extension's separate world: in Safari (see manifest.json)
// and in the web view nobody sees in XPage.swift.
//
//   window.scoopXPage.get(id)      the post as X sent it, as JSON text, or null
//   window.scoopXPage.take(name)   the posts by @name with pictures or videos that arrived since the
//                                  last time, newest first, as JSON text: for reading a whole profile
//   window.scoopXPage.count()      how many posts it holds, of anyone's
//
// In Safari, content.js asks with a "scoop-x-ask" event on document, whose detail is the post's ID.
// The answer is a "scoop-x-post" event whose detail is { id, post } as JSON text.

(() => {
  "use strict";

  if (window.scoopXPage) return;

  const LIMIT = 300;        // posts kept; a long scroll down a timeline brings thousands
  const posts = new Map();  // ID -> the post as X sent it

  // A post can bring an empty "media_entities2" and have its pictures in "legacy".
  const mediaOf = (post) =>
    [post.media_entities2, post.legacy?.extended_entities?.media].find((list) => Array.isArray(list) && list.length) || [];
  const mediaCount = (post) => mediaOf(post).length;
  // The Media tab's grid sends a video's length but not its files: another answer brings them.
  const lacksVideo = (post) => mediaOf(post).some((media) => media?.video_info && !media.video_info.variants?.length);
  // How much of a post X sent: the same post can come whole, or cut down (as in the Media tab's grid).
  const fullness = (post) => mediaCount(post) * 1000 + (lacksVideo(post) ? 0 : 500) + Object.keys(post).length;
  const taken = new Set();  // IDs already handed on by take()
  const cameAt = new Map();  // ID -> when it first came, for posts still waiting for a video's files
  const WAIT = 4000;  // how long take() holds such a post back before handing on what it has

  function authorOf(post) {
    const user = post.core?.user_results?.result;
    return user?.core?.screen_name ?? user?.legacy?.screen_name ?? "";
  }

  // Posts' IDs grow with time, but are too large for numbers.
  const newerFirst = (a, b) => b.rest_id.length - a.rest_id.length || (b.rest_id > a.rest_id ? 1 : -1);

  function keep(id, post) {
    const known = posts.get(id);
    // The same post can come several times, sometimes cut short. Keep the fullest.
    if (known?.__typename === "Tweet" && (post.__typename !== "Tweet" || fullness(known) >= fullness(post))) return;
    posts.delete(id);
    posts.set(id, post);
    if (!cameAt.has(id)) cameAt.set(id, Date.now());
    if (posts.size > LIMIT) {
      const oldest = posts.keys().next().value;
      posts.delete(oldest);
      cameAt.delete(oldest);
    }
  }

  // A post's number: its "rest_id", or else from its "id", which is "Tweet:123" in base64. The
  // Media tab's grid leaves out both, and only its place in the timeline ("…-tweet-123") says.
  function idOf(post, place) {
    if (typeof post.rest_id === "string") return post.rest_id;
    if (typeof post.id === "string") {
      try {
        const found = /^Tweet:(\d+)$/.exec(atob(post.id));
        if (found) return found[1];
      } catch (error) { /* not base64 */ }
    }
    return place;
  }

  // Posts can sit anywhere in X's answers. Each has a type, and usually an ID ("rest_id").
  // `place` is the number in the timeline entry above, for the first post inside it.
  function look(value, depth = 0, place = null) {
    if (!value || typeof value !== "object" || depth > 80) return;
    if (Array.isArray(value)) {
      for (const item of value) look(item, depth + 1, place);
      return;
    }
    const entry = typeof value.entryId === "string" && /(?:^|-)tweet-(\d+)$/.exec(value.entryId);
    if (entry) place = entry[1];
    const type = value.__typename;
    if (type === "Tweet") {
      const id = idOf(value, place);
      if (id) keep(id, value.rest_id === id ? value : { ...value, rest_id: id });
      place = null;  // what's inside, such as a quoted post, isn't this entry's post
    }
    // A post with a notice on it, such as one marked sensitive, comes wrapped, sometimes without its type.
    if (type === "TweetWithVisibilityResults" && value.tweet && typeof value.tweet === "object") {
      const id = idOf(value.tweet, place);
      if (id) keep(id, { __typename: "Tweet", ...value.tweet, rest_id: id });
      place = null;
    }
    // A post that X won't show has no ID of its own: the wrapper around it has.
    if (typeof value.rest_id === "string" && /^Tweet(Tombstone|Unavailable)$/.test(value.result?.__typename || "")) {
      keep(value.rest_id, value.result);
    }
    for (const key in value) look(value[key], depth + 1, place);
  }

  function read(text) {
    // Every kind of post says "Tweet" somewhere; the Media tab's grid doesn't say "rest_id".
    if (typeof text !== "string" || !text.includes("Tweet")) return;
    try {
      look(JSON.parse(text));
    } catch (error) { /* not JSON */ }
  }

  const isAnswer = (address) => /\/graphql\//.test(address);

  // ---- Answers that X's website asks for while it runs ------------------------------------

  const originalFetch = window.fetch;
  if (originalFetch) {
    window.fetch = function (...args) {
      const answer = originalFetch.apply(this, args);
      try {
        const address = String(args[0] instanceof Request ? args[0].url : args[0]);
        // A copy, taken before X reads the answer itself.
        if (isAnswer(address)) answer.then((response) => response.clone().text()).then(read, () => {});
      } catch (error) { /* leave X's request alone */ }
      return answer;
    };
  }

  const originalOpen = XMLHttpRequest.prototype.open;
  XMLHttpRequest.prototype.open = function (method, address, ...rest) {
    try {
      if (isAnswer(String(address))) {
        this.addEventListener("load", () => {
          try {
            if (this.responseType === "json") look(this.response);
            else if (!this.responseType || this.responseType === "text") read(this.responseText);
          } catch (error) { /* not readable */ }
        });
      }
    } catch (error) { /* leave X's request alone */ }
    return originalOpen.call(this, method, address, ...rest);
  };

  // ---- Answers that come inside the page --------------------------------------------------

  // X's server builds the first page with the answers already in it, as text in quotes
  // ("{\"data\":…}") in scripts that delete themselves once they've run. So scripts are caught as
  // they arrive, and read once the whole page is in.
  const QUOTED_OBJECT = /"(\{\\"(?:[^"\\]|\\.)*)"/g;

  function readScript(script) {
    const source = script.textContent;
    if (!source || !source.includes("Tweet")) return;
    for (const [, inner] of source.matchAll(QUOTED_OBJECT)) {
      try {
        // Script quotes allow two ways of writing a character that JSON doesn't.
        read(JSON.parse(`"${inner.replace(/\\x([0-9a-fA-F]{2})/g, "\\u00$1").replace(/\\'/g, "'")}"`));
      } catch (error) { /* not a quoted object after all */ }
    }
  }

  const arrived = [];
  function note(changes) {
    for (const change of changes) {
      for (const node of change.addedNodes) if (node.nodeName === "SCRIPT" && !node.src) arrived.push(node);
    }
  }

  function readArrived() {
    for (const script of arrived.splice(0)) readScript(script);
  }

  const scripts = new MutationObserver((changes) => {
    note(changes);
    if (document.readyState !== "loading") readArrived();
  });
  if (document.readyState === "loading") {
    scripts.observe(document, { childList: true, subtree: true });
    document.addEventListener("DOMContentLoaded", () => {
      note(scripts.takeRecords());
      scripts.disconnect();
      readArrived();
    });
  }
  document.querySelectorAll("script:not([src])").forEach(readScript);

  // ---- Answering ------------------------------------------------------------------------------

  window.scoopXPage = {
    get(id) {
      const post = posts.get(String(id));
      return post ? JSON.stringify(post) : null;
    },
    take(name) {
      const wanted = String(name).toLowerCase();
      const now = Date.now();
      const fresh = [...posts.values()].filter((post) =>
        post.__typename === "Tweet" && !taken.has(post.rest_id) && mediaCount(post) > 0 &&
        authorOf(post).toLowerCase() === wanted &&
        (!lacksVideo(post) || now - (cameAt.get(post.rest_id) ?? 0) >= WAIT));
      for (const post of fresh) taken.add(post.rest_id);
      return JSON.stringify(fresh.sort(newerFirst));
    },
    count() {
      return posts.size;
    },
  };

  document.addEventListener("scoop-x-ask", (event) => {
    const id = String(event.detail || "");
    const detail = JSON.stringify({ id, post: window.scoopXPage.get(id) });
    document.dispatchEvent(new CustomEvent("scoop-x-post", { detail }));
  });
})();
