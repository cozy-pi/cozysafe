import AuthenticationServices
import Flutter
import ImageIO
import Photos
import QuickLook
import PhotosUI
import Security
import UIKit
import UniformTypeIdentifiers
import Vision

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  /// Covers the window while the app is not active, so the app switcher snapshot
  /// shows the dial on the page colour (white or black, as the phone is set) instead of
  /// what was on screen.
  private var covers: [ObjectIdentifier: UIView] = [:]
  /// When the app last asked iOS to turn on AutoFill ("turnOn", lib/autofill.dart).
  private var lastTurnOnAsk = Date.distantPast
  /// Set by Dart while the Face ID prompt is up: the prompt makes the app inactive, and a
  /// cover then would hide the vault opening (lib/privacy.dart).
  private var coverSuspended = false
  /// Covers while the screen is recorded or mirrored (iOS cannot block that, but the app
  /// can see it and hide its content for as long as it lasts).
  private var captureCovers: [ObjectIdentifier: UIView] = [:]
  private var privacyChannel: FlutterMethodChannel?
  /// Extra time to finish a sync if the person leaves the app mid-way (cozysafe/awake).
  private var awakeTask: UIBackgroundTaskIdentifier = .invalid
  /// "Block screenshots" (Settings, on by default). iOS has no switch for it; like banking
  /// and dating apps, the window's layer is moved inside a secure text field's, which the
  /// system leaves out of screenshots and recordings (they come out black). Undocumented:
  /// if it ever stops working, the capture cover and the screenshot warning still stand.
  private var secureOn = true
  private var secureFields: [ObjectIdentifier: UITextField] = [:]

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    let center = NotificationCenter.default
    center.addObserver(self, selector: #selector(sceneWillDeactivate(_:)),
                       name: UIScene.willDeactivateNotification, object: nil)
    center.addObserver(self, selector: #selector(sceneDidEnterBackground(_:)),
                       name: UIScene.didEnterBackgroundNotification, object: nil)
    center.addObserver(self, selector: #selector(sceneDidActivate(_:)),
                       name: UIScene.didActivateNotification, object: nil)
    center.addObserver(self, selector: #selector(sceneWillEnterForeground),
                       name: UIScene.willEnterForegroundNotification, object: nil)
    center.addObserver(self, selector: #selector(captureChanged),
                       name: UIScreen.capturedDidChangeNotification, object: nil)
    // iOS cannot stop a screenshot; after one, Dart says where it went (Photos, unencrypted).
    center.addObserver(self, selector: #selector(screenshotTaken),
                       name: UIApplication.userDidTakeScreenshotNotification, object: nil)
    excludeLibraryFromBackup()
    protectFiles()
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  /// The vaults live under Application Support (lib/main.dart). Sealed as they are, they
  /// stay out of iCloud and computer backups: a copy there would outlive a vault deleted
  /// here and be one more place to attack (docs/security.md, OS backups). Set on the
  /// folder at every start, before Dart creates anything in it; what is made inside later
  /// is excluded with it.
  private func excludeLibraryFromBackup() {
    let fm = FileManager.default
    guard var dir = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return }
    try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
    var values = URLResourceValues()
    values.isExcludedFromBackup = true
    try? dir.setResourceValues(values)
  }

  /// iOS Data Protection on the app's files (docs/security.md, "Files at rest"): on top
  /// of the vault's own encryption, the phone's key also locks them once it is locked.
  /// - The vaults (Application Support): complete unless open. A file the app has open
  ///   (the index, a file a sync is writing) stays usable for the sync that finishes in
  ///   the background after the phone locks; any other file cannot be read until it is
  ///   unlocked again, and new files are still made (a sync bringing items in).
  /// - Temporary copies (decrypted, to open in another app; tmp and Caches): complete,
  ///   unreadable as soon as the phone locks.
  /// New files take their folder's class; files made before this version get it once
  /// (`fileProtection` in UserDefaults), and the folders get it at every start.
  private func protectFiles() {
    let fm = FileManager.default
    var plans: [(URL, FileProtectionType)] = []
    if let support = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
      plans.append((support, .completeUnlessOpen))
    }
    if let caches = fm.urls(for: .cachesDirectory, in: .userDomainMask).first {
      plans.append((caches, .complete))
    }
    plans.append((URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true), .complete))
    let done = UserDefaults.standard.integer(forKey: "fileProtection") >= 1
    for (dir, level) in plans {
      try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
      try? fm.setAttributes([.protectionKey: level], ofItemAtPath: dir.path)
      if done { continue }
      // Once: everything already inside, in the background (a vault may hold many files).
      DispatchQueue.global(qos: .utility).async {
        guard let all = fm.enumerator(at: dir, includingPropertiesForKeys: nil) else { return }
        for case let url as URL in all {
          try? fm.setAttributes([.protectionKey: level], ofItemAtPath: url.path)
        }
      }
    }
    if !done { UserDefaults.standard.set(1, forKey: "fileProtection") }
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "CozyPrivacy") {
      registrar.register(TabBarFactory(messenger: registrar.messenger()), withId: "cozysafe/tabbar")
      let channel = FlutterMethodChannel(name: "cozysafe/privacy", binaryMessenger: registrar.messenger())
      privacyChannel = channel
      // The model's id ("iPhone16,2"), for the name nearby sync shows the other device
      // (lib/sync/device_name.dart). Not the device's own name: that needs an entitlement
      // and often holds the owner's name.
      let device = FlutterMethodChannel(name: "cozysafe/device", binaryMessenger: registrar.messenger())
      device.setMethodCallHandler { call, result in
        // The App Group folder shared with the AutoFill extension (lib/app_paths.dart):
        // "group." and this app's bundle id, so Cozy Safe Beta gets its own.
        if call.method == "group" {
          let group = "group." + (Bundle.main.bundleIdentifier ?? "")
          guard let dir = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) else {
            return result(nil)
          }
          return result(["id": group, "dir": dir.path])
        }
        guard call.method == "model" else { return result(FlutterMethodNotImplemented) }
        if let simulated = ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] {
          return result(simulated)
        }
        var info = utsname()
        uname(&info)
        let id = withUnsafeBytes(of: &info.machine) { raw in
          String(decoding: raw.prefix(while: { $0 != 0 }), as: UTF8.self)
        }
        result(id)
      }
      // The PIN's device key wrapped by a key in the Secure Enclave (lib/hw_key.dart).
      let hwkey = FlutterMethodChannel(name: "cozysafe/hwkey", binaryMessenger: registrar.messenger())
      hwkey.setMethodCallHandler { call, result in
        let bytes = ((call.arguments as? [String: Any])?["bytes"] as? FlutterStandardTypedData)?.data
        switch call.method {
        case "wrap": result(bytes.flatMap(HwKey.wrap).map { FlutterStandardTypedData(bytes: $0) })
        case "unwrap": result(bytes.flatMap(HwKey.unwrap).map { FlutterStandardTypedData(bytes: $0) })
        default: result(FlutterMethodNotImplemented)
        }
      }
      // While a sync runs (lib/sync/awake.dart): the screen stays on, and if the person
      // still leaves the app, iOS lends it some time to finish the item under way.
      let awake = FlutterMethodChannel(name: "cozysafe/awake", binaryMessenger: registrar.messenger())
      awake.setMethodCallHandler { [weak self] call, result in
        guard let self else { return result(nil) }
        // "progress" feeds Android's notification; iOS has no long background work to show.
        if call.method == "progress" { return result(nil) }
        guard call.method == "set" else { return result(FlutterMethodNotImplemented) }
        let on = (call.arguments as? Bool) ?? false
        UIApplication.shared.isIdleTimerDisabled = on
        if on, self.awakeTask == .invalid {
          self.awakeTask = UIApplication.shared.beginBackgroundTask(withName: "sync") { [weak self] in
            guard let self, self.awakeTask != .invalid else { return }
            UIApplication.shared.endBackgroundTask(self.awakeTask)
            self.awakeTask = .invalid
          }
        } else if !on, self.awakeTask != .invalid {
          UIApplication.shared.endBackgroundTask(self.awakeTask)
          self.awakeTask = .invalid
        }
        result(nil)
      }
      // Thumbnails for imported photos, made by ImageIO at the small size directly (it
      // reads only what it needs of a HEIC or JPEG), several at once off the main thread
      // (lib/screens/file_view.dart imageThumbnail). The JPEG goes back to Dart, sealed there.
      let media = FlutterMethodChannel(name: "cozysafe/media", binaryMessenger: registrar.messenger())
      media.setMethodCallHandler { call, result in
        guard call.method == "thumbnail", let args = call.arguments as? [String: Any],
              let path = args["path"] as? String else { return result(FlutterMethodNotImplemented) }
        let side = args["shortSide"] as? Int ?? 320
        DispatchQueue.global(qos: .userInitiated).async {
          let data = Thumbnails.jpeg(path: path, shortSide: side)
          DispatchQueue.main.async { result(data.map { FlutterStandardTypedData(bytes: $0) }) }
        }
      }
      let open = FlutterMethodChannel(name: "cozysafe/open", binaryMessenger: registrar.messenger())
      open.setMethodCallHandler { [weak self] call, result in
        guard let self else { return result(FlutterMethodNotImplemented) }
        // The vault locks (lib/screens/file_view.dart, closeOpened): what shows a
        // decrypted copy comes down before the copy is removed.
        if call.method == "close" {
          self.closeOpen()
          return result(nil)
        }
        guard call.method == "openWith", let args = call.arguments as? [String: Any],
              let path = args["path"] as? String else { return result(FlutterMethodNotImplemented) }
        self.openWith(path: path, result: result)
      }
      let originals = FlutterMethodChannel(name: "cozysafe/originals", binaryMessenger: registrar.messenger())
      originalsChannel = originals
      originals.setMethodCallHandler { [weak self] call, result in
        guard let self else { return result(nil) }
        let args = call.arguments as? [String: Any]
        switch call.method {
        case "pickMedia": self.pickSession = args?["session"] as? Int ?? 0; self.pickMedia(result)
        case "pickFiles": self.pickSession = args?["session"] as? Int ?? 0; self.pickFiles(result)
        case "stopCopy": self.stopCopying(); result(nil)
        case "delete": self.deleteOriginals(args?["ids"] as? [String] ?? [], photos: args?["photos"] as? Bool ?? true, result)
        case "release": self.releaseFiles(); result(nil)
        case "saveToPhotos": self.saveToPhotos(call.arguments as? [[String: Any]] ?? [], result)
        default: result(FlutterMethodNotImplemented)
        }
      }
      // Filling passwords into other apps (lib/autofill.dart): whether Cozy Safe is the
      // password provider in iOS Settings, and that page. The extension (AutoFill/) does
      // the filling; the app only reports and opens.
      let autofill = FlutterMethodChannel(name: "cozysafe/autofill", binaryMessenger: registrar.messenger())
      autofill.setMethodCallHandler { call, result in
        switch call.method {
        case "enabled":
          ASCredentialIdentityStore.shared.getState { state in
            DispatchQueue.main.async { result(state.isEnabled) }
          }
        case "turnOn":
          // iOS 18: the system's own prompt, in the app. It answers nothing to a second
          // request within 10 seconds, so a quick second tap opens Settings instead.
          if #available(iOS 18.0, *), Date().timeIntervalSince(self.lastTurnOnAsk) > 10 {
            self.lastTurnOnAsk = Date()
            ASSettingsHelper.requestToTurnOnCredentialProviderExtension { on in
              DispatchQueue.main.async { result(on) }
            }
          } else if #available(iOS 17.0, *) {
            ASSettingsHelper.openCredentialProviderAppSettings { _ in DispatchQueue.main.async { result(false) } }
          } else {
            if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
            result(false)
          }
        case "openSettings":
          if #available(iOS 17.0, *) {
            ASSettingsHelper.openCredentialProviderAppSettings { _ in DispatchQueue.main.async { result(nil) } }
          } else {
            if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
            result(nil)
          }
        case "hints":
          // The keyboard's suggestions: site and account name only, never a password. An
          // empty list (or hints turned off) clears them.
          // Passkeys too on iOS 17 and later (site, account name, credential id, user
          // handle; never the key), and one-time codes on iOS 18 (site and name only).
          let rows = (call.arguments as? [[String: String]]) ?? []
          let passwords = rows.compactMap { row -> ASPasswordCredentialIdentity? in
            guard row["kind"] == nil, let host = row["host"], let id = row["id"], !host.isEmpty else { return nil }
            return ASPasswordCredentialIdentity(
              serviceIdentifier: ASCredentialServiceIdentifier(identifier: host, type: .domain),
              user: row["user"] ?? "", recordIdentifier: id)
          }
          let store = ASCredentialIdentityStore.shared
          store.getState { state in
            guard state.isEnabled else { return DispatchQueue.main.async { result(nil) } }
            let done: (Bool, Error?) -> Void = { _, _ in DispatchQueue.main.async { result(nil) } }
            if #available(iOS 17.0, *) {
              let passkeys = rows.compactMap { row -> ASPasskeyCredentialIdentity? in
                guard row["kind"] == "passkey", let rp = row["host"], let id = row["id"],
                      let cred = AppDelegate.unBase64url(row["cred"] ?? ""),
                      let handle = AppDelegate.unBase64url(row["handle"] ?? "")
                else { return nil }
                return ASPasskeyCredentialIdentity(
                  relyingPartyIdentifier: rp, userName: row["user"] ?? "", credentialID: cred,
                  userHandle: handle, recordIdentifier: id)
              }
              var codes: [ASCredentialIdentity] = []
              if #available(iOS 18.0, *) {
                codes = rows.compactMap { row -> ASOneTimeCodeCredentialIdentity? in
                  guard row["kind"] == "code", let host = row["host"], let id = row["id"] else { return nil }
                  return ASOneTimeCodeCredentialIdentity(
                    serviceIdentifier: ASCredentialServiceIdentifier(identifier: host, type: .domain),
                    label: row["user"] ?? host, recordIdentifier: id)
                }
              }
              let all: [ASCredentialIdentity] = passwords + passkeys + codes
              if all.isEmpty {
                store.removeAllCredentialIdentities(done)
              } else {
                store.replaceCredentialIdentities(all, completion: done)
              }
            } else if passwords.isEmpty {
              store.removeAllCredentialIdentities(done)
            } else {
              store.replaceCredentialIdentities(with: passwords, completion: done)
            }
          }
        default: result(FlutterMethodNotImplemented)
        }
      }
      // QR codes for 2FA setup (QrCode below); the handler keeps it alive.
      let qr = QrCode(top: { [weak self] in self?.topController })
      let qrChannel = FlutterMethodChannel(name: "cozysafe/qr", binaryMessenger: registrar.messenger())
      qrChannel.setMethodCallHandler { call, result in qr.handle(call, result) }
      // The app's own language, the same value as Settings → Cozy Safe → Language
      // (lib/language.dart). iOS applies it from the next start.
      let language = FlutterMethodChannel(name: "cozysafe/language", binaryMessenger: registrar.messenger())
      language.setMethodCallHandler { call, result in
        let defaults = UserDefaults.standard
        let own = defaults.persistentDomain(forName: Bundle.main.bundleIdentifier ?? "")?["AppleLanguages"] as? [String]
        switch call.method {
        case "get": result(own?.first)
        case "set":
          let tag = (call.arguments as? [String: Any])?["tag"] as? String ?? ""
          if tag.isEmpty {
            defaults.removeObject(forKey: "AppleLanguages")
          } else {
            defaults.set([tag], forKey: "AppleLanguages")
          }
          result(defaults.stringArray(forKey: "AppleLanguages")?.first)
        default: result(FlutterMethodNotImplemented)
        }
      }
      channel.setMethodCallHandler { [weak self] call, result in
        if call.method == "uncover" {
          self?.uncover()
          result(nil)
        } else if call.method == "suspendCover" {
          self?.coverSuspended = (call.arguments as? Bool) ?? false
          result(nil)
        } else if call.method == "openUrl" {
          // Our own pages only (lib/links.dart); the system opens the browser.
          guard let text = call.arguments as? String, let url = URL(string: text),
                url.scheme == "https", url.host == "safe.cozypi.com" else { return result(false) }
          UIApplication.shared.open(url) { ok in result(ok) }
        } else if call.method == "openExternal" {
          // A link tapped in a note, after the person confirmed its host (lib/links.dart,
          // docs/security.md): http or https with a host, nothing else (no file:,
          // javascript: or app schemes).
          guard let text = call.arguments as? String, let url = URL(string: text),
                let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
                let host = url.host, !host.isEmpty else { return result(false) }
          UIApplication.shared.open(url) { ok in result(ok) }
        } else if call.method == "copySecret" {
          // A password or one-time code (lib/entries/secure_clipboard.dart): this device
          // only (no Universal Clipboard), and the system forgets it after `seconds`
          // (0: kept), even with the app closed.
          guard let args = call.arguments as? [String: Any], let text = args["text"] as? String else {
            return result(false)
          }
          let seconds = (args["seconds"] as? NSNumber)?.doubleValue ?? 90
          var options: [UIPasteboard.OptionsKey: Any] = [.localOnly: true]
          if seconds > 0 { options[.expirationDate] = Date().addingTimeInterval(seconds) }
          UIPasteboard.general.setItems([["public.utf8-plain-text": text]], options: options)
          result(true)
        } else if call.method == "liquidGlass" {
          // The system's own bottom bar has Liquid Glass from iOS 26 (lib/widgets/native_bar.dart).
          if #available(iOS 26.0, *) { result(true) } else { result(false) }
        } else if call.method == "setSecure" {
          self?.secureOn = (call.arguments as? Bool) ?? true
          self?.captureChanged()
          self?.applySecure()
          result(nil)
        } else {
          result(FlutterMethodNotImplemented)
        }
      }
    }
  }

  @objc private func sceneWillDeactivate(_ note: Notification) {
    if !coverSuspended { cover(note) }
  }

  /// Leaving the app always covers, even if it left during the Face ID prompt.
  @objc private func sceneDidEnterBackground(_ note: Notification) {
    cover(note)
    if leftAt == nil { leftAt = (Date(), ProcessInfo.processInfo.systemUptime) }
  }

  /// Back after longer than a file may stay open while away (the 60 seconds Dart gives
  /// "Open with", lib/lock_guard.dart): Quick Look or the share sheet showing a decrypted
  /// copy comes down here, under the cover, without waiting for Dart to lock. Either
  /// clock saying so is enough: the date can be set back, and the other one stops while
  /// the phone sleeps.
  @objc private func sceneWillEnterForeground() {
    guard let left = leftAt else { return }
    leftAt = nil
    let gone = max(Date().timeIntervalSince(left.0), ProcessInfo.processInfo.systemUptime - left.1)
    if gone >= 60 || gone < 0 { closeOpen() }
  }

  private func cover(_ note: Notification) {
    guard let scene = note.object as? UIWindowScene,
          let window = scene.windows.first(where: { $0.isKeyWindow }) ?? scene.windows.first,
          covers[ObjectIdentifier(scene)] == nil else { return }
    let cover = UIView(frame: window.bounds)
    cover.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    cover.backgroundColor = .systemBackground // white, or black in dark mode, like the app
    let dial = UIImageView(image: UIImage(named: "LaunchImage"))
    dial.center = CGPoint(x: cover.bounds.midX, y: cover.bounds.midY)
    dial.autoresizingMask = [.flexibleLeftMargin, .flexibleRightMargin, .flexibleTopMargin, .flexibleBottomMargin]
    cover.addSubview(dial)
    window.addSubview(cover)
    covers[ObjectIdentifier(scene)] = cover
  }

  /// Back in the app, the cover stays until Flutter has drawn a new frame (Dart calls
  /// "uncover", lib/privacy.dart): Flutter does not draw while in the background, so the
  /// screen still holds the vault as it was left, and lifting the cover at once showed it
  /// for a moment before the lock screen (owner 2026-10-29). If Dart never answers, the
  /// cover still goes after a short while rather than leaving a blank app.
  @objc private func sceneDidActivate(_ note: Notification) {
    guard let scene = note.object as? UIWindowScene else { return }
    let key = ObjectIdentifier(scene)
    if let cover = covers[key] {
      DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
        if self?.covers[key] === cover { self?.uncover() }
      }
    }
    applySecure() // the window exists by now
    captureChanged() // recording may have started while the app was away
  }

  private func uncover() {
    for cover in covers.values { cover.removeFromSuperview() }
    covers.removeAll()
  }

  /// Put each app window under a secure text field's layer once, then switch the field's
  /// secure entry on or off: off, screenshots work again (for a bug report).
  private func applySecure() {
    for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
      guard let window = scene.windows.first(where: { $0.rootViewController is FlutterViewController }) ?? scene.windows.first
      else { continue }
      let key = ObjectIdentifier(window)
      if let field = secureFields[key] {
        field.isSecureTextEntry = secureOn
        continue
      }
      guard secureOn, let host = window.layer.superlayer else { continue }
      let field = UITextField()
      field.isSecureTextEntry = true
      field.isUserInteractionEnabled = false
      window.addSubview(field)
      host.addSublayer(field.layer)
      // The field's own content layer is the last sublayer on current iOS.
      guard let secure = field.layer.sublayers?.last else {
        field.removeFromSuperview()
        continue
      }
      secure.addSublayer(window.layer)
      secureFields[key] = field
    }
  }

  @objc private func captureChanged() {
    for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
      let key = ObjectIdentifier(scene)
      // Covered only while screenshots are blocked: turned off (to record a bug report, or
      // a store video), recording shows the app like a screenshot does.
      if scene.screen.isCaptured && secureOn {
        guard captureCovers[key] == nil,
              let window = scene.windows.first(where: { $0.isKeyWindow }) ?? scene.windows.first else { continue }
        let cover = makeCover(window.bounds)
        window.addSubview(cover)
        captureCovers[key] = cover
      } else {
        captureCovers.removeValue(forKey: key)?.removeFromSuperview()
      }
    }
  }

  @objc private func screenshotTaken() {
    privacyChannel?.invokeMethod("screenshot", arguments: nil)
  }

  /// The page colour with the dial: what the app switcher and screen recordings see.
  private func makeCover(_ bounds: CGRect) -> UIView {
    let cover = UIView(frame: bounds)
    cover.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    cover.backgroundColor = .systemBackground
    let dial = UIImageView(image: UIImage(named: "LaunchImage"))
    dial.center = CGPoint(x: cover.bounds.midX, y: cover.bounds.midY)
    dial.autoresizingMask = [.flexibleLeftMargin, .flexibleRightMargin, .flexibleTopMargin, .flexibleBottomMargin]
    cover.addSubview(dial)
    return cover
  }

  // MARK: Originals (lib/originals.dart)
  //
  // Photos and files are picked keeping where each came from, so that once they are
  // encrypted into the vault the person can remove the originals. iOS itself asks before
  // anything in Photos is deleted; files are removed from where they were picked.

  private var pickResult: FlutterResult?
  /// Base64url (no padding) to bytes: passkey ids from the vault (lib/autofill.dart).
  static func unBase64url(_ s: String) -> Data? {
    var b = s.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
    while b.count % 4 != 0 { b += "=" }
    return Data(base64Encoded: b)
  }

  private var originalsChannel: FlutterMethodChannel?
  /// Dart's number for the current pick: each copied file is sent back with it.
  private var pickSession = 0
  /// Copies still on their way, so a cancelled import can stop them.
  private var copying: [Progress] = []
  private var copyStopped = false
  /// "cozysafe/open": Quick Look (or the narrowed share sheet) showing one decrypted copy,
  /// until it closes (and a chosen app has its copy); then Dart hears and removes the file.
  private var openResult: FlutterResult?
  /// Quick Look's data source while a file is open in it (it holds its source weakly).
  private var openItem: OpenItem?
  /// What "cozysafe/open" put on screen (the Quick Look card or the share sheet), so it
  /// can be taken down when the vault locks.
  private weak var openShown: UIViewController?
  /// When the app went to the background (the date, and the time since the phone started).
  private var leftAt: (Date, TimeInterval)?
  /// Picked files, by the id given to Dart, still open for their security scope.
  private var pickedFiles: [String: URL] = [:]

  private var topController: UIViewController? {
    var top = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first?.rootViewController
    while let presented = top?.presentedViewController { top = presented }
    return top
  }

  /// Where picked copies go: the caches folder (Dart's temporary directory), deleted by
  /// Dart right after encrypting them.
  private func copyFolder() -> URL {
    let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("pick")
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
  }

  private func pickMedia(_ result: @escaping FlutterResult) {
    var config = PHPickerConfiguration(photoLibrary: .shared()) // gives each photo's library id
    config.selectionLimit = 0
    config.filter = .any(of: [.images, .videos])
    config.preferredAssetRepresentationMode = .current
    let picker = PHPickerViewController(configuration: config)
    picker.delegate = self
    pickResult = result
    topController?.present(picker, animated: true)
  }

  private func pickFiles(_ result: @escaping FlutterResult) {
    // Opened in place (not copied by the system), so the original can be removed later.
    let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.item], asCopy: false)
    picker.allowsMultipleSelection = true
    picker.delegate = self
    pickResult = result
    topController?.present(picker, animated: true)
  }

  private func deleteOriginals(_ ids: [String], photos: Bool, _ result: @escaping FlutterResult) {
    if !photos {
      var deleted = 0, failed = 0
      for id in ids {
        guard let url = pickedFiles[id] else { failed += 1; continue }
        var error: NSError?
        NSFileCoordinator().coordinate(writingItemAt: url, options: .forDeleting, error: &error) { u in
          if (try? FileManager.default.removeItem(at: u)) != nil { deleted += 1 } else { failed += 1 }
        }
        if error != nil { failed += 1 }
      }
      releaseFiles()
      return result(["deleted": deleted, "failed": failed, "cancelled": false])
    }
    PHPhotoLibrary.requestAuthorization(for: .readWrite) { status in
      guard status == .authorized || status == .limited else {
        return DispatchQueue.main.async { result(["deleted": 0, "failed": ids.count, "cancelled": false]) }
      }
      let assets = PHAsset.fetchAssets(withLocalIdentifiers: ids, options: nil)
      let found = assets.count
      guard found > 0 else {
        return DispatchQueue.main.async { result(["deleted": 0, "failed": ids.count, "cancelled": false]) }
      }
      // iOS shows its own "Allow Cozy Safe to delete …?"; the items go to Recently Deleted.
      PHPhotoLibrary.shared().performChanges({ PHAssetChangeRequest.deleteAssets(assets) }) { ok, _ in
        DispatchQueue.main.async {
          result(["deleted": ok ? found : 0, "failed": ids.count - found, "cancelled": !ok])
        }
      }
    }
  }

  /// Decrypted copies the vault exported, added to Photos (a review on the App Store asked
  /// for many at once, 2026-12-17). Asks only for leave to add, never to read the library.
  /// Answers how many were added; `denied` when that leave is refused.
  private func saveToPhotos(_ files: [[String: Any]], _ result: @escaping FlutterResult) {
    PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
      guard status == .authorized || status == .limited else {
        return DispatchQueue.main.async { result(FlutterError(code: "denied", message: nil, details: nil)) }
      }
      var saved = 0
      var lastError: Error?
      // One change per file: a file Photos cannot read does not stop the others.
      for f in files {
        guard let path = f["path"] as? String else { continue }
        let url = URL(fileURLWithPath: path)
        let video = f["video"] as? Bool ?? false
        do {
          try PHPhotoLibrary.shared().performChangesAndWait {
            let request = PHAssetCreationRequest.forAsset()
            let options = PHAssetResourceCreationOptions()
            options.originalFilename = url.lastPathComponent
            request.addResource(with: video ? .video : .photo, fileURL: url, options: options)
          }
          saved += 1
        } catch {
          lastError = error
        }
      }
      DispatchQueue.main.async {
        if saved == 0, let e = lastError {
          result(FlutterError(code: "failed", message: e.localizedDescription, details: nil))
        } else {
          result(saved)
        }
      }
    }
  }

  private func stopCopying() {
    copyStopped = true
    for p in copying { p.cancel() }
    copying = []
  }

  private func releaseFiles() {
    for url in pickedFiles.values { url.stopAccessingSecurityScopedResource() }
    pickedFiles.removeAll()
  }
}

