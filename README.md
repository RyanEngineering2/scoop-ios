# Scoop

An iPhone app that saves every picture and video in a post or page at once. Pictures come at the largest size the site has; for videos you pick the quality.

- **Share button:** in X, pixiv or another app, tap Share on a post, pick Scoop, and tap Save. All the post's pictures and videos go to Photos. It can also save X and pixiv posts straight away, without the tap on Save.
- **Hold-tap in Safari:** hold a picture or video to get the same grid for that post, or for the whole page.
- **Paste a link** into the app itself.

iOS doesn't let one app add gestures to another, so hold-tap works in Safari (including x.com there), not inside the X app.

## Put it on your iPhone

1. Download `Scoop-unsigned-ipa` from the latest run under [Actions](../../actions) and unzip it.
2. Open `Scoop-unsigned.ipa` in Sideloadly and install it with your Apple ID. Keep the app's extensions (leave any "remove extensions" option off), because the share button and Safari hold-tap are extensions.
3. On the iPhone: **Settings › General › VPN & Device Management ›** your Apple ID **› Trust**.

With a free Apple ID the app stops opening after 7 days, and you can have 3 such apps at a time. Scoop uses 3 of the 10 App IDs you get per week: one for the app and one for each extension.

On a Mac with Xcode, `bash scripts/mac-setup.sh` sets the project up to run straight from Xcode instead.

## Turn it on

1. Open Scoop and tap **Allow…** so it can add to Photos. It can't see the photos you already have.
2. Share button: if Scoop isn't in the share sheet's app row, swipe to the end, tap **More**, and add it.
3. Videos: pick a **Video quality** above the Save button. Scoop remembers it, separately for the app, the share button and Safari. "Best" always takes the largest there is.
4. To skip tapping Save: share an X or pixiv post to Scoop once and turn on **Save posts straight away**, above the Save button. From then on, picking Scoop saves the post's own pictures and videos and closes. Those in a post it quotes are left out, as they start unticked. Turn it off in the same place, while Scoop is saving. Other sites always show the grid first, because a whole page can have a lot of pictures.
5. Safari: **Settings › Apps › Safari › Extensions › Scoop**, turn on **Allow Extension**, and set **All Websites** to **Allow**.

Hold-tap replaces Safari's own menu for pictures. To get that menu back on a site, switch Scoop off there from the extension button in Safari's address bar.

## What it can't do

- **Private, age-restricted (including R-18) or deleted posts** don't work from the X or pixiv app's share button, because the lookup isn't signed in. If you can see the post in Safari, use hold-tap or Share there.
- **Streamed video.** On X you get every video. On other sites, Scoop can only save a video that the page offers as an MP4 or MOV file. Sites that stream it in pieces (YouTube, Netflix and many others), or only have WebM, don't work; Scoop says so when it finds one.
- **Video quality** can only be chosen where a site has more than one. X usually has three or four.
- **pixiv animations** (ugoira): you only get the first frame.
- **The X and pixiv lookups are unofficial.** They use the addresses X's embedded posts and pixiv's own website use, so either site could change them.
- **A site may not have a larger version,** or may refuse to hand it out. Scoop then saves the best one it can get. After saving, each picture shows the size you got.

## How it works

| Part | What it does |
|---|---|
| `Shared/Web/collect.js` | Finds pictures on a page and works out each one's largest version. The rules for X, pixiv, Reddit, Pinterest and others are in `upgrade()`. |
| `Shared/XPost.swift`, `Shared/PixivWork.swift` | Get a post's pictures from its link. |
| `Shared/PictureFinder.swift` | Picks the X or pixiv lookup, the list Safari passed on, or loading the page in a hidden web view. |
| `Shared/PictureSaver.swift` | Downloads the best version that works, or the video quality you picked, and adds the original file to Photos. |
| `Shared/PickerView.swift` | The grid, used by the app and the share button. |
| `ScoopShare/` | The share button. |
| `ScoopSafari/` | The Safari extension: `content.js` draws the hold-tap sheet, and the Swift handler saves. |

## Checks

- `bash ci/check/run.sh` (Mac) checks the X and pixiv lookups. Add `--live` to ask both sites about a real post.
- `python -m http.server`, then open `/ci/web/`, checks `collect.js` and the hold-tap sheet in any browser.
- The **Try it in a simulator** job drives the app, the share button and Safari on live pages, and uploads screenshots. It uses real sites, so it can fail without anything being wrong here. It only runs when you start it: **Actions › iOS build › Run workflow**, or `gh workflow run ios.yml -f tests="test6ShareStraightAway"` for just one test.

A push only builds the IPA, about 3 minutes. A full simulator run takes about 30, and GitHub's free plan covers only about 190 Mac minutes a month for all your private repos together.
