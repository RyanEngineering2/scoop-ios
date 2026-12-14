// Finds every picture and video on a web page and works out the largest version of each one.
//
// Used in three places, so the rules live only here:
//   1. the share button, when you share a page from Safari (ExtensionPreprocessingJS at the end),
//   2. the Safari extension (content.js),
//   3. PageScanner.swift, which loads a shared link in a hidden web view.
//
// Each picture comes back as:
//   { candidates: [best URL, next best, ...], thumb: URL already on the page, alt: text }
// Whoever downloads it tries the candidates in order, so a wrong guess at a bigger
// version falls back to the one the page was showing.
//
// A video also has:
//   { versions: [{ url, width, height }, best first], seconds }
// and it has no thumb if the page has none. "Pictures" below means videos too.

var ScoopFinder = (function () {
  "use strict";

  const MIN_SHOWN = 100;    // smaller than this on screen is an icon or avatar...
  const MIN_NATURAL = 200;  // ...unless the file itself is bigger than this
  const MAX_CANDIDATES = 8;
  const IMAGE_FILE = /\.(jpe?g|png|webp|gif|heic|avif|bmp|tiff?)$/i;
  const LAZY_ATTRIBUTES = [
    "data-original", "data-full", "data-full-src", "data-zoom-image", "data-large-file",
    "data-orig-file", "data-large-src", "data-hi-res-src", "data-src", "data-lazy-src",
  ];
  const POST = [
    "article", "[role='article']", "shreddit-post", "[data-testid='tweet']",
    "[data-testid^='feedItem-']", "[data-testid^='postThreadItem-']", "[role='dialog']", "dialog",
  ].join(",");

  // ---- URLs -------------------------------------------------------------------------------

  function parse(url) {
    try {
      const parsed = new URL(url, document.baseURI);
      return /^https?:$/.test(parsed.protocol) ? parsed : null;
    } catch (error) {
      return null;
    }
  }

  // Things that are never "a picture in the post": avatars, emoji, video stills, vector icons.
  function isDecoration(url) {
    const { hostname: host, pathname: path } = url;
    if (host === "pbs.twimg.com") return !path.startsWith("/media/");
    if (/(^|\.)twimg\.com$/.test(host)) return true;
    if (host === "cdn.bsky.app") return !/^\/img\/feed_/.test(path);
    if (host === "styles.redditmedia.com" || host === "www.redditstatic.com") return true;
    return /\.svg$/i.test(path);
  }

  // Larger versions of a picture on sites whose addresses follow a known pattern, best first.
  function upgrade(url) {
    const { hostname: host, pathname: path } = url;
    let match;

    // X / Twitter: ?name=small|medium|large|4096x4096|orig, or the older "ID.jpg:small".
    if (host === "pbs.twimg.com" && (match = path.match(/^\/media\/([\w-]+)(?:\.(\w+))?/))) {
      const format = url.searchParams.get("format") || match[2] || "jpg";
      // WebP is only made for the smaller sizes; the upload itself is a JPEG or PNG.
      const formats = format === "webp" ? ["jpg", "png", "webp"] : [format];
      const base = `https://pbs.twimg.com/media/${match[1]}`;
      return [
        ...formats.map((f) => `${base}?format=${f}&name=orig`),
        ...formats.map((f) => `${base}?format=${f}&name=4096x4096`),
        `${base}?format=${formats[0]}&name=large`,
      ];
    }

    if (host === "cdn.bsky.app") {
      return [url.href.replace(/\/img\/feed_\w+\//, "/img/feed_fullsize/")];
    }

    // pixiv: [/c/540x540_70]/img-master/img/<date>/123_p0_master1200.jpg -> /img-original/img/<date>/123_p0.jpg
    if (host === "i.pximg.net" &&
        (match = path.match(/\/(?:img-master|custom-thumb)(\/img\/.+_p\d+)_(?:master|square|custom)1200\.jpg$/))) {
      // Previews are always JPEGs; only trying tells what the upload was.
      return [
        ...["jpg", "png", "gif"].map((f) => `https://i.pximg.net/img-original${match[1]}.${f}`),
        `https://i.pximg.net/img-master${match[1]}_master1200.jpg`,
      ];
    }

    // Reddit: preview.redd.it/some-title-v0-abc123.jpg?width=640&... -> i.redd.it/abc123.jpg
    if (host === "preview.redd.it") {
      return [`https://i.redd.it/${path.split("/").pop().split("-").pop()}`];
    }

    if (host === "i.pinimg.com" && (match = path.match(/^\/\w+\/(.+)$/))) {
      return [`https://i.pinimg.com/originals/${match[1]}`, `https://i.pinimg.com/736x/${match[1]}`];
    }

    // Imgur thumbnails are the 7-character ID plus a size letter.
    if (host === "i.imgur.com" && (match = path.match(/^\/(\w{7})[sbtmlhgr](\.\w+)$/))) {
      return [`https://i.imgur.com/${match[1]}${match[2]}`];
    }

    if (/^(upload|thumb)\.wikimedia\.org$/.test(host) &&
        (match = path.match(/^(\/.+)\/thumb(\/\w\/\w\w\/[^/]+)\/[^/]+$/)) && !/\.svg$/i.test(match[2])) {
      return [`https://upload.wikimedia.org${match[1]}${match[2]}`];
    }

    if (/(^|\.)googleusercontent\.com$/.test(host) && /=[\w-]+$/.test(url.href)) {
      return [url.href.replace(/=[\w-]+$/, "=s0")];
    }

    // WordPress: photo-1024x768.jpg is a resized copy of photo.jpg; its image CDN resizes by query.
    if (/^i\d\.wp\.com$/.test(host) || /\.files\.wordpress\.com$/.test(host)) {
      return url.search ? [url.origin + path] : [];
    }
    if (path.includes("/wp-content/uploads/") && /-\d+x\d+\.\w+$/.test(path)) {
      return [url.origin + path.replace(/-\d+x\d+(\.\w+)$/, "$1")];
    }
    return [];
  }

  // [{ url, width }] from a srcset. "2x" entries are turned into a width using the shown size.
  function parseSrcset(srcset, shownWidth) {
    const entries = [];
    for (const match of (srcset || "").matchAll(/(\S*[^,\s])(?:\s+([\d.]+)([wx]))?/g)) {
      const amount = parseFloat(match[2] || "1");
      entries.push({ url: match[1], width: match[3] === "w" ? amount : amount * (shownWidth || 1) });
    }
    return entries;
  }

  // ---- Picture elements -------------------------------------------------------------------

  function backgroundURL(element) {
    const match = (element.style?.backgroundImage || "").match(/url\((['"]?)(.+?)\1\)/);
    return match ? match[2] : null;
  }

  function isPictureElement(element) {
    return element.tagName === "IMG" || element.tagName === "VIDEO" || Boolean(backgroundURL(element));
  }

  function isBigEnough(element) {
    const rect = element.getBoundingClientRect();
    if (rect.width >= MIN_SHOWN && rect.height >= MIN_SHOWN) return true;
    // Laid out, but small: an icon or avatar, however large its file is.
    if (rect.width > 0 && rect.height > 0) return false;
    return element.naturalWidth >= MIN_NATURAL && element.naturalHeight >= MIN_NATURAL;
  }

  function describe(element) {
    if (element.tagName === "VIDEO") return describeVideo(element);
    const found = [];
    const add = (url) => {
      const parsed = url && parse(url);
      if (parsed) found.push(parsed);
    };

    const isImage = element.tagName === "IMG";
    const shown = isImage ? element.currentSrc || element.src : backgroundURL(element);

    const shownURL = shown && parse(shown);
    if (shownURL && isDecoration(shownURL)) return null;

    // A thumbnail that links straight to an image file: the file is the full-size one.
    const link = element.closest("a[href]");
    const linked = link && parse(link.href);
    // (Wikipedia's /wiki/File:Name.jpg only looks like one; it's a page about the picture.)
    if (linked && IMAGE_FILE.test(linked.pathname) && !linked.pathname.includes("/File:")) add(linked.href);

    if (isImage) {
      const width = element.getBoundingClientRect().width;
      const sources = parseSrcset(element.getAttribute("srcset"), width);
      const picture = element.closest("picture");
      for (const source of picture ? picture.querySelectorAll("source[srcset]") : []) {
        sources.push(...parseSrcset(source.getAttribute("srcset"), width));
      }
      sources.sort((a, b) => b.width - a.width);
      sources.slice(0, 2).forEach((source) => add(source.url));
      LAZY_ATTRIBUTES.forEach((name) => add(element.getAttribute(name)));
    }
    add(shown);

    const real = found.filter((url) => !isDecoration(url));
    if (!real.length) return null;

    const candidates = [...new Set([...real.flatMap(upgrade), ...real.map((url) => url.href)])];
    return {
      candidates: candidates.slice(0, MAX_CANDIDATES),
      thumb: shownURL ? shownURL.href : candidates[candidates.length - 1],
      alt: (element.alt || element.getAttribute("aria-label") || "").trim().slice(0, 200),
    };
  }

  // ---- Video elements ---------------------------------------------------------------------

  // "1280x720" or "720p" in an address, or just "720" in what a page says about a file.
  function videoSize(address, about) {
    const sides = `${about} ${address}`.match(/(?:^|\D)(\d{3,4})\s?[x×]\s?(\d{3,4})(?!\d)/i);
    if (sides) return { width: Number(sides[1]), height: Number(sides[2]) };
    const lines = "2160|1440|1080|720|576|540|480|360|240|144";
    const named = about.match(new RegExp(`(?:^|\\D)(${lines})(?!\\d)`)) ||
      address.match(new RegExp(`(?:^|\\D)(${lines})p(?![a-z0-9])`, "i"));
    return named ? { height: Number(named[1]) } : {};
  }

  const videoQuality = ({ width, height }) => (width && height ? Math.min(width, height) : height || 0);

  // Null if the page has no file of it that an iPhone can save. Many sites stream a video in
  // small pieces instead, and WebM isn't something Photos takes.
  function describeVideo(video) {
    const versions = [];
    const add = (address, { type = "", about = "" } = {}) => {
      const url = address && parse(address);
      if (!url || /mpegurl|dash|webm|ogg/i.test(type) || /\.(m3u8|mpd|webm|ogv|ogg)$/i.test(url.pathname)) return;
      if (versions.some((version) => version.url === url.href)) return;
      const isPlaying = url.href === video.currentSrc && video.videoWidth > 0;
      versions.push({
        url: url.href,
        ...(isPlaying ? { width: video.videoWidth, height: video.videoHeight } : videoSize(url.pathname, about)),
      });
    };

    add(video.currentSrc);
    add(video.getAttribute("src"));
    for (const source of video.querySelectorAll("source")) {
      const about = ["size", "res", "label", "title", "data-res", "data-quality", "data-height"]
        .map((name) => source.getAttribute(name) || "").join(" ");
      add(source.getAttribute("src") || source.getAttribute("data-src"), { type: source.type, about });
    }
    ["data-src", "data-video-src", "data-mp4", "data-hd-src"].forEach((name) => add(video.getAttribute(name)));

    // What the page tells link previews, if there's only one video it can be about.
    if (!versions.length && document.querySelectorAll("video").length === 1) {
      for (const name of ["og:video:secure_url", "og:video:url", "og:video", "twitter:player:stream"]) {
        const address = document.querySelector(`meta[property="${name}"], meta[name="${name}"]`)?.content;
        if (/\.(mp4|m4v|mov)(\?|$)/i.test(address || "")) add(address);
      }
    }
    if (!versions.length) return null;

    versions.sort((a, b) => videoQuality(b) - videoQuality(a));
    const result = {
      candidates: versions.map((version) => version.url),
      versions,
      alt: (video.getAttribute("aria-label") || video.title || "").trim().slice(0, 200),
    };
    const poster = video.poster && parse(video.poster);
    if (poster) result.thumb = poster.href;
    if (Number.isFinite(video.duration)) result.seconds = video.duration;
    return result;
  }

  // How many videos there are that can't be saved.
  function videosLeftOut(root) {
    let count = 0;
    for (const element of pictureElements(root)) {
      if (element.tagName === "VIDEO" && isBigEnough(element) && !describeVideo(element)) count += 1;
    }
    return count;
  }

  // ---- Looking around the page ------------------------------------------------------------

  // Every element under root, including inside open shadow roots (Reddit, among others).
  function* pictureElements(root) {
    if (root.shadowRoot) yield* pictureElements(root.shadowRoot);
    for (const element of root.querySelectorAll("*")) {
      if (isPictureElement(element)) yield element;
      if (element.shadowRoot) yield* pictureElements(element.shadowRoot);
    }
  }

  function picturesIn(root) {
    const pictures = [];
    const seen = new Set();
    for (const element of pictureElements(root)) {
      if (!isBigEnough(element)) continue;
      const picture = describe(element);
      if (!picture || seen.has(picture.candidates[0])) continue;
      seen.add(picture.candidates[0]);
      pictures.push(picture);
    }
    return pictures;
  }

  function parentOf(element) {
    return element.parentElement || element.getRootNode().host || null;
  }

  // The post, article or pop-up the element sits in, or null.
  function postAround(element) {
    for (let node = element; node; node = node.getRootNode().host || null) {
      const post = node.closest(POST);
      if (post) return post;
    }
    return null;
  }

  function topElementAt(x, y) {
    let element = document.elementFromPoint(x, y);
    while (element && element.shadowRoot) {
      const inner = element.shadowRoot.elementFromPoint(x, y);
      if (!inner || inner === element) break;
      element = inner;
    }
    return element;
  }

  // A link to the post an element is in, on the sites where Scoop can look posts up from their
  // link (see XPost.swift and PixivWork.swift), or null. X's page doesn't say where a video's
  // file is, and pixiv's only has the first page of a work until you open the rest.
  function postLink(element) {
    const host = location.hostname.replace(/^(www|mobile|touch)\./, "");
    if (host === "x.com" || host === "twitter.com") {
      const post = postAround(element);
      const id = (address) => address.match(/\/status\/(\d+)/)?.[1];
      const counts = new Map();
      for (const link of post ? post.querySelectorAll("a[href*='/status/']") : []) {
        const found = id(link.getAttribute("href"));
        if (found) counts.set(found, (counts.get(found) || 0) + 1);
      }
      // A post links to itself more often than to one that it quotes.
      const best = [...counts].sort((a, b) => b[1] - a[1])[0]?.[0] || id(location.pathname);
      return best ? `https://x.com/i/status/${best}` : null;
    }
    if (host === "pixiv.net") {
      const work = location.pathname.match(/\/artworks\/(\d+)/)?.[1];
      const isFromWork = work && describe(element)?.candidates.some((url) => url.includes(`/${work}`));
      return isFromWork ? `https://www.pixiv.net/artworks/${work}` : null;
    }
    return null;
  }

  // X only puts the video itself on the page once it's about to play. Until then there's a still.
  function isVideo(element) {
    return element.tagName === "VIDEO" || /twimg\.com\/\w*video_thumb\//.test(element.currentSrc || element.src || "");
  }

  function hasVideo(root) {
    for (const element of pictureElements(root)) if (isVideo(element)) return true;
    return false;
  }

  // The picture under a finger, as { element, picture }, or null. (A video that can't be saved
  // comes without its picture, so that the sheet can say so.) Sites often put a see-through
  // layer over a picture, so nearby parents are searched too, as long as they're about the
  // picture's own size; that keeps a menu on top of a picture from counting as the picture.
  function pictureAt(x, y) {
    const top = topElementAt(x, y);
    if (!top || top.closest("input, textarea, select, [contenteditable='true']")) return null;
    // Leave the bar with the video's own controls alone.
    if (top.tagName === "VIDEO" && top.controls && y > top.getBoundingClientRect().bottom - 60) return null;

    let node = top;
    for (let level = 0; node && level < 10; level += 1, node = parentOf(node)) {
      const around = node.getBoundingClientRect();
      const inside = level === 0 && isPictureElement(node) ? [node] : [];
      for (const element of [...inside, ...pictureElements(node)]) {
        const rect = element.getBoundingClientRect();
        const underFinger = x >= rect.left && x <= rect.right && y >= rect.top && y <= rect.bottom;
        if (!underFinger || !isBigEnough(element)) continue;
        if (around.width * around.height > 3 * rect.width * rect.height) continue;
        const picture = describe(element);
        if (picture || isVideo(element)) return { element, picture };
      }
    }
    return null;
  }

  function collect() {
    return {
      url: location.href, title: document.title, pictures: picturesIn(document), videosLeftOut: videosLeftOut(document),
    };
  }

  return {
    collect, picturesIn, videosLeftOut, pictureAt, postAround, postLink, hasVideo, upgrade, parseSrcset, videoQuality,
  };
})();

// Safari runs this when you open the share sheet on a page (see NSExtensionJavaScriptPreprocessingFile).
var ExtensionPreprocessingJS = {
  run(request) {
    let result;
    try {
      result = ScoopFinder.collect();
    } catch (error) {
      result = { url: location.href, title: document.title, pictures: [] };
    }
    request.completionFunction(result);
  },
};