extension AppDelegate {
  /// Open with (owner 2026-11-01: "open is open, share is share"). iOS has no "Open
  /// with" list of apps, so a file is opened the way the Files app opens it: Quick Look,
  /// in a card, whose own share button reaches other apps. Quick Look draws in a system
  /// extension, not in this process, so the vault still decodes nothing (ADR 0006). A
  /// kind Quick Look cannot show gets the share sheet with sending, copying and saving
  /// taken away (share extensions of other apps cannot be). False (Dart falls back to the
  /// share sheet) when there is nothing to show it on.
  func openWith(path: String, result: @escaping FlutterResult) {
    finishOpen()
    guard let top = topController, let view = top.view else { return result(false) }
    let url = URL(fileURLWithPath: path)
    openResult = result
    if QLPreviewController.canPreview(url as NSURL) {
      let viewer = QLPreviewController()
      let item = OpenItem(url: url) { [weak self] in self?.finishOpen() }
      viewer.dataSource = item
      viewer.delegate = item
      openItem = item
      // A card, not full screen (owner 2026-11-02: full screen hid its bar until a tap, and
      // nothing said the app was still there): the app shows above it, a swipe down closes.
      // Quick Look sits in a card of the app's own whose bar never hides, with Close and
      // the grabber (owner 2026-11-03: "always a way back, or some sign of it").
      let card = OpenCard(viewer: viewer, title: url.lastPathComponent) { [weak self] in self?.finishOpen() }
      card.modalPresentationStyle = .pageSheet
      card.sheetPresentationController?.prefersGrabberVisible = true
      // Swiped down: the sheet says so.
      card.presentationController?.delegate = item
      openShown = card
      top.present(card, animated: true)
      return
    }
    let sheet = UIActivityViewController(activityItems: [url], applicationActivities: nil)
    sheet.excludedActivityTypes = AppDelegate.notOpening
    sheet.completionWithItemsHandler = { [weak self] _, completed, _, _ in
      // An app was chosen: it copies the file as it opens; the copy goes a little later.
      if completed {
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { self?.finishOpen() }
      } else {
        self?.finishOpen()
      }
    }
    if let pop = sheet.popoverPresentationController {
      pop.sourceView = view
      pop.sourceRect = CGRect(x: view.bounds.midX, y: view.bounds.maxY - 80, width: 1, height: 1)
    }
    openShown = sheet
    top.present(sheet, animated: true)
  }

