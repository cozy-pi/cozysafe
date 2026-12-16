<p align="center">
  <img src="docs/badges/icon-rounded.png" alt="Cozy Safe" width="112" height="112">
</p>

<h1 align="center">Cozy Safe</h1>

<p align="center">
  A cross-platform encrypted vault, with public source code, for photos, documents, files, notes,
  passwords and two-factor codes. Everything is encrypted on your device before it is saved.
</p>

<table align="center">
  <tr>
    <td align="center" width="230">
      <a href="https://apps.apple.com/app/id6824510222"><img src="docs/badges/app-store.svg" alt="Download on the App Store" height="44"></a><br>
      <b>iPhone · iPad</b>
    </td>
    <td align="center" width="230">
      <a href="https://play.google.com/store/apps/details?id=com.cozypi.cozysafe"><img src="docs/badges/google-play.png" alt="Get it on Google Play" height="50"></a><br>
      <b>Android</b> · <a href="https://github.com/cozy-pi/cozysafe/releases/latest/download/CozySafe-android.apk">APK</a>
    </td>
    <td align="center" width="230">
      <a href="https://safe.cozypi.com/#download"><img src="docs/badges/computer.svg" alt="Download for your computer" height="44"></a><br>
      <a href="https://github.com/cozy-pi/cozysafe/releases/latest/download/CozySafe-macos.dmg">Mac</a> ·
      <a href="https://github.com/cozy-pi/cozysafe/releases/latest/download/CozySafe-windows-x64.zip">Windows</a> ·
      <a href="https://github.com/cozy-pi/cozysafe/releases/latest/download/CozySafe-linux-x64.tar.gz">Linux</a>
    </td>
    <td align="center" width="230">
      <a href="https://apps.microsoft.com/detail/9NZHG0HD85G2"><img src="docs/badges/microsoft-store.svg" alt="Get it from Microsoft" height="44"></a><br>
      <b>Windows</b>
    </td>
  </tr>
</table>

<p align="center"><b>Website: <a href="https://safe.cozypi.com">safe.cozypi.com</a></b></p>

## Install

