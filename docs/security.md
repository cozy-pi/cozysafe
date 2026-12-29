# Security rules for the app

Rules every screen follows, so that someone who picks up an unlocked phone, or a person
or camera looking over a shoulder, gets as little as possible. Check this page when
adding a screen, a setting or anything that shows a secret. Encryption itself is in
[ADR 0001](adr/0001-encryption.md); libraries and the network in
[supply-chain.md](supply-chain.md).

## Security settings ask for the owner

Anything that weakens or reveals the vault's protection asks for Face ID, fingerprint or
the phone's passcode first (`confirmOwnerForSetting` in `app/lib/biometric.dart`),
wherever it is opened from. One check covers the next settings for 2 minutes
(`ownerGrace`, 2026-11-11 review: Face ID for every row, one after another), ended by
the vault locking; never for the Recovery Key, setting up a new device, deleting the
vault or deleting it from Google Drive (`always: true`), and never in Top Secret Mode,
which asks every time:

| Setting | Where the check is |
|---|---|
| Face ID / fingerprint on or off | `vault_home.dart` `_toggleBiometric` |
| Auto-lock time | `settings.dart` (`_guarded`) |
| Lock as soon as I leave the app (off only; on by default) | `settings.dart` (`_guarded`) |
| Block screenshots (off only: turning it on only makes the vault safer) | `settings.dart` (`_guarded`) |
| Back up to a file | `vault_home.dart` `_backup` |
| Backup password (set or change) | `vault_home.dart` `_password` (also the reminder banner) |
| Recovery Key (shows the 24 words): Face ID, **then the vault password** (`KitPasswordScreen`, wrong tries share the lock screen's waits) | `vault_home.dart` `_showKit` |
| Blur thumbnails (off only) | `settings.dart` (`_guarded`) |
| Hide codes in lists (off only; off by default) | `settings.dart` (`_guarded`) |
| Delete this vault | `settings.dart` (`_guarded`), then the vault's password |
| New vault | `confirmOwner` (lock screen and vault) |
| Set up a new device (it ends with the 24 words sent to it): every time, `always: true` | `sync_screen.dart` `_invite` |
| How long a copied password or code stays (longer or "never" only; Settings → Privacy; hidden in Top Secret, fixed at 90 s) | `settings.dart` (`_guarded`) |

A new security setting gets the same check in the same commit, and a row in this table.
Limit: on a device with no biometrics and no passcode support (`local_auth` reports it
unsupported, e.g. Linux), the system check cannot run and is skipped.

## Touch ID on a Mac (2026-10-28)

Biometric unlock works on a Mac with Touch ID the way it does on a phone. The phone's
keychain item (`biometryCurrentSet`) needs the data-protection keychain on macOS, and
that needs a provisioning profile the Developer ID build does not have. Instead:

- `MainFlutterWindow.swift` (`BioKey`, channel `cozysafe/biokey`) makes a P-256 key
  inside the Secure Enclave with CryptoKit, access control
  `whenPasscodeSetThisDeviceOnly` + `privateKeyUsage` + `biometryCurrentSet`. It is not
  stored in the keychain; CryptoKit gives an opaque blob that only this Mac's enclave can
  use. No entitlement or profile is needed (checked on a Mac with an ad-hoc signed tool,
  both outside and inside the App Sandbox with the release entitlements).
- The biometric key K is wrapped by ECDH with a one-off P-256 key, HKDF-SHA256 and
  AES-GCM. The wrapped blob goes into the legacy keychain (`cozysafe.biometric`,
  `vault-unlock-key-enclave`, `MacBioKey` in `biometric.dart`), like the Secret Key and
  the PIN's device key. A copy of the keychain taken off the Mac is useless.
- Unlocking asks Touch ID (`LAContext`, biometrics only, no "use password" in the
  prompt: the app has its own PIN and password), then the enclave unwraps K.
- Cancelled, not recognised, locked out, or Touch ID out of reach (a closed laptop):
  nothing changes, the PIN or password opens the vault. A finger added or removed
  (`biometryCurrentSet`), or no finger left: the key is gone, biometric unlock turns
  off as on a phone, and it can be turned on again after the password.
- Macs without Touch ID (or without a Secure Enclave) do not offer it.

## Leaving the app

- **Leaving locks at once** by default (`vault_home.dart`, `didChangeAppLifecycleState`),
  except for a while when the app itself sent the person out (`LockGuard.allowAway`),
  ended as soon as it returns (`LockGuard.clear`) and by the vault locking: 60 s for the
  share sheet, a link or the system's own question; 10 minutes for a photo or file
  picker (`LockGuard.forPicking`; past 60 s the photos chosen were lost); 2 minutes
  after a password, account or code is copied (`LockGuard.afterCopy`, not in Top Secret
  Mode), to paste it and come back for the next. Coming back is measured against the
  time given, on a computer too; never coming back, it locks when that time is up. Both
  are measured on `AwayClock` (below), so setting the date back does not stretch them.
- **Locking does not wait for a save** (2026-12). Note text not written yet used to be
  saved before the vault closed, and a save waits for a running sync: the vault stayed
  open and on screen for as long as that took. Now nothing can be read or changed from
  the moment it locks and the lock screen comes up at once (`rust.beginLock`); only what
  was typed before is still written behind it, then the keys go (`endLock`,
  `lib/vault_close.dart`). Until then the Master Key stays in memory, as for a sync
  finishing behind the lock. Another vault opened meanwhile stops that sync and waits for
  the save, so nothing typed lands in the wrong one.
- **A vault open before its page is there locks too** (`lib/open_guard.dart`, 2026-12): the
  opening animation, the Face ID question, the last step of a new vault, a restore still
  bringing items down. Same rules: leaving locks, and so does the auto-lock time without
  a touch. The system's own Face ID or passcode prompt is not leaving; a sync at work
  gets the auto-lock time when the app is left.
- **Pictures decoded from the vault are forgotten on lock** (Flutter's image cache), as at
  the end of a run.
- **Nothing decrypted stays above the lock screen** (iPhone, 0.3.1). "Open in another
  app" shows a decrypted copy in Quick Look, in a card over the app, or in a share
  sheet; Share puts a share sheet there too. They are the system's, not Flutter pages,
  so the lock screen came up under them and the file stayed readable, in Top Secret
  Mode too. As the vault locks, Dart asks for them to come down (`closeOpened`, the
  `close` method of `cozysafe/open`, `AppDelegate.closeOpen`) before the temporary
  copies are removed. Natively too, with no word from Dart: coming back after 60 s or
  more away (the leave an open file is given) takes them down while the cover is still
  up. The app switcher never showed them: the cover sits over the whole window.
  Pickers stay, they show the phone's own photos and files. On Android the copy is
  shown by another app, which this app cannot close; the copy is removed on lock.
- **Playing is use:** a video or recording playing keeps the idle lock away, as
  recording and typing do (`LockGuard.playing`, at most every 15 s). The 2FA QR
  photo picker uses it; the 2FA QR camera does not need it: since 0.2.31 it is a page
  inside the app on every phone (the `camera` plugin, as when pairing devices), so the
  app never leaves. In 0.2.30 the iPhone's native camera page over the app counted as
  leaving it and locked the vault.
- **"Lock as soon as I leave the app" off** (owner check to turn off): the vault stays
  open in the background and locks once it has been away for the auto-lock time, counted
  from the moment it left, not from the last touch. Time away is the longer of a
  monotonic clock (moving the phone's date and time cannot change it) and the wall clock
  (which keeps counting while the phone sleeps): setting the clock back can only make it
  lock sooner (`AwayClock`, `lib/lock_guard.dart`). If the app still runs at that mark,
  it locks then; otherwise it locks on return, before anything shows.
- **The app switcher never shows the vault**, whatever this setting: iOS covers the
  window whenever the app is not active (AppDelegate); Android hides it from Recents with
  FLAG_SECURE and, on Android 13+, `setRecentsScreenshotEnabled(false)` even when
  screenshots are allowed (MainActivity); on Android 12 and older, FLAG_SECURE is set
  while the app is paused. A test build's test vault shows its Recents preview.
- **Coming back never flashes the vault** (iOS, owner 2026-10-29): Flutter draws nothing
  in the background, so the last frame on screen is still the open vault. The cover
  stays up when the app comes back until Dart has drawn two new frames (the lock screen)
  and calls `uncover` (lib/privacy.dart); 1.5 s at most if Dart never answers.

## A sync finishing behind the lock (0.1.76)

Owner 2026-10-26: "Even if the vault locks, the screen must stay on and the sync must keep
running."

- **Locking in the app** (idle lock, Hold Home, the lock button) while Google Drive or a
  nearby device is moving items: the lock screen shows as always (PIN, Face ID or the
  password to come back) and the sync goes on underneath, its progress on the lock screen
  ("Syncing 40%", cloud or device icon, then "Up to date"). The screen stays on until the
  sync ends.
- **What stays in memory, and who can reach it.** The vault's slot for the app
  (`app/rust/src/slot.rs`, `OPEN` in `vault.rs`) empties at once: every call the screens
  make (list, open, add, settings) answers Locked, and so does one that was waiting on the
  sync when the lock came. The running sync keeps its own handle (`SyncHold`): the
  Master Key and index stay in memory only for that sync, and only that code path can
  use them. When it ends (done, error, Cancel) the handle goes and the key is wiped
  (zeroize on drop), before the screen hears the end. Opening the same vault again while
  it runs hands the held one back (never two copies writing one index).
- **Why that is acceptable.** Nothing new is exposed to someone holding the phone: the
  screen shows no names or items, only a percentage, and the key was already in memory
  for the sync before the lock. The window is bounded by the sync itself and by Cancel.
  Stopping it would have meant starting over (nearby) or a half-done Drive run.
- **Leaving the app is unchanged:** it locks at once and the sync stops (the system
  suspends it anyway), the vault is dropped as the run notices the stop; Google Drive
  continues after the vault opens again, a nearby session must start over. Leaving while
  a sync runs behind the lock does the same. A nearby session still waiting for the other
  device, or for an answer on this screen, stops when the vault locks.

## Secrets on screen

- **Never shown by default.** The Secret Key (Emergency Kit) is masked (`SecretText`):
  always the same 16 dots (the mask does not tell the key's length), a Show button, hidden again after 30 seconds, whenever the
  app leaves the foreground and when the vault locks. The page itself stays under the
  lock screen (opening the vault comes back to it); passwords and PINs typed on such a
  page are cleared on lock (`lib/lock_resume.dart`).
- **Password and key fields are hidden while typed** (`SecretField`), with an eye to
  show them.
- **Note text is hidden in lists** ("Hide note text", on by default; turning it off asks
  for the owner): lists and search show a note's title only, so someone beside you
  cannot read it off the list. Opening a note is done on purpose, so an opened note
  always shows in full (0.1.68; 0.1.67 briefly removed the setting).
- **One-time codes can be hidden in lists** ("Hide codes in lists", Settings → What shows
  on screen; off by default, turning it off again asks for the owner): the Passwords list
  shows dots, a tap still copies the code (2026-12-11). Top Secret Mode never shows codes
  in a list.
- **Password files come in, never go out.** Import passwords reads a CSV export in memory
  and says to delete the file after; Check passwords reads each login on the device and
  keeps only the ids it found. A login's Copy password (menu) reads it only when chosen.
  The Recovery Key as a PDF goes out the same way as the .txt (asked first; on iPhone a
  temporary file deleted after the share sheet).
- **Text files are read in memory.** txt, md, json and other text files open inside the
  app from decrypted bytes, never written to a file; copying from them is wiped like
  any copy (`file_view.dart`, `_textView`).
- **Debug mode is hidden and harmless.** Seven taps on the version in Settings → About,
  with no owner check since it reveals nothing (2026-11-01). It shows technical facts (build, device, biometrics, whether the
  network guard is on, item counts, temporary copies) and can clear temporary copies; it
  never shows keys, PINs, passwords or vault content, and changes no protection.
- **Big files are not loaded whole.** Text previews decrypt only their first 1 MB
  (`item_content_head`); photos decode at screen size; PDFs over 40 MB open from a private
  temporary copy deleted on close, on lock and at start.
- **Thumbnails are blurred** in lists by default, for crowded places (Settings → What
  shows on screen); opening an item shows it clearly. Turning it off asks for the owner.
  The first time the Library shows them, a one-off tip says why.
- **Screen capture.** "Block screenshots" is **off by default** since 0.2.24 (owner
  2026-11-04: a black screenshot looked broken), on by default in Top secret; a stored
  choice wins. On: Android uses FLAG_SECURE; iOS has no official switch, so the app
  window's layer sits inside a secure text field's layer (AppDelegate `applySecure`),
  which iOS leaves out of screenshots and recordings, as banking and dating apps do. The
  24 words, the Secret Key and the device code are blocked whatever the switch, on Android
  and iPhone only: on computers nothing here blocks capture, the words included. Off:
  after a screenshot the app warns that it is in Photos, unencrypted (iOS, and Android 14+
  through `registerScreenCaptureCallback`; Android 13 and older cannot tell). While the
  screen is recorded or mirrored, iOS covers the app (page colour and dial). Turning the
  switch off asks for the owner. A test build's test vault allows screenshots always.
- **Links in notes ask first, and only reach the web** (0.1.67). A web address in a
  note (`http://`, `https://`, `www.`; `lib/note_format.dart`) is underlined and does
  nothing until tapped; the tap opens a card naming the host and the full address, with
  Cancel and Open (`confirmOpenLink`). An international host is shown in its punycode
  form (`bücher.de` → `xn--bcher-kva.de`, RFC 3492 in Dart), so a look-alike with a
  Cyrillic letter cannot pass for the real site. Only http and https with a host ever
  leave the app, as plain ASCII; `javascript:`, `file:`, `intent:`, `data:` and app
  schemes are refused in Dart (`safeLink`) and again natively (`openExternal` on the
  `cozysafe/privacy` channel, `MainActivity.kt` and `AppDelegate.swift`; Android also
  limits it to browsable apps). Our own pages keep their own door (`openUrl`,
  `https://safe.cozypi.com` only). The app fetches nothing for a link (no previews, no
  network); leaving for the browser gives the same 60 seconds before the vault locks as
  the share sheet.
- PINs show as dots only, one per digit, no count of the remaining digits.
- **Copied secrets are wiped:** anything copied out, from the menu or with the keyboard
  (`copyAwareMenu`, `CopyAware`, `LockGuard.copied`), is removed from
  the clipboard after 60 seconds and when the vault locks, if the clipboard still holds
  it (something copied since is left alone). On Android an app that is not in front is
  shown an empty clipboard, and the vault locks as the app leaves: the compare never
  matched and the text stayed for good (fixed 0.3.1). There the clipboard is emptied as
  it is (`clearClipboard` in `MainActivity.kt`): what it holds cannot be known, so
  something copied in another app in that minute goes with it. If that fails, the wipe
  is done, with the compare, when the app is in front again. A password copied
  afterwards is not touched by that wipe (`LockGuard.replaced`).
- **A copied password, code or recovery code is the exception** (ADR 0009): it has to
  outlive the lock, which happens as soon as the person switches to the app that asks
  for it. It goes through `SecureClipboard` instead: the system forgets it after 90
  seconds by default (Settings: 30 s, 90 s, 3 min, never; Top Secret fixed at 90 s);
  iPhone and Mac keep it on this device only (no Universal Clipboard), the Mac marks it
  concealed and transient for clipboard managers, Android marks it sensitive and clears
  it on time even in the background. If Android ends the process before that, nothing
  in memory is left to do it, so since 0.3.1 a note is kept on the phone (the time
  only, never the text: `SecureClipboard.kt`, a private preference): the next time the
  app is in front, the time left is waited out or, if it is past, the clipboard is
  cleared when it still holds the app's own copy. Until the app is opened again the
  password stays on the clipboard: nothing of the app is running to remove it.
  On Windows (2026-12) the copy carries `ExcludeClipboardContentFromMonitorProcessing`,
  `CanIncludeInClipboardHistory` 0 and `CanUploadToCloudClipboard` 0
  (`flutter_window.cpp`): not in Win+V, not on other devices, not in managers that
  respect them. On Linux there is no such rule: the copy carries
  `x-kde-passwordManagerHint` (`my_application.cc`), which KDE's and some other clipboard
  managers follow and others ignore. On both, a timer in the app clears it: an app closed
  before that leaves it there.
  The editor's own fields copy the same way, never to the plain clipboard.
- **Secure items** (ADR 0009): passwords and recovery codes are masked (always the same
  dots), revealed one tap at a time, hidden again after 30 seconds, when the app leaves
  the foreground and on lock; one-time codes show, as in any authenticator, since they
  expire. Lists show only the account and the site, and a one-time code's row its code
  (read by that row while on screen, dropped on lock; not in Top Secret Mode). Their content is read through
  `entry_json` alone: Rust refuses `item_content`, `export_item` and `history_content`
  for them, so no viewer, share or export can reach a password, whatever a screen asks.
  Items of a kind from a newer version are refused the same way.
- `test/secret_test.dart` checks the hiding.

## How strong is it? Compared with a Bitcoin wallet

What an attacker needs, as the code stands (2026-10-21, reviewed 2026-11-14). "Recovery Key" is the Secret
Key as people see it (it was the Emergency Kit); "vault password" was the backup password.

| | Bitcoin, 12 words | Bitcoin, 24 words | Cozy Safe |
|---|---|---|---|
| Random key | 128 bits | 256 bits | 256 bits as 24 BIP39 words |
| Opens with | the words alone | the words alone | Recovery Key **and** vault password **and** the files |
| Cost per guess | low (PBKDF2, 2048 rounds) | low | Argon2id, 128 MiB × 3 passes on phones (512 MiB on computers) |
| Extra password | optional ("25th word") | optional | mandatory: 12+ characters (or 4 words), 5+ different characters, not a common password |

By case:

- **Nothing in hand:** both out of reach (2¹²⁸ or more).
- **The words / the Recovery Key leak** (someone reads the paper): a Bitcoin wallet is
  emptied at once; a Cozy Safe vault still needs the vault password, each guess costing
  an Argon2id run.
- **A backup file leaks** (from a cloud folder): without the Recovery Key it cannot be
  attacked at all (2¹²⁸).
- **Recovery Key and backup both leak:** only the password remains; a password at the
  minimum score is our estimate of weeks to years for one machine (not measured).
- **The 24 words in iCloud Keychain** (iPhone; offered when a vault is made, on by
  default for an everyday vault since 2026-11-05, "security first, not to the
  extreme"): a copy of the Recovery Key as a synchronizable keychain item
  (`lib/key_backup.dart`), end-to-end encrypted by Apple. It trades the two independent
  secrets for one plus the Apple account: whoever takes the account has the words and
  still needs the vault password. One item per set of words (`secret-key.<4 hex
  fingerprint>`, ADR 0008), holding the key and the codes of the vaults using it, so
  several vaults or sets never overwrite each other; a restore picks the set that fits.
  Since 1.0.8 it also holds each vault's icon and colour by its code, so the restore shows
  the badge beside the code (vaults have no name): one more small fact for whoever takes
  the account, who already has the words.
  Turning it on or off in Settings asks for the owner. Off deletes the copy for every
  device on the account, and it may be the only place the words are: since 0.3.1 a card
  says so first and offers Check your 24 words (it went on one tap of the switch, with
  no owner check). A new Recovery Key replaces it. **Never for a Top secret vault**: none is offered, the
  switch is hidden, a Top secret vault never shares a set that has a copy (it gets its
  own), and every opening of a Top secret vault takes its set's copy out, whatever this
  device remembers of it. The app says "off" only once nothing is found there; a removal
  that could not be confirmed (offline) is tried again at the next openings, and in
  Settings the switch stays on with a message. The PIN's device key
  never goes there.
- **The 24 words in Google Block Store** (Android, same rules): the same copy kept by
  Google Block Store (`BlockStore.kt`, one entry per set) with cloud backup, and only
  when Google says it is end-to-end encrypted (the phone has a screen lock); otherwise
  nothing is kept, and the new vault screen asks for the four words instead. Same trade
  with the Google account; on a phone signed in to that account, restoring offers the
  words behind a button (never filled in unasked; with several sets, the person picks).
- **The vault password in the system's password manager** (2026-11-05, ADR 0008): the
  new vault and change password screens mark their fields for AutoFill, so iOS
  (Passwords, through `webcredentials:cozypi.com`) and Android (Google Password Manager)
  can suggest a strong password and keep it under the vault's code (`Cozy Safe
  7F3A-9K2Q`); the unlock screen offers the kept ones and never saves. Not for a Top
  secret vault (no AutoFill hints, nothing saved). With both the words and the
  password in one account, that account plus a copy of the vault (the device or a
  backup) opens it: the trade for never losing a vault, written here so it is chosen
  knowingly.
- **The four words typed back can be skipped** (everyday vaults, 2026-11-05), after a
  card saying a word written wrong loses the vault on another phone; a tip reminds once
  on a later open, and Settings → Check your 24 words clears it. With the cloud copy the
  check is still offered and Skip goes on without the card or the reminder (2026-11-18).
  A Top secret vault always types them back.
- **The error log** (Settings → Report a problem) keeps the last 200 failures as a time,
  a place and a fixed code (`drive-full`, `io-timed-out`), in a plain file beside the
  preferences: no names, content, keys, paths or network data, so it can be copied into
  a message. The core notes its codes (`api/errors.rs`), Dart reduces every word to
  letters, digits and '-' before writing (`error_log.dart`).
- **No PIN** (since 2026-10-28, decisions): the vault opens with Face ID / Touch ID /
  fingerprint, held by the device's chip (`biometryCurrentSet`), or with the vault
  password. The PIN that came before was the weakest way in: 6 digits, and on an
  unlocked phone under full control (root, jailbreak, forensic tools) the chip could be
  asked once for the device key and every PIN tried off the phone, since the wait and
  the wipe after wrong tries were kept by the app. PINs of vaults with a password are
  removed at the lock screen (`forget_pins_with_password`), and the device key with the
  last one. A vault made with only a PIN keeps it until it gets a password. Wrong vault
  passwords still wait (9 free tries of 8 characters or more, the wait starting at the
  10th, then growing), on a clock the phone's date cannot move. One count for every page
  that takes the password: the lock screen, the Recovery Key, Delete vault and, since
  2026-11-14, Settings → Check your 24 words and password (it tried passwords with no
  count: with the vault open, the password could be guessed there for free), and since
  0.3.1 the new Recovery Key page, which asks for the password again after a lock or
  for another vault's (`change_key.dart`; the same hole).
- **What else says whether a password is right** (2026-12). A restored vault, a new one
  or a changed password may not use one that opens another vault here, and the app says
  so: that was an answer with no count and no wait, reached from the lock screen's menu
  with any file. Now a restore first opens what it brought with its own words and
  password, and only then are the vaults here compared, as one try of the same count,
  taken before the answer (`lib/password_tries.dart`); a clash takes the restore back. A
  restore on a device with no vault counts nothing. Restore on the lock screen asks for
  the phone's owner first, like Vaults and New vault (a device with no screen lock has
  nothing to ask).
- **Whose opening clears the count** (2026-12). It is one count for all vaults, since a
  guess is aimed at all of them. Any opening used to clear it, so a vault of one's own
  restored here gave 9 free guesses each time. Now the vaults that were here before clear
  it, and so does Face ID or a fingerprint; a vault added later clears it at most once an
  hour of the app's use, until one of those opens and takes it in
  (`PinStore.opened`). A vault opened every day, either way, is never locked out by its
  owner's old misses. A count the keystore cannot read is never written over.
- **A password tried while it is typed counts** (2026-11-14). The lock screen opens on
  the right password without Enter, so it tries what is typed after a pause. A miss is
  not counted while the person goes on typing from it (a long password typed slowly must
  not lock its owner out on its own beginnings), only once the text is left for another.
  That pending miss lived in memory only: closing the app after each one made every
  guess free. Now a mark is written before the try (`PinStore.quietTryOut`; that a try
  is out, never its text) and a mark left behind is counted as one wrong password by the
  next lock screen. The wait itself shows on the lock screen while it lasts, counting
  down, not only when a password is entered into it.

Compared with a hardware wallet (Ledger, Trezor): the same 24 BIP39 words once the
Recovery Key is 256-bit. A hardware wallet keeps its key inside a secure chip that never
lets it out, which a phone app cannot match; but its 24 words alone empty the wallet,
while the Recovery Key alone opens nothing without the vault password.

In short: the key alone is as strong as a 24-word wallet; the whole scheme is harder to
break than a Bitcoin wallet, because two independent secrets are needed and guessing the
password is deliberately expensive.

## Passwords (2026-10-25, rule changed 2026-10-31)

A new password (new vault, setting or changing one) is checked as NIST SP 800-63B rev 4
(section 3.1.1.2) asks: at least 12 characters (a phrase of 4 words always is); at least
5 different characters, upper and lower case counted as one (owner 2026-10-31: a long run
of one or two characters is not a password); and not one of the 100,000 most common passwords (a bundled list, compared case-insensitively,
also after removing a short run of digits or symbols at the end and undoing simple
leetspeak such as 0→o, 3→e, @→a, $→s). Until 2026-10-31 it was 8 characters plus a
zxcvbn score of 3 or a phrase of 4 words; zxcvbn went with the Top secret rule (it alone
brought 25 crates), and the owner chose the simpler rule: longer instead of scored.
The strength bars follow the same rule (refused: one bar; accepted: three; 16
characters or 5 words: four). Wrong passwords of 8 characters or more still count
towards the unlock wait, as before. The app says why a password is refused and suggests 4 random words
(it no longer fills them in itself: owner 2026-10-29). A password already in use is never checked when
unlocking: no vault gets locked out. Details in [ADR 0001](adr/0001-encryption.md).

## What is on disk, and what is not

- **Sealed:** item names, kinds, tags, note text and file contents (each item's record
  and blobs, XChaCha20-Poly1305).
- **In the clear in `vault.db`** (the SQLite index, `core/cs-core/src/db.rs`): each
  item's id, when it was created, modified and deleted (ms), and its size. The files on
  disk show times and sizes anyway.
- **Version history** (`history/` beside `items/`, `core/cs-core/src/history.rs`): an
  item's older records, sealed exactly as they were, and its older content, encrypted as
  it was. File names hold only a time and random revision ids. Local only: never synced,
  never in backups. Deleting an item for good deletes its history; Settings → Version
  history clears it all or turns it off (off erases every earlier version at once,
  and asks first since 0.3.1). Until then, an older version of a note stays
  readable by whoever opens the vault, as the item itself is.
- **Not built:** size padding (Padmé), so sizes are exact within a few bytes; a
  monotonic header revision against rollback; locked memory (`mlock`). Keys are wiped
  from memory when dropped (`zeroize`), but may be paged out before that.
- **Key changes:** changing the password or the Recovery Key re-wraps only the vault's
  Master Key. Items are not re-encrypted; rotating item keys is planned.
- **The Secret Key fingerprint** in `library.json`, cloud locks and backups is 16 bits
  (4 hex characters; older 16-hex values are compared by their first 4). It only tells a
  wrong Recovery Key from a wrong password and is never used to unlock.
- **Argon2 cost** is fixed per library (128 MiB × 3 passes on phones, 512 MiB × 3 passes,
  4 lanes on computers). A library, sync lock or backup naming less than the phone floor
  is refused, so a tampered file cannot make guessing cheaper.

## How the 24 words leave the app (2026-10-30, changed 2026-11-02)

From 2026-10-30 the words never left the screen (owner: "never written to disk,
absolutely"). On 2026-11-02 the owner turned Copy, Save to a file and Open file back on:
copying 24 words by hand was too much (`lib/words_export.dart`, `wordsExport`, on unless
built with `--dart-define=WORDS_EXPORT=false`). The cost is accepted: the clipboard is a
disk in practice (Android keyboards keep a history, an iPhone hands it to a nearby Mac;
the app empties it after 60 s and on lock, and since 2026-11-14 copies the words as it
copies a password, `SecureClipboard`: marked sensitive on Android, this device only and
expiring by itself on iPhone and Mac, out of the clipboard history on Windows, for 60 s whatever the setting for passwords says), and a saved file or the share sheet puts the
words where the app can never wipe them (Notes, Drive, a chat). The words alone open
nothing: the vault password is needed as well. The copy in the iCloud Keychain / Google
Block Store was kept off then; it is offered when a vault is made since 2026-11-05. The pages that show the words stay on and keep the vault from locking
for 3 minutes after the last touch, and on Android and iPhone block screenshots and
recordings whatever Settings says (`widgets/words_awake.dart`); on a computer they do not. The word typed back to confirm is kept out
of the keyboard's learning. `test/words_export_test.dart` fails if a new way out is not
behind the switch.

Not covered by that switch: the copy of the words in iCloud Keychain / Google Block
Store (above, on by default for an everyday vault since 2026-11-05); it is the system's
encrypted store, not a file.

## Filling passwords into other apps (Android 2026-12-20, iOS 2026-12-21)

- The Autofill service never opens a vault: it finds the username and password fields and
  offers one line. The vault opens only in AutofillActivity, with the fingerprint, in its
  own process, with screenshots blocked and out of recent apps.
- Only the login the person taps is decrypted and handed to Android to fill; the vault
  locks at once. Leaving the page locks it too.
- A web site is trusted only from a known browser; for any other app the login list is
  headed by the app's package name, so a look-alike app cannot have a bank's login offered
  as "for this site".
- Top Secret vaults fill too: the fingerprint is asked every time and only the picked login
  is read, so Top Secret Mode (which limits what the app decodes) changes nothing here. Each
  vault can be left out.
- Saving: the service only reads the form; the login sent goes to AutofillActivity in the
  extras of an immutable PendingIntent to our own unexported activity (held by Android until
  Save is tapped, gone if it is not). Nothing is written before the fingerprint opens a
  vault, and the vault locks as soon as the login is written or the page is left. A form of
  Cozy Safe itself is never offered for saving.
- iOS: the AutoFill extension opens the vault only with the Face ID key (read from the
  keychain with Face ID asked by iOS) and decrypts only the picked login. For that, the vault
  files live in the App Group container shared by the app and its extension, and the Face ID
  key in the group's keychain access group; no other app can reach either. Keyboard
  suggestions hand iOS each login's site and account name (never the password); they can be
  turned off, and are cleared when a vault is left out of filling.
- Passkeys: made only after Face ID or the fingerprint opens the vault; the private key is
  made and kept by the Rust core in the login's encrypted document and never handed to the
  app's other code. Signing in also needs the unlock every time. On Android, a request from
  an app that is not a browser carries that app's own origin, so a look-alike app cannot
  sign in to the real site with your passkey. The site, account name and passkey ids are
  shown by the system before the vault opens (as for passwords' suggestions).
- Verification codes (iOS 18): filled only after Face ID, one at a time; the code is
  worked out inside the Rust core, which never hands the secret out. iOS's suggestion list
  holds the site and the login's name for logins with a code, never the code.
- Saving passwords (iOS 26.2): iOS hands the form's account and password to the extension
  only when the person picks Cozy Safe; nothing is written before Face ID opens the vault,
  and the password goes straight into the Rust core, which encrypts it like any edit. Only
  the site and account name go to iOS's suggestion list afterwards.

## Things from outside, and temporary files (2026-10-30)

Every byte that comes from outside is hostile: a photo, video, PDF or any file the
person imports. A decoder is where a phone gets taken over (libwebp 2023, FORCEDENTRY
2021). Review of 2026-10-30, and what is done:

- **Temporary folder:** the app's own (phones and the Mac give each app one; on Windows
  and Linux the app keeps `tmp/` beside the vault, user-only, as the system one is shared
  between programs: `lib/temp_files.dart`). It is emptied at start, before anything
  else, and when the vault locks. Before, only a video's playback copy was swept, and a
  crash during an import, a share or a backup left plain copies behind. On an iPhone
  that folder is `Library/Caches`; the app's other temporary folder, `tmp/`, is swept
  with it since 2026-11-14 (the camera writes a video there while it records, and a file
  picker puts the copy it hands over there). A file the 24 words are read from is deleted
  as soon as it is read, on phones (the picker's copy, never the person's own file).
- **A photo from the app's camera** (1.0.9). The camera now writes its JPEG to the
  app's private temporary folder, which is encrypted into the vault and deleted at once
  (a 1080p frame from the preview, kept in memory, was too soft). It is the same path a
  video already took, and the sweep above covers a crash in between. A Top secret vault
  still takes the frame from memory, so nothing of it is ever written in the clear.
- **A recording or video that could not be encrypted** (no space left, most often;
  0.3.1). A voice recording and a video are plain files in that folder while they are
  made, encrypted and deleted when they stop. When encrypting failed, the file was
  deleted with the error and the take was gone. Now it stays there while a card says
  what failed, with Try Again and Discard (`lib/widgets/take_kept.dart`), and is
  deleted once saved or discarded. It never outlives the session: the vault locking
  closes the card and empties the folder (as does the next start), and the card says
  that locking or leaving loses it. A recording stopped by the lock itself that cannot
  be encrypted is deleted as before: nobody is there to ask, and a plain file is not
  kept under a locked vault.
- **Photos decode at screen size.** An Android HEIC is decoded by the system at most to
  the screen's longer side (1024–3000 px), not 4096 (a ~50 MB bitmap); the viewer reads
  ahead one photo each side, not two. At most 800 thumbnails stay in memory; Flutter's
  picture cache is 64 MB.
- **QR codes for two-factor setup (0.2.30)** are read in memory by the system's own
  readers on Apple devices (iPhone: AVFoundation for the camera, Vision for a picture,
  at most 64 MB; Mac: Vision, at most 64 MB) and on Android by the app's own Rust decoder
  (rqrr, already used to pair devices), on the camera's luminance plane or a picture the
  system decodes at most 2000 px on its longer side, from at most 64 MB, turned to grey
  in memory. No frame or picture is written to a
  file, kept, copied into the vault or logged; only the code's text comes back, and only
  an `otpauth://totp/` link is taken ([ADR 0009](adr/0009-secure-items.md)). In Top
  Secret Mode only the camera and Paste are offered: no picture is taken from the
  library.
- **Not done yet (proposed, waiting for the owner):** a file's kind is taken from its
  name and the picker, not its first bytes; there is no limit on pixels or file size
  before a decoder runs; a PDF (PDFium) and a video start as soon as the item is touched;
  imported photos are decoded by the system (ImageIO, Android ImageDecoder) at import.
  Proposed: two kinds of vault, one that never decodes anything (keys, passwords,
  words) and one for photos and files, behind a restart of the app between them.
  **Decided (owner 2026-10-30): Top secret and Private have nothing to do with each
  other.** Going from one to the other, either way, restarts the app and wipes every
  temporary file first; nothing is shared between them (no key, no cache, no state in
  memory). The Top secret core uses only audited cryptography and SQLite
  ([supply-chain.md](supply-chain.md#top-secret-means-top-secret-owner-2026-10-30-absolute)).
  **Replaced (owner 2026-10-31): one vault with Top Secret Mode**
  ([ADR 0006](adr/0006-top-secret-mode.md)). In the mode nothing inside the vault is
  decoded and nothing is taken from the photo library; Rust refuses thumbnails, the
  content of anything but notes, and thumbnails made from outside data. Turning it on or
  off asks for the owner and restarts the app.

## Files at rest on an iPhone (2026-11-02)

On top of the vault's own encryption, iOS Data Protection locks the app's files with the
phone's own key (`AppDelegate.protectFiles`). The vaults (Application Support) are
*complete unless open*: once the phone locks, no file can be opened until it is unlocked
again, except those already open (the index, a file a sync is writing), so a sync that
finishes in the background still can; new files can still be made. Temporary decrypted
copies (tmp, Caches) are *complete*: unreadable as soon as the phone locks. Files made
before 0.2.10 get it once at start; folders get it at every start. Android has no such
per-file class; its file-based encryption locks app data until the first unlock.

## OS backups

The library is kept out of the system's own backups (2026-10-25). iOS: the library
folder (Application Support) is marked excluded from iCloud and iTunes backup
(`NSURLIsExcludedFromBackupKey`, set at start). Android: `allowBackup="false"`, plus
`dataExtractionRules` (Android 12 and later) and `fullBackupContent` that exclude
everything, so neither cloud backup nor device-to-device transfer copies it. The files
are sealed, but a cloud copy would outlive a deleted vault and be one more place to
attack. Moving a vault is done by the app's own backup file or sync.

## Syncing with a nearby device

(Details: [ADR 0003](adr/0003-sync.md), "P2P security".)

- **Nothing connects on its own.** The person opens Sync → Local network and taps Sync
  with your vault on another device or Set up a new device; that tap is the allowing (owner
  2026-11-03: a card asking again after it was "too many questions"). The wait ends
  after 5 minutes or when the page closes.
- **Set up a new device asks who is holding the phone, then for the new device's code**
  (0.3.1). Face ID, fingerprint or passcode every time before the 2-minute wait starts
  (it can end with the 24 words leaving the device). The new device shows 8 digits; the
  person types them on the old device, which compares them itself: 3 tries, then it
  closes. Then the old device shows 4 digits, typed and compared on the new one (1.1.21),
  so the new device knows it too is talking to the device in the person's hands; only
  after that is the vault password typed and sent (3 tries). A
  device on the Wi-Fi that merely says it is the new one gets nothing: no one types its
  code. Up to 0.3.0 the code was typed and checked on the new device, and the old one
  believed it; from 0.3.1 to 1.1.8 the new device believed whoever said its code matched,
  and could be made to send a stranger the password ([ADR 0003](adr/0003-sync.md), point 11).
- **Both people confirm, comparing a number** (0.1.73), like Bluetooth pairing: both
  screens ask "Sync with iPhone 15 Pro Max?" next to the same 3-digit number, and nothing
  is served until both tapped Sync; Cancel on either stops both. Strangers are already
  kept out by the vault's key (they can neither find this device nor finish a
  handshake); the number makes sure the person syncs with the device they mean, when
  several hold the vault.
- **Names only after the proof.** A device's name (its model, never the name its owner
  gave it) crosses only inside the sealed channel, after both proved the vault; a probe's
  answer holds no name and no stable id. Names from the other device are cleaned before
  they are shown or logged.
- **A new phone restoring** (24 words and password only) finds a device waiting on its
  nearby screen; nothing is sent before the person there taps Allow (same number on both
  screens). Then it gets only the vault's lock, and must prove it opened it (a key
  confirmation from the Master Key over this session) before a single item is served. A
  wrong password stops both devices with the lock alone sent.

## Google sign-in on computers

(Details: [ADR 0003](adr/0003-sync.md), "Sign-in on computers".) macOS, Windows and Linux
sign in to Google Drive through the browser, not Google's SDK:

- **Loopback only.** The redirect listener binds `127.0.0.1` (never `0.0.0.0` or the
  Wi-Fi address), at a port the system picks; it answers one redirect and closes, and
  gives up after 5 minutes. Other requests on it (a favicon, an idle connection) get
  nothing useful.
- **The code is bound to this app run.** PKCE (S256, 64-character verifier) means a code
  seen by another program on the computer cannot be exchanged without the verifier; the
  random `state` is compared in constant time, so a redirect the app did not start is
  refused.
- **Only Google's sign-in page opens**, checked in Dart and again natively on macOS.
- **Tokens stay out of sight.** The refresh token is in the system's secure store
  (Keychain, Credential Manager, libsecret), the access token in memory only; neither
  codes nor tokens are logged (the error log keeps fixed codes such as `state-mismatch`,
  `token-400`). Remove account revokes the grant at Google and deletes the token.
- **The desktop client secret is not a secret** (it ships in the app, as Google expects
  for installed apps); PKCE and the loopback redirect are what protect the sign-in. The
  scope is still `drive.file` only.

## Quantum computers: the rule (owner 2026-11-06)

**Cozy Safe stays safe against a quantum computer, including one built years after the
data was taken.** Someone can record today what leaves a device (a backup, a sync, a
Wi-Fi session) and break it later ("harvest now, decrypt later"), so the rule holds for
anything that leaves a device, not only for what is on it.

1. **Symmetric keys are 256-bit.** Grover's algorithm halves their strength; 256 bits
   leaves about 128. No 128-bit key protects anything new.
2. **Every public-key step is hybrid: classical and post-quantum together, both must
   hold.** Key exchange or sealing: ML-KEM-768 with X25519 (X-Wing). Signatures:
   ML-DSA-65 with Ed25519. Classical alone (X25519, Ed25519, ECDSA, RSA) is never enough
   on its own; post-quantum alone is not either (the lattice schemes are young).
3. **Prefer no public key at all.** Keys derived from a secret both sides already hold
   (the Master Key, the 24 words, by HKDF) need no exchange and have nothing for Shor's
   algorithm to break.
4. **A new feature that exchanges keys, signs or seals** (sharing between vaults,
   adding a device, talking to another person) is designed hybrid from its first
   version, and gets a row in the table below and in docs/cryptography.md.
5. **A gap is written down, not hidden**: the table says what is not yet hybrid and
   what crosses it, until it is fixed.

Where things stand ([details](cryptography.md#post-quantum-status)):

| Part | How | Quantum-safe |
|---|---|---|
| Vault content, records, keys | XChaCha20-Poly1305, HKDF-SHA256, Argon2id, 256-bit keys | Yes (symmetric) |
| The 24 words | 256-bit secret | Yes (about 128-bit against Grover) |
| Password guessing | Argon2id, 128 MiB per try | Yes (not realistic inside a quantum computer) |
| Sync between devices that hold the vault (nearby, Google Drive) | keys from the Master Key by HKDF; content sealed before it leaves | Yes |
| Vault identity (ADR 0008) | Ed25519 + ML-DSA-65, X-Wing | Yes (hybrid) |
| Adding a new device on the Wi-Fi | X-Wing (ML-KEM-768 + X25519) with a commitment and two codes, the new device's typed on the old one and the old one's on the new ([ADR 0010](adr/0010-post-quantum-device-add.md)); X25519 alone until 0.2.27 | Yes (hybrid) since 0.2.28 |
| HTTPS to Google Drive | TLS 1.3, classical key exchange (`rustls` + `ring`) | Content: yes (sealed before it leaves). The OAuth tokens: no. The hybrid X25519MLKEM768 group needs `rustls`' `aws-lc-rs` provider; the app uses `ring`, which has none |
| Face ID / fingerprint wraps | Secure Enclave / Keystore, never leave the device | Not exposed |

How this compares with a Bitcoin wallet: [above](#how-strong-is-it-compared-with-a-bitcoin-wallet).
Bitcoin signs with elliptic curves alone, so exposed public keys are at risk; Cozy Safe
has no such part.