  private func finishOpen() {
    openResult?(true)
    openResult = nil
    openItem = nil
  }

  /// The vault locks: nothing showing a decrypted copy stays above the lock screen. Takes
  /// down the Quick Look card or the share sheet put up by `openWith`, with anything they
  /// opened themselves (Quick Look's own share sheet), and any other share sheet over the
  /// app (Share sends a decrypted copy too, with its name and preview on top). Pickers
  /// stay: they show the phone's photos and files, not the vault's. Dart then removes the
  /// copy. Nothing up: nothing happens.
  func closeOpen() {
    let mine = openShown
    openShown = nil
    for scene in UIApplication.shared.connectedScenes {
      guard let scene = scene as? UIWindowScene else { continue }
      for window in scene.windows {
        var shown = window.rootViewController?.presentedViewController
        while let controller = shown {
          if controller === mine || controller is UIActivityViewController {
            controller.presentingViewController?.dismiss(animated: false)
            break
          }
          shown = controller.presentedViewController
        }
      }
    }
    finishOpen()
  }

  /// What Share does, not Open with: sending the copy on, copying, printing, saving.
  private static let notOpening: [UIActivity.ActivityType] = [
    .airDrop, .message, .mail, .copyToPasteboard, .print, .saveToCameraRoll,
    .assignToContact, .addToReadingList, .markupAsPDF, .sharePlay,
    .postToFacebook, .postToTwitter, .postToWeibo, .postToTencentWeibo, .postToFlickr, .postToVimeo,
    .collaborationInviteWithLink, .collaborationCopyLink,
    UIActivity.ActivityType("com.apple.DocumentManagerUICore.SaveToFiles"),
    UIActivity.ActivityType("com.apple.mobilenotes.SharingExtension"),
    UIActivity.ActivityType("com.apple.reminders.sharingextension"),
  ]
}

