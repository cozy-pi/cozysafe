# Public release: the steps

Version 1.0.0, from `main`, to the App Store and Google Play production. Nothing here
is sent to a store without the owner saying so on the day. Listing text: `store/` (store/README.md).


## Every store at once (2026-12-08)

A release (`release.yml`) puts the build on the testing tracks by itself: TestFlight
(iPhone and Mac), Google Play internal, the Microsoft Store package (`.msix`, an artifact),
and the GitHub release with the desktop files. When testers are happy and the owner says
so, one command sends that build to everyone:

    gh workflow run production.yml -R cozy-pi/cozysafe -f build=<N> -f confirm=production

It runs `play-production.yml` (Google reviews, then production) and `appstore-submit.yml`
for the iPhone and the Mac (released as soon as Apple approves; a platform without that
build is skipped). Update `whats_new` in `store/text/` before. When the release adds
languages, the App Store page has none of their text yet: first
`appstore-submit.yml -f build=<N> -f confirm=prepare` (makes the version, sends nothing), then
`store-text.yml -f write=true`, then send it for review. The Microsoft Store is not
in it yet: its first submission is made in Partner Center (Cozy Safe, Store ID
9NZHG0HD85G2), later ones through its submission API.

Screenshots are rendered again after every release (`shots.yml`, or by hand with
`gh workflow run shots.yml -R cozy-pi/cozysafe`): the website's pictures are committed and
deployed when they changed, and every store's sizes (iPhone, iPad, iPhone Duo, Google
Play, Mac App Store 2880x1800, Microsoft Store 1920x1080) come out as the `store-shots`
artifact. The sample photos are fetched from picsum.photos and checked byte for byte
(`tools/sample-photos`). `production.yml` puts the newest ones on the stores as it sends the build
(`-f shots=keep` leaves them): the App Store's iPhone 6.3", iPad 13" and Mac sets
(`appstore-submit.mjs --shots`) and Google Play's phone and 10-inch tablet ones
(`tools/play-shots.mjs`), light mode, English on en-US and Vietnamese on vi; the other
languages' sets are removed so they show the English ones. iPhone Duo's are not touched.

The website deploys itself when `website/` changes on main (`website.yml`), with a
Cloudflare token made for that alone (secrets `CLOUDFLARE_API_TOKEN`,
`CLOUDFLARE_ACCOUNT_ID`); without it the job only says so.

## Where it stands (2026-11-17)

Done:
- 1.0.0 (build 1178), 1.0.1 (1180: Android save-to-file and picker fixes) and 1.0.2 (1181:
  icons-only vault bar) are on TestFlight, Play internal + alpha and GitHub releases.
- App Store: 1.0.1 (build 1180) was rejected 2026-11-18 under 2.1 Information Needed
  (screen recording, purpose, setup, external services, regions, regulated industry).
  Resubmitted 2026-11-19 as 1.0.8 (1189), then pulled from review the same day (owner: the
  first public version should carry the camera and lock-screen fixes). **Submitted 2026-11-19
  as 1.0.9, build 1192, Waiting for Review**, manual release, with those six answers in the
  App Review notes and a recording on a physical iPhone (made with 1.0.8; the notes say what
  1.0.9 changes).
  Free; App Privacy "Data Not Collected"; age 4+; no third-party content; review contact set.
  Availability: 173 countries, every one except France and China mainland (Apple would not
  take the submission with China mainland in: it needs a Security Assessment and an AIGC
  declaration, see below).
