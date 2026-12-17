# Scoop

An iPhone app that saves every picture and video in a post or page at once. Pictures come at the largest size the site has; for videos you pick the quality.

- **Share button:** in X, pixiv or another app, tap Share on a post, pick Scoop, and tap Save. All the post's pictures and videos go to Photos. It can also save X and pixiv posts straight away, without the tap on Save.
- **Hold-tap in Safari:** hold a picture or video to get the same grid for that post, or for the whole page.
- **Paste a link** into the app itself.
- **Whole profiles:** share or paste a link to an X account or a pixiv artist to get all their posts, newest first, a batch at a time.
- **Photos or Files:** pick where Save puts things. In Files, each account can get a folder of its own, or everything goes in one folder.
- **GIFs:** X's GIFs (which X keeps as short videos) and pixiv's animations (ugoira) are saved as real GIF files.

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
6. Files: pick **Files** next to **Save to**, above the Save button. The first time, choose a folder (**On My iPhone › Scoop** is there for this, or any other). Scoop saves there from then on, in a folder per account, such as `@NASA` or `花月 (pixiv)` (turn off **Folder for each account** to put everything straight into the folder you picked), with the post's number in each file's name (`1065692031626829824_1.jpg` on X, `152819011_p0.jpg` on pixiv). Saving the same post twice doesn't make copies. **Change** picks another folder. The app and the share button each remember their own folder. Safari's hold-tap only saves to Photos; its sheet has a link that opens the post in the app.
7. Profiles: share someone's profile from X or pixiv to Scoop, or paste its link. The grid shows the pictures and videos of their newest posts; **Load More** at the end brings older ones. pixiv works without signing in, apart from R-18 works. X only shows a few posts of a profile to people who aren't signed in, so sign in to X in Scoop for the rest (see 8). Scoop reads X's Media tab the way you would scroll it, and X limits how many posts an account can see a day.
8. Sensitive and R-18 posts: X and pixiv only show these to people who are signed in, and iOS doesn't let Scoop use the X or pixiv app's sign-in. When a post doesn't load, Scoop offers **Sign In to X** or **Sign In to pixiv**: the site's own sign-in page, inside Scoop. You only do this once. Your password goes only to the site. Scoop keeps the sign-in in the iPhone's keychain and only uses it to look up posts on that site. To sign out, tap **Signed in to … · Sign Out** under the grid of a post from that site. The share button and the app each keep their own sign-in, because iOS keeps their storage apart. Signing in with Google may not work inside an app. Use your email or username and password, or Apple, instead.
   - X: to see posts marked sensitive, your X account also needs **Display media that may contain sensitive content** turned on (X's **Settings › Privacy and safety › Content you see**).
   - pixiv: R-18 works also need R-18 turned on in pixiv's settings (**Viewing restrictions**).
   - Safari uses the sign-in it already has for X and pixiv, so there's nothing to do there.

Hold-tap replaces Safari's own menu for pictures. To get that menu back on a site, switch Scoop off there from the extension button in Safari's address bar.

## What it can't do

- **Deleted posts**, and private ones your account can't see, don't work, signed in or not.
- **The sign-in is only tested as far as the sign-in page** (in the simulator, which has no X or pixiv account). Reading posts through X's website is tested without an account.
- **X profiles beyond the first few posts are untested,** for the same reason: they need an account. If X shows a page Scoop doesn't expect, the grid just stops loading more. The first few, signed out, can't be tried in the simulator either, because X shows GitHub's machines a "Just a moment..." check instead of the profile; a phone gets the posts.
- **pixiv animations in a profile** are left out only if pixiv doesn't hand out their frames.
- **Streamed video.** On X you get every video. On other sites, Scoop can only save a video that the page offers as an MP4 or MOV file. Sites that stream it in pieces (YouTube, Netflix and many others), or only have WebM, don't work; Scoop says so when it finds one.
- **Video quality** can only be chosen where a site has more than one. X usually has three or four.
- **GIFs are made on the phone**, at most 1000 pixels wide or tall and 25 frames a second, so a long or large animation takes a few seconds and the file can be big. Safari's hold-tap doesn't make GIFs: it saves X's GIFs as the MP4s they are, and a pixiv animation's first frame.
- **The X and pixiv lookups are unofficial.** They use the addresses X's embedded posts and pixiv's own website use, and, when you're signed in, X's website itself. Either site could change them.
- **A site may not have a larger version,** or may refuse to hand it out. Scoop then saves the best one it can get. After saving, each picture shows the size you got.

## How it works

| Part | What it does |
|---|---|
| `Shared/Web/collect.js` | Finds pictures on a page and works out each one's largest version. The rules for X, pixiv, Reddit, Pinterest and others are in `upgrade()`. |
| `Shared/XPost.swift`, `Shared/PixivWork.swift` | Get a post's pictures from its link. |
| `Shared/SignIn.swift` | Signing in to X and pixiv on their own pages, and keeping the sign-in in the keychain. |
| `Shared/XPage.swift`, `Shared/Web/xpage.js` | Signed in to X: open the post on X's website in a hidden web view, and read the post as the website got it. Safari runs `xpage.js` on x.com too, so hold-tap sees what you see there. |
| `Shared/Profiles.swift` | Whole profiles: pixiv's list of an artist's works, or X's Media tab scrolled in a hidden web view that sits behind the grid. |
| `Shared/FilesFolder.swift` | Remembering the folder you picked in Files, and saving into it. |
| `Shared/PictureFinder.swift` | Picks the X or pixiv lookup, the list Safari passed on, or loading the page in a hidden web view. |
| `Shared/PictureSaver.swift` | Downloads the best version that works, or the video quality you picked, and adds the original file to Photos (or Files). |
| `Shared/Animation.swift` | Makes GIFs, a frame at a time, from X's GIF videos and from the zip of frames pixiv keeps an animation in. |
| `Shared/PickerView.swift` | The grid, used by the app and the share button. |
| `ScoopShare/` | The share button. |
| `ScoopSafari/` | The Safari extension: `content.js` draws the hold-tap sheet, and the Swift handler saves. |

## Checks

- `bash ci/check/run.sh` (Mac) checks the X and pixiv lookups. Add `--live` to ask both sites about a real post.
- `python -m http.server`, then open `/ci/web/`, checks `collect.js` and the hold-tap sheet in any browser.
- The **Try it in a simulator** job drives the app, the share button and Safari on live pages, and uploads screenshots. It uses real sites, so it can fail without anything being wrong here. It only runs when you start it: **Actions › iOS build › Run workflow**, or `gh workflow run ios.yml -f tests="test6ShareStraightAway"` for just one test.

A push only builds the IPA, about 3 minutes. A full simulator run takes about 30, and GitHub's free plan covers only about 190 Mac minutes a month for all your private repos together.