extension AppDelegate: PHPickerViewControllerDelegate {
  /// Tell Dart the count at once, then hand over each file as soon as iOS has it, so the
  /// vault encrypts while the rest are still being copied (owner 2026-10-23: 4 GB took
  /// 96 s to copy and the vault waited for all of it). Four at a time, in order: the
  /// first ones arrive early instead of all of them at the end.
  func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
    picker.dismiss(animated: true)
    guard let result = pickResult else { return }
    pickResult = nil
    result(results.count)
    guard !results.isEmpty else { return }
    let dir = copyFolder()
    let session = pickSession
    copyStopped = false
    copying = []
    let slots = DispatchSemaphore(value: 4)
    DispatchQueue.global(qos: .userInitiated).async { [weak self] in
      for r in results {
        slots.wait()
        let provider = r.itemProvider
        let type = provider.hasItemConformingToTypeIdentifier(UTType.movie.identifier) ? UTType.movie : UTType.image
        let started = Date()
        let id = r.assetIdentifier ?? ""
        let progress = provider.loadFileRepresentation(forTypeIdentifier: type.identifier) { url, _ in
          defer { slots.signal() }
          var item: [String: Any] = ["session": session]
          if let url {
            let name = url.lastPathComponent
            let copy = dir.appendingPathComponent("\(UUID().uuidString)-\(name)")
            // iOS deletes its file when this returns: take it (a rename) or copy it.
            let fm = FileManager.default
            if (try? fm.moveItem(at: url, to: copy)) != nil || (try? fm.copyItem(at: url, to: copy)) != nil {
              // "mime" empty: Dart reads it from the extension (.heic, .mov, .mp4…).
              item.merge(["path": copy.path, "name": name, "mime": "", "id": id,
                          "ms": Int(Date().timeIntervalSince(started) * 1000)]) { $1 }
            }
          }
          let sent = item
          DispatchQueue.main.async { self?.originalsChannel?.invokeMethod("copied", arguments: sent) }
        }
        DispatchQueue.main.async {
          guard let self else { return }
          if self.copyStopped { progress.cancel() } else { self.copying.append(progress) }
        }
      }
    }
  }
}