| Platform | How |
|---|---|
| iPhone, iPad | [App Store](https://apps.apple.com/app/id6824510222) |
| Android | [Google Play](https://play.google.com/store/apps/details?id=com.cozypi.cozysafe), or [CozySafe-android.apk](https://github.com/cozy-pi/cozysafe/releases/latest/download/CozySafe-android.apk) |
| macOS | [CozySafe-macos.dmg](https://github.com/cozy-pi/cozysafe/releases/latest/download/CozySafe-macos.dmg), signed and notarized |
| Windows | [Microsoft Store](https://apps.microsoft.com/detail/9NZHG0HD85G2), or [CozySafe-windows-x64.zip](https://github.com/cozy-pi/cozysafe/releases/latest/download/CozySafe-windows-x64.zip), not signed yet (SmartScreen: More info → Run anyway) |
| Linux | [CozySafe-linux-x64.tar.gz](https://github.com/cozy-pi/cozysafe/releases/latest/download/CozySafe-linux-x64.tar.gz), needs GTK 3 and libsecret |

Every file has a GitHub build-provenance attestation:
`gh attestation verify <file> -R cozy-pi/cozysafe`.

Apple, iPhone and iPad are trademarks of Apple Inc., registered in the U.S. and other
countries; App Store is a service mark of Apple Inc. Google Play and the Google Play logo
are trademarks of Google LLC. Microsoft and the Microsoft Store logo are trademarks of the
Microsoft group of companies.

## Top Secret Mode

Each vault is opened with its password **and** the Recovery Key (24 words), encrypted
the same way whatever you choose. You pick how the app treats what is inside when you
make each vault, and can change it later in Settings; every vault has its own mode:

- **Private** (green shield): photos, videos, PDFs and files are shown inside the app,
  with thumbnails; add from the camera, the photo library or the Files app.
- **Top Secret Mode** (red shield): the app never opens anything inside the vault. No
  picture, video, PDF or thumbnail is decoded; a file, recording or camera photo is a
  named row, and you open it in another app after a warning. Photos from the library
  come in as sealed files, never looked at. The app's Rust core refuses those calls itself, so a screen that forgot
  to ask still cannot show one. A small red shield on the Settings button says the mode
  is on.
- **Turning it on or off** locks the vault, wipes every temporary file and restarts the
  app ([ADR 0006](docs/adr/0006-top-secret-mode.md),
  [ADR 0007](docs/adr/0007-mode-per-vault.md)). The vault's core uses audited
  cryptography and SQLite, nothing else, built from copies kept in this repository
  ([supply chain](docs/supply-chain.md)).

> **Status: 1.0, the first public version.** The app is still young: don't keep your
> only copy of something important in it, and use **Back up to a file** often. Decisions and what is next: [`docs/decisions.md`](docs/decisions.md).

## Security: what we do

A vault app has to hold up against more than a stolen file. Each risk below and what
Cozy Safe does about it; the details are in the linked documents.

| If… | Cozy Safe… |
|---|---|
| **someone copies your files or your backup** | encrypts everything on the device before it is written; the vault's key needs both your vault password and your Recovery Key (24 words) kept in the device's keystore ([how](#how-your-data-is-protected)) |
| **someone picks up your phone while a vault is open** | locks the vault as soon as the app leaves the screen (a grace only when the app itself opened something: 60 seconds for the share sheet or the camera, up to 10 minutes for a photo or file picker, 2 minutes after a password or code is copied; none of these in Top Secret Mode after a copy), and after a few minutes without a touch (2 by default) |
| **someone looks over your shoulder, or a camera does** | shows notes by title only, in lists and in search; hides passwords as you type them; keeps the Recovery Key masked until you tap Show, and masks it again after 30 seconds; wipes anything you copy from the clipboard after 60 seconds and on lock; covers the app in the app switcher and while the screen is being recorded, and warns after a screenshot that it is not encrypted (iPhone, Android 14+); keeps the 24 words and the Secret Key out of screenshots, and blocks every screenshot and screen recording once you turn that on (on by default in Top Secret Mode; Android, and iPhone through a secure layer) |
| **someone has your unlocked phone and tries to weaken the vault** | asks for Face ID, fingerprint or the phone's passcode before every security setting: turning biometrics off, changing auto-lock, backups, the Recovery Key, showing note text or one-time codes, deleting a vault ([rules](docs/security.md)) |
| **someone sees the lock screen** | shows no vault names, no count and nothing of what is inside; only its icon and colour tell a vault apart |
| **something is left behind on the device** | encodes camera photos in memory (never the photo library, no location data); videos, voice memos and files being played or sent exist only as copies in the app's private temporary folder, deleted when done, on lock and at every start |
| **someone records your data now to break it with a quantum computer later** | follows a post-quantum rule: 256-bit symmetric keys, and every public-key step hybrid (classical **and** post-quantum, both must hold: ML-KEM-768 with X25519, ML-DSA-65 with Ed25519); what is not yet hybrid (the TLS to Google, which carries only sealed content and sign-in tokens) is listed openly ([rule](docs/security.md#quantum-computers-the-rule-owner-2026-11-06)) |
| **a library tries to send data out** | no server of ours and no analytics: only one part of the app can open a connection, only when you allow it, only to a device on your Wi‑Fi or to Google Drive's API (if you turn Drive sync on), and only encrypted files ever leave; network calls switched off everywhere else, and every library reviewed before it gets in ([below](#no-library-can-send-your-data-out)) |
| **someone tampers with a build** | builds in the open on GitHub, with every third-party action pinned to an exact commit; the Android and Mac signing keys and every store key stay out of the jobs that run other people's build code (the iPhone build needs its signing certificate); every release file carries a build-provenance attestation, and the macOS app is notarized by Apple ([supply chain](docs/supply-chain.md)) |

How it stays that way:

- **Rules, not memory.** [`docs/security.md`](docs/security.md) lists every security
  setting and how secrets appear on screen; a new setting gets the owner check and a row
  there in the same change.
- **Checked on every push.** CI runs the Rust tests (encryption, vault, backup and
  restore), the app's tests (including that secrets stay hidden), and the network and
  library checks; a failure blocks the release.
- **Reviewed before it ships.** Every change to the app's screens is shown as a mockup
  rendered from the app itself and approved before release.
- **Public source code** ([PolyForm Strict 1.0.0](LICENSE)): anyone can read the code and verify a download with
  `gh attestation verify <file> -R cozy-pi/cozysafe`.

### How the code is kept secure

- **No home-made cryptography.** Only well-known, widely used Rust crates do the work:
  `chacha20poly1305` (XChaCha20-Poly1305), `argon2` (Argon2id), `hkdf` and `sha2`. Keys and
  nonces come from the operating system's secure random generator. The design and why is
  written down before the code ([ADR 0001](docs/adr/0001-encryption.md)).
- **Memory-safe languages.** The encryption, vault and photo code is Rust with
  `#![forbid(unsafe_code)]`: the compiler refuses unsafe code in those crates. The app is
  Dart. Key material is wiped from memory when it is dropped (`zeroize`).
- **Tests that attack the format.** Besides round trips, the Rust tests check that a
  flipped bit, a wrong key, a truncated file or reordered chunks are all rejected, that a
  copied vault cannot be opened with the PIN on another device, and that a damaged or
  crafted backup is refused and leaves nothing behind.
- **Strict checks on every push** ([CI](.github/workflows/ci.yml)): formatting, Clippy with
  warnings as errors, all Rust and Flutter tests, Flutter's analyzer, cargo-deny against
  the RustSec advisory database, cackle, and the library and network checks. Exact tool
  versions are pinned (Rust 1.99.1, Flutter 3.47.7) and lockfiles are enforced
  (`--locked`), so a build uses exactly the code that was reviewed.
- **Least privilege in CI.** Build jobs can only read the repository; only the release job
  can publish, and only the key jobs see a key.

Honest limits: there is **no recovery** if you lose your password, or both the device and
the Recovery Key. iPhone, Windows and Linux cannot take the network away from one app,
so there the "local only" guarantee rests on the app's own checks. On iPhone, blocking
screenshots relies on an unofficial iOS technique (a secure text field's layer) that
Apple could change. The code has not had an independent security audit yet, there is no
fuzzing yet, and one maintainer reviews the changes; reports are welcome at
support@cozypi.com.

## No library can send your data out

Cozy Safe has no server of its own: no account with us, no ads, no analytics, no crash
reports. Only two things touch the network, and only when you start them (or turn on
automatic sync with Google Drive): **syncing with
your other device on the same Wi‑Fi** (one address on your local network) and **syncing
through your Google Drive** (`www.googleapis.com`, and `oauth2.googleapis.com` for the
sign-in on computers, over TLS 1.3 with the
`drive.file` scope, so the app sees only the files it made). Nothing connects until you
tap a sync (or allow automatic sync once, when you add Google Drive), which runs only while the vault is open and can be
limited to Wi-Fi; everything sent is already encrypted with your vault's keys. A link in a
note opens in your browser only after you confirm it. A vault app is only as safe as every library inside it, and libraries do
get hijacked, so this is checked on every build, in layers (details and limits:
[supply chain](docs/supply-chain.md)):

- **One crate holds all network code** (`core/cs-net`). Every connection needs a permit the
  app only makes after you tap Allow, and it refuses any address outside your local network.
  cackle forbids the network to every other Rust crate.
- **No other hosts:** the only internet host the Rust core can reach is Google Drive's
  API, fixed in the code with its own bundled root certificates; local sync reaches only
  addresses on your own network.
- **Inside the app:** Dart's HTTP client and sockets are switched off when the app starts.
- **Android:** the app needs the internet permission for any socket, even a local one;
  CI fails if any other network permission (network state, Wi‑Fi control) sneaks in.
  The screen stays on while a sync runs; a background service that would keep it going
  with the phone locked waits for Google Play's approval.
- **macOS:** the app runs in Apple's sandbox; only the client and server network
  permissions sync needs are allowed.
- **Every library is reviewed before it gets in.** CI keeps a list of every Dart and Rust
  package, direct or indirect; a new one fails the build until someone reviews it. The
  sources of every package are scanned for network code, and each exception is written
  down with its reason. Rust crates are also checked by cackle and cargo-deny.
- **Honest limits:** no phone or computer can limit an app to the local network, so a
  native library determined to connect out is stopped by the checks above, not by the OS.
  The PDF engine (PDFium) is a prebuilt binary downloaded at build time, checked against
  a pinned SHA-256.

## What works today

- **Top Secret Mode** ([above](#top-secret-mode)): chosen when each vault is made,
  changed in Settings. Each vault has its own icon, colour and mode; nothing on disk
  says what is inside or how it is used.
- **A vault in a few taps:** choose its mode, see its 24 words (a copy kept in your
  iCloud Keychain or with Google, on unless you turn it off; then you type four of them
  back, or skip that and are reminded later), set its password (your phone's password
  manager can suggest a strong one and keep it), Face ID. Top Secret Mode keeps neither
  copy and always asks the four words.
- **Each vault has a code** (`7F3A-9K2Q`, Settings) that never changes: it names the
  vault's password and words in the cloud, and comes from the vault's own identity keys,
  hybrid classical and post-quantum (Ed25519 + ML-DSA-65, ML-KEM-768 + X25519), for
  vaults and devices to recognise each other later.
- **Vaults on this device** (Settings): delete a vault with its password, or, password
  forgotten, have it deleted in seven days unless someone opens it with its password.
  Its Google Drive copy goes only if you tick it.
- Unlock with Face ID, Touch ID or fingerprint, or the vault password (no PIN: a
  short code was the weakest way in). Wrong passwords make you wait longer each time.
- **Photos and videos**: take them inside the app (never in the photo library,
  no location data) or add them from the device. The + card has four ways: Photo /
  Video, Photos / Files, Note / Voice, Password. **Notes**, **voice memos** and **any
  file**, with a PDF viewer inside the app. In Top Secret Mode, files, recordings and camera
  photos are kept sealed and named, never opened in the app.
- **Passwords and two-factor codes**: logins (account, password, web sites), live
  TOTP codes with a countdown, and recovery codes you tick off as you use them. Lists
  show the account and site without decrypting anything; a copied password or code is
  forgotten by the phone after 90 seconds (never sent to your other devices on
  iPhone; marked sensitive on Android). Adding one goes step by step, mostly taps: the
  site from your vault or one typed or pasted, an account used before, a strong
  password already made. A two-factor code comes from its QR code (camera on iPhone and
  Android, or a screenshot; read in memory, never saved) or a pasted setup key; codes
  in Google Authenticator move over all at once from its export QR codes. Logins from
  another password manager come in from its CSV export (Chrome, Apple Passwords,
  1Password, Bitwarden, Proton Pass, Firefox, KeePassXC), read on the device. Check
  passwords lists the weak ones and those used for more than one login, without sending
  anything. Codes can be hidden in lists (a tap still copies them).
  Format: [ADR 0009](docs/adr/0009-secure-items.md).
- **Groups** (hidden for the beta, `app/lib/hidden_features.dart`; groups made before
  stay in the vault and in sync): put anything in one or more groups ("Passport": the
  photo, the scan and the note) and open a group from any section.
- **One way to open anything:** tap any item (photo, video, note, recording, PDF, file) and
  it opens over the page, centred, with one bar of buttons where the bottom bar is:
  Close, Open, Send, More, Delete. Every action button in the app sits at the bottom,
  within thumb reach. **Share** any item (a temporary copy, deleted right after).
- **Notes with formatting:** headings, bold, italic, lists and to-do boxes you can tick in
  the preview, links that ask before opening; a format bar over the keyboard. Notes stay
  plain text.
- **Leave and come back:** switching apps locks the vault at once, and after unlocking you
  are back on the page you were on; revealed words are hidden again and a Google Drive
  sync carries on.
- **Text files open as text:** Markdown, JSON and code files are shown formatted.
- **Remove the originals:** after adding photos or files from the device, the app offers
  to delete the unencrypted originals (the system asks first).
- **Overview:** the first tab shows the whole vault at a glance: each section with its
  count, the groups, what was added last, and search.
- Search (names and note text, grouped by kind), Recently deleted (30 days), auto-lock,
  blocking screenshots (off by default, on in Top Secret Mode), light / dark / automatic appearance.
- **How the vault is protected:** a page in Settings explains the protection in plain
  words, with pictures, and the technical details folded at the end.
- **Private on screen:** note lists and search show titles only, the Recovery Key and
  passwords stay masked until you tap Show, and every security setting asks for Face ID,
  fingerprint or the phone's passcode first ([security rules](docs/security.md)).
- **Simple to start:** an empty vault offers big tiles to add the first thing; the bottom
  bar shows the overview and the three kinds the vault holds most of, with a quick add
  button for each above +, and + always offers every way to add, four of them (Photo /
  Video, Photos / Files, Note / Voice, Password), each showing its second choices in the
  same card.
- **Sync with your other device on the same Wi‑Fi:** both open Sync and find each other
  on the network by themselves; no code to type. Both screens ask "Sync with …?" next to
  the same 3-digit number, and it starts when both people tap Sync (a QR works too, for
  networks that block looking). Only a device holding the same vault can answer. Both
  devices end up the same; notes edited on both keep both texts; with three devices or
  more, a newer edit is never replaced by an older one read late.
- **Sync through Google Drive** (iPhone, Android, Mac, Windows, Linux): a sealed copy in
  a "Cozy Safe" folder, only encrypted files, with progress in MB and time left.
- **Nothing lost by mistake:** an item deleted for good on another device is kept here in
  Recently deleted for 30 days, not synced back; restore it and it returns everywhere.
- **A new device from the 24 words and password alone:** from Google Drive or from your
  other device nearby, no backup file needed. A sealed log lists every connection.
- **Back up to one encrypted file** (every vault with a vault password) and restore it
  on a new device with your **Recovery Key** (24 words) and the **vault password**.
- **See or change the Recovery Key:** behind Face ID **and** the vault password. Change it
  to new 24 words (also from the older `CS1-` key) without touching any item; earlier
  backups keep needing the old key. Deleting the last vault forgets its words too.
- **45 languages** (Arabic, Hebrew and Urdu right to left), light and dark. Pick one in Settings → Language, or in the
  system's settings for the app (iPhone, Android 13+); the two stay the same.

Not yet: keeping a sync going with an Android phone locked (waiting for Google Play),
and what is listed in [`docs/backlog.md`](docs/backlog.md).

## How your data is protected

- **Two kinds of key.** Every day: Face ID (or Touch ID, a fingerprint) on this device,
  or the vault password. On a new or
  lost device: the **Recovery Key** plus the **vault password**, both needed.
- **The Recovery Key** is a 256-bit secret made on your device, shown as 24 BIP39
  words like a hardware wallet's, and kept in its keystore (Keychain, Android Keystore,
  Windows credential store, libsecret). Someone with your backup file but not the
  Recovery Key cannot even start guessing your password. (The 128-bit keys of
  libraries made before 21 October 2026 are no longer read since 2 November 2026.)
  How this compares with a Bitcoin wallet, and why it resists quantum computers:
  [security](docs/security.md#how-strong-is-it-compared-with-a-bitcoin-wallet).
  It comes from the system's random generator, never from anything the app seeds; tests
  pin the official BIP39 word list (by checksum) and its reference vectors.
- **Argon2id** stretches the password: 128 MiB on phones, 512 MiB on computers;
  **XChaCha20-Poly1305** encrypts everything, file content in 64 KiB chunks so
  multi-gigabyte files need little memory. Each item has its own random key.
- **Face ID, Touch ID and fingerprint** only unwrap a copy of the vault key held for
  this device, behind the device's secure chip; a new or removed finger or face turns
  it off. There is no PIN (removed 2026-10-28): the fallback is the vault password,
  where wrong tries make you wait longer each time.
- **Quantum-safe by rule.** Everything stored is symmetric with 256-bit keys; every
  public-key step is hybrid, classical and post-quantum together
  ([rule and status](docs/security.md#quantum-computers-the-rule-owner-2026-11-06)).
- **No recovery.** Lose the vault password, or both the device and the Recovery Key, and
  the data is gone. Nobody, including us, can open it.

Details: [cryptography](docs/cryptography.md) (algorithms, keys, what is visible) and
[data model](docs/data-model.md) (every file and table); why: [ADR 0001](docs/adr/0001-encryption.md).

## Build from source

```sh
# Rust core: tests run anywhere
cargo test

# App: Flutter 3.47.7 and flutter_rust_bridge_codegen 2.13.0
cd app
flutter pub get
flutter_rust_bridge_codegen generate   # Dart bindings (not committed)
flutter gen-l10n                       # translations (not committed)
flutter run
```

Releases are one button: `gh workflow run release.yml -R cozy-pi/cozysafe` picks
the next version name (1.0.0, 1.0.1, …; `-f bump=minor` for 1.1.0) and publishes it
everywhere at once: TestFlight, Google Play internal testing, and a GitHub release
with the desktop builds and the APK. Each platform ships as soon as its build is done;
signing and store keys stay out of the build jobs, except the iPhone certificate, which
Xcode needs there ([supply chain](docs/supply-chain.md)).
Write the changes under that version in [CHANGELOG.md](CHANGELOG.md) first.
Google Play production takes a build from there with `play-production.yml`; the closed
test (alpha) is no longer fed (`-f closed_test=true` if it is ever needed again). New work is
tried first in Cozy Safe Beta (`--ref beta`), which installs next to Cozy Safe.

UI changes start as a mockup made from the app itself: `app/tool/mockup.sh` renders every
screen in dark and light inside an iPhone frame, with the changed parts outlined
([UI](docs/ui.md), mockups). Nothing ships before the mockup is approved.

## Repository

| Path | What |
|---|---|
| `core/cs-crypto` | Key derivation, key wrapping, streaming encryption, Recovery Key words (BIP39) |
| `core/cs-core` | Library and vaults on disk: items, the index, version history, password rules. All a Top secret vault uses, with `cs-crypto` |
| `core/cs-identity` | A vault's identity keys and code (hybrid post-quantum signing and sealing); X-Wing, the key exchange for adding a device |
| `core/cs-vault` | On top of `cs-core`: sync, joining from another device or Google Drive, backup |
| `core/cs-net` | All network code: nearby sync, Google Drive, sign-in, TLS |
| `core/cs-photo` | Camera frames to JPEG in memory (no temp files, no EXIF) |
| `app/` | Flutter app; `app/rust` is the bridge crate |
| `website/` | safe.cozypi.com (Cloudflare Worker) |
| `docs/` | Requirements, plan, UI decisions, decision records |

## Documents

| Document | Contents |
|---|---|
| [Requirements](docs/requirements.md) | What Cozy Safe must do, and why |
| [Plan for v0.1](docs/plan-v0.1.md) | Stages and progress |
| [Decisions](docs/decisions.md) | What was decided, when, and what is still open |
| [Supply chain](docs/supply-chain.md) | How no library can send data out, and the limits |
| [Dependencies](docs/dependencies.md) | Every third-party package, grouped by risk, and what changed since the last review |
| [Security rules](docs/security.md) | Owner check on security settings; secrets and note text hidden on screen |
| [Threat model](docs/threat-model.md) | Who the app protects against, and who it does not: the summary to check a change against |
| [Design language](docs/design-language.md) | The rules, sizes and shared pieces of the interface |
| [Export compliance](docs/export-compliance.md) | Encryption and the app stores' export questions |
| [Data model](docs/data-model.md) | Every file, table and record a vault stores, on the device, in backups and in the cloud |
| [Backlog](docs/backlog.md) | Things found and judged not urgent, kept for later |
| [Cryptography](docs/cryptography.md) | Algorithms, key hierarchy, what is encrypted and what is visible |
| [UI](docs/ui.md) | Design language (sizes, colours, layout), approved designs, how mockups are made |
| [Naming](docs/naming.md) | One name per concept; how stored names may change |
| [Decision records](docs/adr/) | Why each technical choice was made |
| [Changelog](CHANGELOG.md) | What changed in each build |

## License

Source available, not open source: [PolyForm Strict 1.0.0](LICENSE). You may read, build
and check the code, not reuse, change or distribute it. Anyone may use the official apps
for any purpose. Releases up to and including 1.1.6 were GPL-3.0-only and keep that license.

A project of [Cozy Pi](https://cozypi.com).