- Google Play: closed test finished; production access granted 2026-11-19. **1.0.8 (1189)
  live in production 2026-11-19, full rollout; 1.0.9 (1192) sent to production the same
  evening, in Google's review.** Countries: all 178, France (and its territories) included
  after ANSSI's acceptance. App-level trader status: "Yes" (inherits the account's), sent
  for review 2026-11-19; no terms-of-service URL. Two traps on the first
  run of `play-production.yml`: the service account needs "Release to production" in Users
  and permissions (it had testing tracks only → 403 "caller does not have permission"), and
  the production track needs its countries set in Play Console first (→ 403 "Release in
  track targeting no countries").
- Play tracks after production access (owner 2026-11-22): `release.yml` no longer puts builds
  in the closed test (alpha); it stops at build 1192, and its testers get each newer
  production build by themselves (Play gives a device the highest build of the tracks it may
  see). New work: Cozy Safe Beta first, then internal, then `play-production.yml`.
  `-f closed_test=true` feeds alpha again if ever needed.
- France: encryption declaration filed with ANSSI 2026-11-17 (docs/export-compliance.md).

To do:
- [x] Apple's answer on 1.0.9 (1192): approved after an expedited-review request, released by
      hand 2026-12-01 (173 countries).
- [x] Play → App content: trader status form for the app (2026-11-19).
- [x] Both approved → step 6 (release, website `LIVE = True`), 2026-12-01.
- [ ] France on the App Store (ANSSI accepted 2026-11-19): after Apple's answer, attestation to
      App Store Connect, `ITSAppUsesNonExemptEncryption` per docs/export-compliance.md, tick France.
- [x] China mainland left out for good (owner 2026-11-19): no Security Assessment / AIGC filing.
- [ ] EU trader status (App Store Connect → Business; Play → App content): not checked yet.
- [ ] `cozypi.com/.well-known/assetlinks.json` is 404 (Android password managers do not
      link the app to the site).
- [ ] iPhone Duo (from 1.0.4, built with Xcode 27.1 on GitHub's preview `xcode-27`
      image): `tools/store-shots` renders `duo-outer` 1398x2034 and `duo-inner` 2007x2853;
      upload them under iPhone Duo in App Store Connect (required from April 2027).
- [x] Dependabot: the alerts were all in `tools/semgrep-requirements.txt` (a CI tool, not the app); fixed 2026-12-09 with overrides in `deps-lock.yml` (Semgrep pins mcp, wcmatch and OpenTelemetry below their fixes).

## 0. Before the day

- [x] Google Play: the closed test has run 14 days with 12 testers (Dashboard shows the count).
- [ ] Google Play → App content: seller (trader) status declared. Shown publicly: the owner fills it in.
- [ ] Sample photos in `app/test/preview_assets/*.jpg` (free photos, not in git): the
      `library` screenshot needs them. Twelve square ones are enough, for example
      `https://picsum.photos/id/<n>/1200/1200.jpg` (Unsplash licence).
- [x] `beta` branch's CI changes merged into `main` (Cozy Safe Beta keeps working after 1.0.0).

## 1. Code, on a branch, merged to `main`

- [x] `app/pubspec.yaml`: `version: 1.0.0+1`. release.yml starts a new line at X.Y.0, so
      the next release is named 1.0.0.
- [x] `README.md`: the "Status: preview" note. The website keeps "Preview" and "invite
      only" until `LIVE = True` in `website/build.py` (step 6): both are true until then.
- [x] `.github/workflows/build.yml`, job `release`: the title "(preview)" and the notes
      "Preview build for testing".
- [x] `CHANGELOG.md`: `## 1.0.0 (date)`.
- [x] `flutter gen-l10n && flutter analyze --fatal-infos && flutter test`; `ci` green on main.

## 2. Build

    gh workflow run release.yml -R cozy-pi/cozysafe

Test sign-in (a button that opens a test vault) is off unless a run asks for it with
`-f test_login=true`. Never send such a build to production: check the run's inputs first.
The run uploads to TestFlight and Play internal (not the closed test, since 2026-11-22),
and makes the GitHub release.
Note the build number from the run summary.

- [ ] Install that exact build from TestFlight and Play internal; go through: new vault,
      add a photo / note / password, lock and unlock, backup and restore, Wi-Fi sync, Drive sync.

## 3. Screenshots

    tools/store-shots

Output `app/test/store/<device>-<screen>-<en|vi>-<light|dark>.png`: `iphone` 1206x2622
(App Store 6.3", the size App Store Connect asks for first), `ipad` 2064x2752 (App Store 13"), `play` 1080x1920 (Google Play phone).
Order and which screens: `store/README.md`. Look at every picture before uploading.
The store pictures show the lock with the vault password and the library with clear
thumbnails and no first-time tip.

    tools/store-feature-graphic

Output `store/feature-graphic-<en|vi>.png` (Google Play, 1024x500).

## 4. Google Play

- [x] Dashboard → Apply for production access (sent 2026-11-17): answers in `docs/play-production-answers.txt`
      (not in git). Google answers by email, usually within a week.
- [x] Main store listing, 15 languages: title, short and full description from `store/text/`,
      icon `branding/icon-1024.png` (512 px), feature graphic, phone screenshots.
- [ ] Store settings: category Productivity, contact email, privacy policy URL.
- [ ] Countries / regions for production.
- [ ] After access is granted and the owner says go:

      gh workflow run play-production.yml -R cozy-pi/cozysafe -f build=<N> -f confirm=production

      Then "Send for review" in Publishing overview if Play asks.

## 5. App Store

- [x] Version: must equal the build's version (1.0.1 for build 1180).
- [x] Text in 15 languages: `gh workflow run store-text.yml -R cozy-pi/cozysafe -f write=true`.
      By hand: copyright, screenshots (iPhone 6.3", iPad 13").
- [x] App Information: category, age rating, content rights. App Privacy: Data Not Collected.
      Pricing: free, every country EXCEPT France (docs/export-compliance.md: the
      "no export documents" answer holds only while France is left out). Business → trader status for the EU.
- [x] App Review Information: contact, notes from `store/README.md`, "Sign-in required" off.
- [x] Build: pick the build (1180). Release: manually, so both stores can go out together.
- [x] Owner says go → Add for Review → Submit. Apple usually answers in 1 to 2 days.
      Since 1.0.17 (2026-12-06) from CI, no web page: update `whats_new` in `store/text/`,
      then a dry run and the real one (makes the version, picks the build, What's New,
      sends it; released as soon as Apple approves, owner 2026-12-06, `-f release=manual`
      to wait; on a version already waiting for review it only changes that):

      gh workflow run appstore-submit.yml -R cozy-pi/cozysafe -f build=<N>
      gh workflow run appstore-submit.yml -R cozy-pi/cozysafe -f build=<N> -f confirm=submit

      Add for Review is refused while China mainland is ticked without its two documents
      (Security Assessment, AIGC declaration); ticking it again after submitting is allowed.

## 6. After both are approved

- [x] Release on the App Store (manual release) and check the Play production rollout.
- [x] `website`: `LIVE = True` in `website/build.py`, `python3 website/build.py`, then
      `npx wrangler deploy` from `website/`: the iPhone card links to the App Store,
      Android to Google Play, and the "Preview" note goes.
- [ ] Cozy Safe Beta: rebase `beta` on `main`; new work is tried there first.

## Learned in the trial run (2026-11-16)

- App Store Connect's first iPhone slot is 6.1"/6.3" (1206x2622 or 1179x2556); it turned
  1290x2796 down. Screenshots with an alpha channel are refused: `tools/store-shots` removes it.
- App Store Connect and the Play Console both take several files in one upload, but Play
  shows them in its own order: put them in the listing's order with the arrow on each picture.
- Google Play already has an icon and a feature graphic from the closed test; phone
  screenshots are replaced by deleting the old ones (bin on hover) and uploading new ones.
  "Save as draft" keeps the change out of review until it is sent.
- Filled in as drafts that day, English only: App Store version 1.0.0 (text, URLs, review
  notes, manual release, iPhone and iPad screenshots), App Information (name, subtitle,
  categories), Play default listing (title, descriptions, phone screenshots).
- All 15 languages are on both stores as drafts: App Store through the store-text
  workflow (it also set the privacy policy URL), Google Play by hand in the Console
  (Manage languages, then title, short and full description per language, Save as draft;
  the service account has no right to edit the listing). Screenshots are English only:
  a language without its own shows the English ones.
- Still by hand: Vietnamese screenshots, App Privacy answers, age rating, content rights,
  review contact, the EU trader status, Play seller status, France unticked in availability.