extension AppDelegate: UIDocumentPickerDelegate {
  func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
    guard let result = pickResult else { return }
    pickResult = nil
    result(urls.count)
    let dir = copyFolder()
    let session = pickSession
    copyStopped = false
    // One after another off the main thread; each is sent to Dart as soon as it is copied.
    DispatchQueue.global(qos: .userInitiated).async { [weak self] in
      for url in urls {
        let stopped = DispatchQueue.main.sync { self?.copyStopped ?? true }
        let started = Date()
        let scoped = !stopped && url.startAccessingSecurityScopedResource()
        let copy = dir.appendingPathComponent("\(UUID().uuidString)-\(url.lastPathComponent)")
        var copied = false
        if !stopped {
          var error: NSError?
          NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &error) { u in
            copied = (try? FileManager.default.copyItem(at: u, to: copy)) != nil
          }
        }
        let done = copied
        let ms = Int(Date().timeIntervalSince(started) * 1000)
        DispatchQueue.main.async {
          var item: [String: Any] = ["session": session]
          if done {
            let id = UUID().uuidString
            self?.pickedFiles[id] = url // kept open until deleted or released
            item.merge(["path": copy.path, "name": url.lastPathComponent, "mime": "", "id": id, "ms": ms]) { $1 }
          } else if scoped {
            url.stopAccessingSecurityScopedResource()
          }
          self?.originalsChannel?.invokeMethod("copied", arguments: item)
        }
      }
    }
  }

  func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
    pickResult?(0)
    pickResult = nil
  }
}

