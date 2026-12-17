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

  const mediaCount = (post) => (post.media_entities2 || post.legacy?.extended_entities?.media || []).length;
  const taken = new Set();  // IDs already handed on by take()

  function authorOf(post) {
    const user = post.core?.user_results?.result;
    return user?.core?.screen_name ?? user?.legacy?.screen_name ?? "";
  }

  // Posts' IDs grow with time, but are too large for numbers.
  const newerFirst = (a, b) => b.rest_id.length - a.rest_id.length || (b.rest_id > a.rest_id ? 1 : -1);

  function keep(id, post) {
    const known = posts.get(id);
    // The same post can come several times, sometimes cut short. Keep the fullest.
    if (known?.__typename === "Tweet" && (post.__typename !== "Tweet" || mediaCount(known) >= mediaCount(post))) return;
    posts.delete(id);
    posts.set(id, post);
    if (posts.size > LIMIT) posts.delete(posts.keys().next().value);
  }

  // Posts can sit anywhere in X's answers. Each has an ID ("rest_id") and a type.
  function look(value, depth = 0) {
    if (!value || typeof value !== "object" || depth > 80) return;
    if (Array.isArray(value)) {
      for (const item of value) look(item, depth + 1);
      return;
    }
    const type = value.__typename;
    if (type === "Tweet" && typeof value.rest_id === "string") keep(value.rest_id, value);
    // A post with a notice on it, such as one marked sensitive, comes wrapped, sometimes without its type.
    if (type === "TweetWithVisibilityResults" && typeof value.tweet?.rest_id === "string") {
      keep(value.tweet.rest_id, { __typename: "Tweet", ...value.tweet });
    }
    // A post that X won't show has no ID of its own: the wrapper around it has.
    if (typeof value.rest_id === "string" && /^Tweet(Tombstone|Unavailable)$/.test(value.result?.__typename || "")) {
      keep(value.rest_id, value.result);
    }
    for (const key in value) look(value[key], depth + 1);
  }

  function read(text) {
    if (typeof text !== "string" || !text.includes("rest_id")) return;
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
    if (!source || !source.includes("rest_id")) return;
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
      const fresh = [...posts.values()].filter((post) =>
        post.__typename === "Tweet" && !taken.has(post.rest_id) && mediaCount(post) > 0 &&
        authorOf(post).toLowerCase() === wanted);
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