/// The vault's bottom bar drawn by UIKit (lib/widgets/native_bar.dart): a glass lock
/// button and a tab bar, both Apple's own Liquid Glass on iOS 26. Dart sends the items,
/// the selected one and the theme ("update"); taps come back as "select" and "lock".
final class TabBarFactory: NSObject, FlutterPlatformViewFactory {
  private let messenger: FlutterBinaryMessenger
  init(messenger: FlutterBinaryMessenger) {
    self.messenger = messenger
    super.init()
  }

  func createArgsCodec() -> FlutterMessageCodec & NSObjectProtocol {
    FlutterStandardMessageCodec.sharedInstance()
  }

  func create(withFrame frame: CGRect, viewIdentifier viewId: Int64, arguments args: Any?) -> FlutterPlatformView {
    TabBarView(frame: frame, id: viewId, args: args as? [String: Any] ?? [:], messenger: messenger)
  }
}

private final class TabBarRoot: UIView {
  var onLayout: (() -> Void)?
  override func layoutSubviews() {
    super.layoutSubviews()
    onLayout?()
  }
}

final class TabBarView: NSObject, FlutterPlatformView, UITabBarDelegate, UIGestureRecognizerDelegate {
  private let root: TabBarRoot
  private let bar = UITabBar()
  private let lock = UIButton(type: .system)
  private let channel: FlutterMethodChannel
  private var showLock = true
  private var holdHome = false
  private var itemsKey = ""
  private var reportedHeight: CGFloat = 0
  /// Room around the bar: the glass bubble under a finger grows past the bar's edge, and
  /// a platform view clips to its frame (0.1.26: the bubble was cut).
  private let margin = UIEdgeInsets(top: 14, left: 10, bottom: 10, right: 10)

  init(frame: CGRect, id: Int64, args: [String: Any], messenger: FlutterBinaryMessenger) {
    root = TabBarRoot(frame: frame)
    channel = FlutterMethodChannel(name: "cozysafe/tabbar/\(id)", binaryMessenger: messenger)
    super.init()
    root.backgroundColor = .clear
    bar.delegate = self
    bar.tintColor = .label
    // Icon above its word, as on every iPhone. A platform view does not always get the
    // phone's size classes, and the tab bar then laid icon and word side by side, the
    // word over the next icon (0.1.25 on a real iPhone).
    if #available(iOS 17.0, *) {
      root.traitOverrides.horizontalSizeClass = .compact
      root.traitOverrides.verticalSizeClass = .regular
    }
    let hold = UILongPressGestureRecognizer(target: self, action: #selector(held(_:)))
    hold.cancelsTouchesInView = false
    hold.delaysTouchesEnded = false
    // Alongside the bar's own gestures, never instead of them: taking a touch away left
    // the glass bubble stuck under a lifted finger (0.1.26 on a real iPhone).
    hold.delegate = self
    bar.addGestureRecognizer(hold)
    lock.addTarget(self, action: #selector(lockTapped), for: .touchUpInside)
    let symbol = UIImage.SymbolConfiguration(pointSize: 20, weight: .semibold)
    if #available(iOS 26.0, *) {
      var config = UIButton.Configuration.glass()
      config.image = UIImage(systemName: "lock.fill", withConfiguration: symbol)
      config.cornerStyle = .capsule
      config.baseForegroundColor = .label
      lock.configuration = config
    } else {
      lock.setImage(UIImage(systemName: "lock.fill", withConfiguration: symbol), for: .normal)
      lock.tintColor = .label
    }
    root.addSubview(lock)
    root.addSubview(bar)
    root.onLayout = { [weak self] in self?.layout() }
    apply(args)
    channel.setMethodCallHandler { [weak self] call, result in
      if call.method == "update" { self?.apply(call.arguments as? [String: Any] ?? [:]) }
      result(nil)
    }
  }

  func view() -> UIView { root }

  func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
    true
  }

  private func layout() {
    let b = root.bounds.inset(by: margin)
    let side = showLock ? min(b.height, 56) : 0
    lock.isHidden = !showLock
    lock.frame = CGRect(x: b.minX, y: b.minY + (b.height - side) / 2, width: side, height: side)
    let x = b.minX + (showLock ? side + 6 : 0)
    let width = max(0, b.maxX - x)
    // As tall as the system wants it, plus the room around; Dart resizes the view.
    let need = ceil(bar.sizeThatFits(CGSize(width: width, height: 200)).height)
    bar.frame = CGRect(x: x, y: b.minY + max(0, (b.height - need) / 2), width: width, height: min(need, b.height))
    let total = need + margin.top + margin.bottom
    if need > 0, abs(total - reportedHeight) > 0.5 {
      reportedHeight = total
      channel.invokeMethod("height", arguments: Double(total))
    }
  }

  /// Holding the home tab (the first) locks, as the lock button would.
  @objc private func held(_ g: UILongPressGestureRecognizer) {
    guard g.state == .began, holdHome, let count = bar.items?.count, count > 0 else { return }
    let x = g.location(in: bar).x
    if Int(x / (bar.bounds.width / CGFloat(count))) == 0 {
      channel.invokeMethod("holdHome", arguments: nil)
    }
  }

  private func apply(_ args: [String: Any]) {
    let items = args["items"] as? [[String: Any]] ?? []
    // Same items: keep them, so the selection moves with the system's own animation.
    let key = items.map { "\($0["title"] ?? "")|\($0["symbol"] ?? "")" }.joined(separator: ";")
    if key != itemsKey {
      itemsKey = key
      bar.items = items.enumerated().map { i, item in
        UITabBarItem(title: item["title"] as? String,
                     image: UIImage(systemName: item["symbol"] as? String ?? "circle"), tag: i)
      }
    }
    bar.isHidden = items.isEmpty
    let selected = args["selected"] as? Int ?? 0
    if let all = bar.items, selected >= 0, selected < all.count, bar.selectedItem !== all[selected] {
      bar.selectedItem = all[selected]
    }
    showLock = args["lock"] as? Bool ?? true
    holdHome = args["holdHome"] as? Bool ?? false
    lock.accessibilityLabel = args["lockLabel"] as? String
    root.overrideUserInterfaceStyle = (args["dark"] as? Bool ?? false) ? .dark : .light
    root.setNeedsLayout()
  }

  func tabBar(_ tabBar: UITabBar, didSelect item: UITabBarItem) {
    channel.invokeMethod("select", arguments: item.tag)
  }

  @objc private func lockTapped() {
    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
    channel.invokeMethod("lock", arguments: nil)
  }
}

/// A small JPEG of a picture file, its shorter side about `shortSide` pixels, upright.
enum Thumbnails {
  static func jpeg(path: String, shortSide: Int) -> Data? {
    let url = URL(fileURLWithPath: path) as CFURL
    guard let source = CGImageSourceCreateWithURL(url, [kCGImageSourceShouldCache: false] as CFDictionary) else {
      return nil
    }
    // ImageIO limits the longer side; work it out so the shorter one gets `shortSide`.
    var longSide = shortSide
    if let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
       let w = props[kCGImagePropertyPixelWidth] as? Int, let h = props[kCGImagePropertyPixelHeight] as? Int,
       min(w, h) > 0 {
      longSide = Int((Double(shortSide) * Double(max(w, h)) / Double(min(w, h))).rounded(.up))
    }
    let options: [CFString: Any] = [
      kCGImageSourceCreateThumbnailFromImageAlways: true,
      kCGImageSourceCreateThumbnailWithTransform: true,
      kCGImageSourceThumbnailMaxPixelSize: longSide,
      kCGImageSourceShouldCacheImmediately: true,
    ]
    guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
    let out = NSMutableData()
    guard let dest = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil) else {
      return nil
    }
    CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
    return CGImageDestinationFinalize(dest) ? out as Data : nil
  }
}

/// A P-256 key made inside the Secure Enclave, never readable outside it, that wraps the
/// PIN's device key (ECIES, AES-GCM): a copy of the keychain taken off the phone holds
/// only the wrapped key, so PINs cannot be tried elsewhere (docs/security.md).
enum HwKey {
  private static let tag = Data("com.cozypi.cozysafe.pin-wrap".utf8)
  private static let algorithm = SecKeyAlgorithm.eciesEncryptionCofactorVariableIVX963SHA256AESGCM

  private static func key(create: Bool) -> SecKey? {
    #if targetEnvironment(simulator)
    return nil // no Secure Enclave: the device key stays as it was
    #else
    let query: [String: Any] = [
      kSecClass as String: kSecClassKey,
      kSecAttrApplicationTag as String: tag,
      kSecAttrKeyType as String: kSecAttrKeyTypeECSECPrimeRandom,
      kSecReturnRef as String: true,
    ]
    var item: CFTypeRef?
    if SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess, let found = item {
      return (found as! SecKey)
    }
    guard create,
          let access = SecAccessControlCreateWithFlags(
            nil, kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly, .privateKeyUsage, nil)
    else { return nil }
    let attributes: [String: Any] = [
      kSecAttrKeyType as String: kSecAttrKeyTypeECSECPrimeRandom,
      kSecAttrKeySizeInBits as String: 256,
      kSecAttrTokenID as String: kSecAttrTokenIDSecureEnclave,
      kSecPrivateKeyAttrs as String: [
        kSecAttrIsPermanent as String: true,
        kSecAttrApplicationTag as String: tag,
        kSecAttrAccessControl as String: access,
      ] as [String: Any],
    ]
    return SecKeyCreateRandomKey(attributes as CFDictionary, nil)
    #endif
  }

  static func wrap(_ data: Data) -> Data? {
    guard let key = key(create: true), let pub = SecKeyCopyPublicKey(key),
          SecKeyIsAlgorithmSupported(pub, .encrypt, algorithm)
    else { return nil }
    return SecKeyCreateEncryptedData(pub, algorithm, data as CFData, nil) as Data?
  }

  static func unwrap(_ blob: Data) -> Data? {
    guard let key = key(create: false) else { return nil }
    return SecKeyCreateDecryptedData(key, algorithm, blob as CFData, nil) as Data?
  }
}

/// Quick Look as the content of a card with a bar that stays: the file's name and Close.
/// As a child, Quick Look shows no bar of its own, so nothing hides on a tap.
final class OpenCard: UIViewController {
  private let viewer: QLPreviewController
  private let closed: () -> Void
  init(viewer: QLPreviewController, title: String, closed: @escaping () -> Void) {
    self.viewer = viewer
    self.closed = closed
    super.init(nibName: nil, bundle: nil)
    self.title = title
  }
  required init?(coder: NSCoder) { nil }

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = .systemBackground
    let bar = UINavigationBar()
    let item = UINavigationItem(title: title ?? "")
    item.rightBarButtonItem = UIBarButtonItem(
      systemItem: .close,
      primaryAction: UIAction { [weak self] _ in
        self?.dismiss(animated: true) { self?.closed() }
      })
    bar.items = [item]
    bar.translatesAutoresizingMaskIntoConstraints = false
    addChild(viewer)
    viewer.view.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(viewer.view)
    view.addSubview(bar)
    NSLayoutConstraint.activate([
      // Under the grabber.
      bar.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 8),
      bar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      bar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      viewer.view.topAnchor.constraint(equalTo: bar.bottomAnchor),
      viewer.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      viewer.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      viewer.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
    ])
    viewer.didMove(toParent: self)
  }
}

/// The one file Quick Look shows for Open with; tells the app when the viewer is gone, so
/// the decrypted copy can be removed.
final class OpenItem: NSObject, QLPreviewControllerDataSource, QLPreviewControllerDelegate,
  UIAdaptivePresentationControllerDelegate {
  private let url: URL
  private let closed: () -> Void
  init(url: URL, closed: @escaping () -> Void) {
    self.url = url
    self.closed = closed
  }
  func numberOfPreviewItems(in controller: QLPreviewController) -> Int { 1 }
  func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> QLPreviewItem {
    url as NSURL
  }
  /// Read only: no markup or trimming written back to a copy that is about to go.
  func previewController(_ controller: QLPreviewController, editingModeFor previewItem: QLPreviewItem) -> QLPreviewItemEditingMode {
    .disabled
  }
  func previewControllerDidDismiss(_ controller: QLPreviewController) { closed() }
  /// The card swiped away (either call may come; the second finds nothing left to do).
  func presentationControllerDidDismiss(_ presentationController: UIPresentationController) { closed() }
}

/// "cozysafe/qr" (2FA setup): the text of a QR code found in one picked image (Vision);
/// Dart checks it is an otpauth:// link. In memory only: nothing is written to a file or
/// logged. The camera is a page inside the app (lib/entries/qr.dart, the `camera` plugin
/// and the Rust decoder): a native camera page over the app counted as leaving it and
/// locked the vault (0.2.30).
final class QrCode: NSObject, PHPickerViewControllerDelegate {
  private let top: () -> UIViewController?
  private var pickResult: FlutterResult?

  init(top: @escaping () -> UIViewController?) {
    self.top = top
  }

  func handle(_ call: FlutterMethodCall, _ result: @escaping FlutterResult) {
    switch call.method {
    case "pickImage": pickImage(result)
    default: result(FlutterMethodNotImplemented)
    }
  }

  /// One image from the system picker (no access to the library), read into memory: nil if
  /// cancelled, "" if it has no QR code.
  private func pickImage(_ result: @escaping FlutterResult) {
    guard let top = top() else { return result(nil) }
    var config = PHPickerConfiguration()
    config.selectionLimit = 1
    config.filter = .images
    let picker = PHPickerViewController(configuration: config)
    picker.delegate = self
    pickResult?(nil)
    pickResult = result
    top.present(picker, animated: true)
  }

  func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
    picker.dismiss(animated: true)
    guard let result = pickResult else { return }
    pickResult = nil
    guard let provider = results.first?.itemProvider else { return result(nil) }
    provider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { data, _ in
      let text = data.flatMap { $0.count <= QrCode.maxBytes ? QrCode.decode($0) : nil }
      DispatchQueue.main.async { result(text ?? "") }
    }
  }

  /// A picture larger than this is not read.
  static let maxBytes = 64 << 20

  /// The first QR code in a picture held in memory (Vision).
  static func decode(_ data: Data) -> String? {
    let request = VNDetectBarcodesRequest()
    request.symbologies = [.qr]
    let handler = VNImageRequestHandler(data: data, options: [:])
    do { try handler.perform([request]) } catch { return nil }
    return request.results?.lazy.compactMap { $0.payloadStringValue }.first
  }
}

