import AuthenticationServices
import LocalAuthentication
import UIKit

/// Cozy Safe's AutoFill extension (lib/autofill.dart): iOS lists it as a password provider
/// once the person turns it on in Settings, General, AutoFill & Passwords.
///
/// An extension gets about 120 MB, too little for Flutter or for the password's key
/// derivation (128 MiB), so this page is native and opens a vault only with the Face ID
/// key the app keeps in the Keychain group it shares with this extension (the App Group,
/// lib/biometric.dart). The vault's files are the app's own, in the App Group folder
/// (lib/app_paths.dart); the Rust library reads them (app/rust/src/ext_ffi.rs).
///
/// Same rules as Android's page (lib/autofill_main.dart): nothing is read before Face ID;
/// the logins for the site come first, then the others, with a search; only the login
/// tapped is decrypted, and the vault locks as soon as it is handed over or the page goes.
class CredentialProviderViewController: ASCredentialProviderViewController,
    UITableViewDataSource, UITableViewDelegate, UISearchResultsUpdating
{
    private struct Passkey {
        let rp: String
        let id: String
        let user: String
        let handle: String
    }

    private struct Login {
        let id: String
        let kind: String
        let otp: Bool
        let name: String
        let account: String
        let hosts: [String]
        let passkeys: [Passkey]
    }

    /// A row of the list: a login's password, or one of its passkeys.
    private enum Row {
        case password(Login)
        case passkey(Login, Passkey)
        case code(Login)
    }

    /// What iOS asked for (iOS 17 and later for passkeys).
    private enum Ask {
        /// A password (or, from a passkey request, either).
        case fill
        /// Sign in with a passkey: the site and the hash of the page's client data.
        case passkey(rp: String, hash: Data)
        /// Make a passkey: the site, the account, its user handle and the client data hash.
        case make(rp: String, user: String, handle: Data, hash: Data)
        /// A verification code (iOS 18): a one-time code field.
        case code
        /// Save a password a site's form had (iOS 26.2): the account and the password.
        case save(user: String, password: String)
    }

    private var ask = Ask.fill
    private var host = ""
    /// The login picked from the keyboard's suggestions, if that is how this was opened.
    private var wanted: String?
    /// The passkey picked from the system's sheet (its credential id, base64url).
    private var wantedPasskey: String?
    private var all: [Login] = []
    private var mine: [Login] = []
    private var others: [Login] = []
    /// Make: the login with the same site and account, and whether to add the passkey to it.
    private var existing: Login?
    private var attach = true
    private var query = ""
    private var open = false
    /// iOS asks before the page is on screen, and the Keychain refuses Face ID then
    /// (errSecInteractionNotAllowed): unlocking waits until the page shows.
    private var shown = false
    private var pending = false
    /// Face ID is being asked: a second tap on the button waits for it.
    private var unlocking = false

    /// The open vault's name, shown at the top of the save page.
    private var vaultName = ""
    /// Save page: whether the password shows in clear.
    private var revealed = false

    // The list: a bar with Cancel and the app's name.
    private let nav = UINavigationBar()
    private let table = UITableView(frame: .zero, style: .insetGrouped)
    private let search = UISearchController(searchResultsController: nil)
    // Locked, and the save page: a round close button and, once open, the vault's name.
    private let topBar = UIView()
    private let chip = UIStackView()
    private let chipLabel = UILabel()
    private let lockStack = UIStackView()
    private let lockIcon = UIImageView()
    private let lockTitle = UILabel()
    private let message = UILabel()
    private let retry = UIButton(type: .system)
    // The save page: what is saved, where it goes, and a button pinned at the bottom.
    private let sheet = UIView()
    private let sheetStack = UIStackView()
    private let saveButton = UIButton(type: .system)
    private var choices: [Choice] = []

    // MARK: - Where the app keeps things

    /// The app's bundle id: this extension's, without ".autofill" (Cozy Safe Beta has its
    /// own, and with it its own group).
    private static var appId: String {
        let id = Bundle.main.bundleIdentifier ?? ""
        return id.hasSuffix(".autofill") ? String(id.dropLast(".autofill".count)) : id
    }
    private static var group: String { "group." + appId }
    private static var support: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)?
            .appendingPathComponent("support")
    }

    // MARK: - Page

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemGroupedBackground

        nav.translatesAutoresizingMaskIntoConstraints = false
        let item = UINavigationItem(title: Self.appId.hasSuffix(".beta") ? "Cozy Safe Beta" : "Cozy Safe")
        item.leftBarButtonItem = UIBarButtonItem(barButtonSystemItem: .cancel, target: self, action: #selector(cancel))
        nav.items = [item]
        nav.isHidden = true
        view.addSubview(nav)

        definesPresentationContext = true
        search.searchResultsUpdater = self
        search.obscuresBackgroundDuringPresentation = false
        search.searchBar.placeholder = text("Search")
        table.tableHeaderView = search.searchBar
        search.searchBar.sizeToFit()
        table.dataSource = self
        table.delegate = self
        table.translatesAutoresizingMaskIntoConstraints = false
        table.isHidden = true
        view.addSubview(table)

        // Top: close, and the vault's name once it is open.
        let closeButton = UIButton(type: .system)
        var round = UIButton.Configuration.filled()
        round.image = UIImage(systemName: "xmark", withConfiguration: UIImage.SymbolConfiguration(pointSize: 14, weight: .bold))
        round.baseBackgroundColor = .tertiarySystemFill
        round.baseForegroundColor = .label
        round.cornerStyle = .capsule
        closeButton.configuration = round
        closeButton.accessibilityLabel = text("Close")
        closeButton.addTarget(self, action: #selector(cancel), for: .touchUpInside)
        closeButton.translatesAutoresizingMaskIntoConstraints = false
        let tile = UIImageView(image: UIImage(systemName: "lock.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 8, weight: .bold)))
        tile.tintColor = .white
        tile.contentMode = .center
        tile.backgroundColor = Self.brand
        tile.layer.cornerRadius = 5
        tile.layer.cornerCurve = .continuous
        chipLabel.font = Self.font(12, .medium, .caption1)
        chipLabel.adjustsFontForContentSizeCategory = true
        chipLabel.maximumContentSizeCategory = .accessibilityMedium
        chipLabel.textColor = .secondaryLabel
        chip.addArrangedSubview(tile)
        chip.addArrangedSubview(chipLabel)
        chip.spacing = 5
        chip.alignment = .center
        chip.isLayoutMarginsRelativeArrangement = true
        chip.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 6, leading: 8, bottom: 6, trailing: 10)
        chip.backgroundColor = .secondarySystemGroupedBackground
        chip.layer.cornerRadius = 14
        chip.isHidden = true
        chip.translatesAutoresizingMaskIntoConstraints = false
        topBar.translatesAutoresizingMaskIntoConstraints = false
        topBar.addSubview(closeButton)
        topBar.addSubview(chip)
        view.addSubview(topBar)

        // Locked: what Face ID opens the vault for, and a button to try again.
        let face = UIView()
        face.backgroundColor = .secondarySystemGroupedBackground
        face.layer.cornerRadius = 26
        face.layer.cornerCurve = .continuous
        lockIcon.tintColor = .label
        lockIcon.contentMode = .center
        lockIcon.translatesAutoresizingMaskIntoConstraints = false
        face.addSubview(lockIcon)
        lockTitle.font = Self.font(20, .semibold, .title3)
        lockTitle.numberOfLines = 0
        lockTitle.textAlignment = .center
        lockTitle.adjustsFontForContentSizeCategory = true
        message.numberOfLines = 0
        message.textAlignment = .center
        message.font = Self.font(15, .regular, .subheadline)
        message.textColor = .secondaryLabel
        message.adjustsFontForContentSizeCategory = true
        var pill = UIButton.Configuration.filled()
        pill.title = text("Unlock with Face ID")
        pill.image = UIImage(systemName: "faceid", withConfiguration: UIImage.SymbolConfiguration(pointSize: 16, weight: .semibold))
        pill.imagePadding = 8
        pill.baseBackgroundColor = .label
        pill.baseForegroundColor = .systemBackground
        pill.cornerStyle = .capsule
        pill.contentInsets = NSDirectionalEdgeInsets(top: 12, leading: 20, bottom: 12, trailing: 20)
        pill.titleTextAttributesTransformer = Self.titleFont(16)
        retry.configuration = pill
        retry.addTarget(self, action: #selector(unlock), for: .touchUpInside)
        for v in [face, lockTitle, message, retry] { lockStack.addArrangedSubview(v) }
        lockStack.axis = .vertical
        lockStack.alignment = .center
        lockStack.setCustomSpacing(18, after: face)
        lockStack.setCustomSpacing(7, after: lockTitle)
        lockStack.setCustomSpacing(22, after: message)
        lockStack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(lockStack)

        // The save page: scrolls when the text is large, the button stays at the bottom.
        let scroll = UIScrollView()
        scroll.alwaysBounceVertical = false
        scroll.translatesAutoresizingMaskIntoConstraints = false
        sheetStack.axis = .vertical
        sheetStack.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(sheetStack)
        var go = UIButton.Configuration.filled()
        go.baseBackgroundColor = .label
        go.baseForegroundColor = .systemBackground
        go.cornerStyle = .capsule
        go.titleTextAttributesTransformer = Self.titleFont(16)
        saveButton.configuration = go
        saveButton.addTarget(self, action: #selector(saveTapped), for: .touchUpInside)
        saveButton.translatesAutoresizingMaskIntoConstraints = false
        sheet.addSubview(scroll)
        sheet.addSubview(saveButton)
        sheet.isHidden = true
        sheet.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(sheet)

        let safe = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            nav.topAnchor.constraint(equalTo: safe.topAnchor),
            nav.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            nav.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            table.topAnchor.constraint(equalTo: nav.bottomAnchor),
            table.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            table.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            table.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            topBar.topAnchor.constraint(equalTo: safe.topAnchor, constant: 8),
            topBar.leadingAnchor.constraint(equalTo: safe.leadingAnchor, constant: 14),
            topBar.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: -14),
            // 40 high, taller only when large text makes the vault's name taller (without the
            // preferred height the bar takes every free point and squeezes the page away).
            topBar.heightAnchor.constraint(greaterThanOrEqualToConstant: 40),
            {
                let h = topBar.heightAnchor.constraint(equalToConstant: 40)
                h.priority = .defaultHigh
                return h
            }(),
            chip.topAnchor.constraint(greaterThanOrEqualTo: topBar.topAnchor),
            chip.bottomAnchor.constraint(lessThanOrEqualTo: topBar.bottomAnchor),
            closeButton.leadingAnchor.constraint(equalTo: topBar.leadingAnchor),
            closeButton.centerYAnchor.constraint(equalTo: topBar.centerYAnchor),
            closeButton.widthAnchor.constraint(equalToConstant: 36),
            closeButton.heightAnchor.constraint(equalToConstant: 36),
            chip.trailingAnchor.constraint(equalTo: topBar.trailingAnchor),
            chip.centerYAnchor.constraint(equalTo: topBar.centerYAnchor),
            chip.leadingAnchor.constraint(greaterThanOrEqualTo: closeButton.trailingAnchor, constant: 12),
            tile.widthAnchor.constraint(equalToConstant: 16),
            tile.heightAnchor.constraint(equalToConstant: 16),

            face.widthAnchor.constraint(equalToConstant: 86),
            face.heightAnchor.constraint(equalToConstant: 86),
            lockIcon.centerXAnchor.constraint(equalTo: face.centerXAnchor),
            lockIcon.centerYAnchor.constraint(equalTo: face.centerYAnchor),
            lockStack.centerYAnchor.constraint(equalTo: view.centerYAnchor, constant: -20),
            lockStack.leadingAnchor.constraint(equalTo: safe.leadingAnchor, constant: 26),
            lockStack.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: -26),

            sheet.topAnchor.constraint(equalTo: topBar.bottomAnchor),
            sheet.leadingAnchor.constraint(equalTo: safe.leadingAnchor),
            sheet.trailingAnchor.constraint(equalTo: safe.trailingAnchor),
            sheet.bottomAnchor.constraint(equalTo: safe.bottomAnchor),
            scroll.topAnchor.constraint(equalTo: sheet.topAnchor),
            scroll.leadingAnchor.constraint(equalTo: sheet.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: sheet.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: saveButton.topAnchor, constant: -10),
            sheetStack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 6),
            sheetStack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -12),
            sheetStack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 16),
            sheetStack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -16),
            sheetStack.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -32),
            saveButton.leadingAnchor.constraint(equalTo: sheet.leadingAnchor, constant: 16),
            saveButton.trailingAnchor.constraint(equalTo: sheet.trailingAnchor, constant: -16),
            saveButton.bottomAnchor.constraint(equalTo: sheet.bottomAnchor, constant: -10),
            saveButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 50),
            {
                let h = saveButton.heightAnchor.constraint(equalToConstant: 50)
                h.priority = .defaultHigh
                return h
            }(),
        ])
        waiting()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        shown = true
        if pending {
            pending = false
            unlock()
        }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        close()
    }

    /// The locked page: waiting for Face ID (with a button to try again), or what went wrong.
    private func show(_ text: String, retry: Bool = true) {
        lockTitle.text = lockHeading
        lockTitle.isHidden = !retry
        lockIcon.image = UIImage(systemName: retry ? "faceid" : "lock.fill",
                                 withConfiguration: UIImage.SymbolConfiguration(pointSize: retry ? 40 : 32, weight: .regular))
        message.text = text
        self.retry.isHidden = !retry
        table.isHidden = true
        nav.isHidden = true
        sheet.isHidden = true
        topBar.isHidden = false
        lockStack.isHidden = false
        if !open { chip.isHidden = true }
    }

    /// While Face ID asks: an empty page with only the close button. The locked page
    /// (with its button to try again) comes only if Face ID is cancelled.
    private func waiting() {
        table.isHidden = true
        nav.isHidden = true
        sheet.isHidden = true
        lockStack.isHidden = true
        chip.isHidden = true
        topBar.isHidden = false
    }

    /// What Face ID opens the vault for.
    private var lockHeading: String {
        switch ask {
        case .make: return text("Open your vault to save a passkey")
        case .save: return text("Open your vault to save a password")
        default: return text("Open your vault")
        }
    }

    private var lockMessage: String {
        form ? text("Nothing is saved until the vault opens. Face ID opens it, no password needed.")
            : text("Your passwords stay locked until Face ID.")
    }

    private func text(_ key: String) -> String { NSLocalizedString(key, comment: "") }

    // MARK: - What iOS asks

    /// The key in the keyboard, or "Passwords" in a field's menu: the site asking.
    override func prepareCredentialList(for serviceIdentifiers: [ASCredentialServiceIdentifier]) {
        host = serviceIdentifiers.lazy.compactMap(Self.hostOf).first ?? ""
        unlock()
    }

    /// A login suggested on the keyboard: never filled without Face ID.
    override func provideCredentialWithoutUserInteraction(for credentialIdentity: ASPasswordCredentialIdentity) {
        extensionContext.cancelRequest(withError: NSError(
            domain: ASExtensionErrorDomain, code: ASExtensionError.userInteractionRequired.rawValue))
    }

    /// Opened from a login suggested on the keyboard: Face ID, then that login is filled
    /// (the site's list when it is gone).
    override func prepareInterfaceToProvideCredential(for credentialIdentity: ASPasswordCredentialIdentity) {
        host = Self.hostOf(credentialIdentity.serviceIdentifier) ?? ""
        wanted = credentialIdentity.recordIdentifier
        unlock()
    }

    // MARK: Passkeys (iOS 17)

    /// The system's passkey sheet, or a passkey suggested on the keyboard: never without Face ID.
    @available(iOS 17.0, *)
    override func provideCredentialWithoutUserInteraction(for credentialRequest: ASCredentialRequest) {
        extensionContext.cancelRequest(withError: NSError(
            domain: ASExtensionErrorDomain, code: ASExtensionError.userInteractionRequired.rawValue))
    }

    /// A password or a passkey picked from the system's sheet: Face ID, then that one.
    @available(iOS 17.0, *)
    override func prepareInterfaceToProvideCredential(for credentialRequest: ASCredentialRequest) {
        if let request = credentialRequest as? ASPasskeyCredentialRequest,
           let identity = request.credentialIdentity as? ASPasskeyCredentialIdentity
        {
            host = identity.relyingPartyIdentifier.lowercased()
            ask = .passkey(rp: identity.relyingPartyIdentifier, hash: request.clientDataHash)
            wanted = identity.recordIdentifier
            wantedPasskey = Self.b64url(identity.credentialID)
            return unlock()
        }
        if #available(iOS 18.0, *), let identity = credentialRequest.credentialIdentity as? ASOneTimeCodeCredentialIdentity {
            host = Self.hostOf(identity.serviceIdentifier) ?? ""
            ask = .code
            wanted = identity.recordIdentifier
            return unlock()
        }
        if let identity = credentialRequest.credentialIdentity as? ASPasswordCredentialIdentity {
            prepareInterfaceToProvideCredential(for: identity)
        }
    }

    // MARK: Verification codes (iOS 18)

    /// "Verification codes" on a one-time code field: Face ID, then the site's codes first.
    @available(iOS 18.0, *)
    override func prepareOneTimeCodeCredentialList(for serviceIdentifiers: [ASCredentialServiceIdentifier]) {
        host = serviceIdentifiers.lazy.compactMap(Self.hostOf).first ?? ""
        ask = .code
        unlock()
    }

    /// "Passkeys" in a sign-in page's sheet: the site's passkeys first, then its passwords.
    @available(iOS 17.0, *)
    override func prepareCredentialList(
        for serviceIdentifiers: [ASCredentialServiceIdentifier],
        requestParameters: ASPasskeyCredentialRequestParameters
    ) {
        host = requestParameters.relyingPartyIdentifier.lowercased()
        ask = .passkey(rp: requestParameters.relyingPartyIdentifier, hash: requestParameters.clientDataHash)
        unlock()
    }

    /// A site makes a passkey and the person picked Cozy Safe: Face ID, then where it goes.
    @available(iOS 17.0, *)
    override func prepareInterface(forPasskeyRegistration registrationRequest: ASCredentialRequest) {
        guard let request = registrationRequest as? ASPasskeyCredentialRequest,
              let identity = request.credentialIdentity as? ASPasskeyCredentialIdentity,
              request.supportedAlgorithms.contains(ASCOSEAlgorithmIdentifier.ES256)
        else {
            return extensionContext.cancelRequest(withError: NSError(
                domain: ASExtensionErrorDomain, code: ASExtensionError.failed.rawValue))
        }
        host = identity.relyingPartyIdentifier.lowercased()
        ask = .make(rp: identity.relyingPartyIdentifier, user: identity.userName,
                    handle: identity.userHandle, hash: request.clientDataHash)
        unlock()
    }

    // MARK: Saving passwords (iOS 26.2)

    /// iOS offers to save what a form had: never without Face ID.
    @available(iOS 26.2, *)
    override func performWithoutUserInteractionIfPossible(savePasswordRequest: ASSavePasswordRequest) {
        extensionContext.cancelRequest(withError: NSError(
            domain: ASExtensionErrorDomain, code: ASExtensionError.userInteractionRequired.rawValue))
    }

    /// The person picked Cozy Safe to save it: Face ID, then where it goes.
    @available(iOS 26.2, *)
    override func prepareInterface(for savePasswordRequest: ASSavePasswordRequest) {
        host = Self.hostOf(savePasswordRequest.serviceIdentifier) ?? ""
        ask = .save(user: savePasswordRequest.credential.user, password: savePasswordRequest.credential.password)
        unlock()
    }

    /// `github.com` from a domain or a web address, without "www.".
    private static func hostOf(_ s: ASCredentialServiceIdentifier) -> String? {
        let raw = s.type == .URL ? (URL(string: s.identifier)?.host ?? s.identifier) : s.identifier
        let h = raw.lowercased()
        return h.isEmpty ? nil : (h.hasPrefix("www.") ? String(h.dropFirst(4)) : h)
    }

    /// The same rule as the app's `hostMatches` (lib/autofill.dart).
    private static func matches(_ host: String, _ hosts: [String]) -> Bool {
        guard host.contains(".") else { return false }
        return hosts.contains { raw in
            let s = raw.lowercased()
            return !s.isEmpty && (host == s || host.hasSuffix("." + s) || s.hasSuffix("." + host))
        }
    }

    // MARK: - Opening the vault

    @objc private func unlock() {
        guard shown else {
            pending = true
            return
        }
        guard !unlocking, !open else { return }
        guard let support = Self.support else {
            return show(text("Open Cozy Safe once, then try again."), retry: false)
        }
        // Face ID shows its own sheet: nothing of ours behind it, or it looks like two.
        waiting()
        unlocking = true
        retry.isEnabled = false
        let library = support.appendingPathComponent("library").path
        let reason = form ? lockHeading : text("Open your vault to fill a password.")
        let group = Self.group
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = Self.readKey(group: group, reason: reason)
            DispatchQueue.main.async { self?.opened(result, library: library, support: support) }
        }
    }

    private enum KeyResult { case key(Data), none(OSStatus), cancelled }

    /// The Face ID key (lib/biometric.dart: service "cozysafe.biometric", account
    /// "vault-unlock-key", a base64 string); iOS asks for Face ID to read it.
    private static func readKey(group: String, reason: String) -> KeyResult {
        let context = LAContext()
        context.localizedReason = reason
        // Face ID first, on its own: the Keychain then reads with the context it opened,
        // without showing anything itself.
        let done = DispatchSemaphore(value: 0)
        var passed = false
        var failure: LAError.Code?
        context.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, localizedReason: reason) { ok, error in
            passed = ok
            failure = (error as? LAError)?.code
            done.signal()
        }
        done.wait()
        if !passed {
            switch failure {
            case .biometryNotEnrolled?, .biometryNotAvailable?: return .none(Int32(failure!.rawValue))
            default: return .cancelled
            }
        }
        context.interactionNotAllowed = true
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "cozysafe.biometric",
            kSecAttrAccount as String: "vault-unlock-key",
            kSecAttrAccessGroup as String: group,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
            kSecUseAuthenticationContext as String: context,
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecUserCanceled || status == errSecAuthFailed { return .cancelled }
        guard status == errSecSuccess else { return .none(status) }
        guard let data = item as? Data, let b64 = String(data: data, encoding: .utf8),
              let key = Data(base64Encoded: b64)
        else { return .none(1) }
        return .key(key)
    }

    private func opened(_ result: KeyResult, library: String, support: URL) {
        unlocking = false
        retry.isEnabled = true
        var key: Data
        switch result {
        case .cancelled:
            return show(lockMessage)
        case .none(let status):
            // The Keychain's code helps tell a key that was never shared from one that can't be read.
            return show(text("Turn on Face ID in Cozy Safe and open your vault there once.") + " (\(status))", retry: false)
        case .key(let k):
            key = k
        }
        let info = key.withUnsafeBytes { raw -> [String: Any]? in
            guard let base = raw.bindMemory(to: UInt8.self).baseAddress else { return nil }
            return Self.json(cs_ext_open(library, base, raw.count)) as? [String: Any]
        }
        key.resetBytes(in: 0..<key.count)
        guard let vault = info, let id = vault["id"] as? String else {
            return show(text("Couldn't open your vault. Open Cozy Safe and try again."), retry: false)
        }
        open = true
        vaultName = vault["name"] as? String ?? ""
        chipLabel.text = vaultName
        chip.isHidden = vaultName.isEmpty
        // Settings, Fill passwords, "Use passwords in this vault" (lib/autofill.dart).
        let off = (try? String(contentsOf: support.appendingPathComponent("autofill-\(id)"), encoding: .utf8)) == "0"
        if off {
            close()
            return show(text("Filling is off for this vault (Cozy Safe, Settings, Fill passwords)."), retry: false)
        }
        all = (Self.json(cs_ext_logins()) as? [[String: Any]] ?? []).map { l in
            let keys = (l["passkeys"] as? [[String: Any]] ?? []).map {
                Passkey(rp: $0["rp"] as? String ?? "", id: $0["id"] as? String ?? "",
                        user: $0["user"] as? String ?? "", handle: $0["handle"] as? String ?? "")
            }
            return Login(id: l["id"] as? String ?? "", kind: l["kind"] as? String ?? "login",
                         otp: l["otp"] as? Bool ?? false, name: l["name"] as? String ?? "",
                         account: l["account"] as? String ?? "", hosts: l["hosts"] as? [String] ?? [],
                         passkeys: keys)
        }.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        switch ask {
        case .fill:
            if let wanted, all.contains(where: { $0.id == wanted && $0.kind == "login" }) { return fill(wanted) }
        case .code:
            if let wanted, all.contains(where: { $0.id == wanted && $0.otp }) { return giveCode(wanted) }
        case .passkey:
            if let wanted, let wantedPasskey,
               let login = all.first(where: { $0.id == wanted }),
               let key = login.passkeys.first(where: { $0.id == wantedPasskey })
            {
                return signIn(login, key)
            }
        case .make(_, let user, _, _):
            existing = all.first {
                Self.matches(host, $0.hosts) && $0.account.caseInsensitiveCompare(user) == .orderedSame
            }
            attach = existing != nil
        case .save(let user, _):
            existing = all.first {
                $0.kind == "login" && Self.matches(host, $0.hosts)
                    && $0.account.caseInsensitiveCompare(user) == .orderedSame
            }
            attach = existing != nil
        }
        mine = all.filter { Self.matches(host, $0.hosts) || $0.passkeys.contains { $0.rp == host } }
        others = all.filter { l in !mine.contains { $0.id == l.id } }
        lockStack.isHidden = true
        if form {
            buildSheet()
            sheet.isHidden = false
            return
        }
        topBar.isHidden = true
        nav.isHidden = false
        table.isHidden = false
        table.reloadData()
    }

    /// A string from the Rust library, parsed, then wiped and freed.
    private static func json(_ p: UnsafeMutablePointer<CChar>?) -> Any? {
        guard let p else { return nil }
        defer { cs_ext_free(p) }
        let data = Data(bytes: p, count: strlen(p))
        return try? JSONSerialization.jsonObject(with: data)
    }

    private func close() {
        if open {
            cs_ext_lock()
            open = false
        }
    }

    // MARK: - The list

    private func shown(_ list: [Login]) -> [Login] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return list }
        return list.filter {
            $0.name.lowercased().contains(q) || $0.account.lowercased().contains(q)
                || $0.hosts.contains { $0.lowercased().contains(q) }
        }
    }

    private var making: Bool { if case .make = ask { return true } else { return false } }
    private var saving: Bool { if case .save = ask { return true } else { return false } }
    /// Making a passkey or saving a password: one page that asks where it goes.
    private var form: Bool { making || saving }
    private var passkeyAsk: Bool { if case .passkey = ask { return true } else { return false } }
    private var codeAsk: Bool { if case .code = ask { return true } else { return false } }

    /// The sections shown: a title and rows (an empty site section says it has nothing).
    private var sections: [(title: String?, rows: [Row])] {
        if codeAsk {
            let coded = all.filter(\.otp)
            let site = shown(coded.filter { Self.matches(host, $0.hosts) })
            let rest = shown(coded.filter { !Self.matches(host, $0.hosts) })
            var out: [(String?, [Row])] = [
                (host.isEmpty ? text("Verification codes") : String(format: text("For %@"), host), site.map { .code($0) }),
            ]
            if !rest.isEmpty { out.append((host.isEmpty ? nil : text("Verification codes"), rest.map { .code($0) })) }
            return out
        }
        var out: [(String?, [Row])] = []
        if passkeyAsk {
            let keys = shown(mine).flatMap { l in
                l.passkeys.filter { $0.rp == host }.map { Row.passkey(l, $0) }
            }
            out.append((text("Passkeys"), keys))
        }
        let site = shown(mine).filter { $0.kind == "login" && (!passkeyAsk || $0.hosts.contains { Self.matches(host, [$0]) }) }
        out.append((host.isEmpty ? nil : String(format: text("For %@"), host), site.map { .password($0) }))
        let rest = shown(others).filter { $0.kind == "login" }
        if !rest.isEmpty { out.append((text("Other passwords"), rest.map { .password($0) })) }
        return out
    }

    func numberOfSections(in tableView: UITableView) -> Int { sections.count }

    func tableView(_ tableView: UITableView, numberOfRowsInSection s: Int) -> Int {
        let rows = sections[s].rows
        // The first section always shows, to say when it has nothing.
        return rows.isEmpty && s == 0 && query.isEmpty ? 1 : rows.count
    }

    func tableView(_ tableView: UITableView, titleForHeaderInSection s: Int) -> String? {
        return sections[s].title
    }

    func tableView(_ tableView: UITableView, cellForRowAt path: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell(style: .subtitle, reuseIdentifier: nil)
        let rows = sections[path.section].rows
        if rows.isEmpty {
            cell.textLabel?.text = codeAsk
                ? text("No verification code for this site")
                : passkeyAsk && path.section == 0
                ? text("No passkey saved for this site")
                : (host.isEmpty ? text("No passwords yet") : text("No password saved for this site"))
            cell.textLabel?.textColor = .secondaryLabel
            cell.selectionStyle = .none
            return cell
        }
        switch rows[path.row] {
        case .password(let login):
            cell.textLabel?.text = login.name
            cell.detailTextLabel?.text = login.account
            cell.imageView?.image = UIImage(systemName: "key.fill")
        case .passkey(let login, let key):
            cell.textLabel?.text = login.name
            cell.detailTextLabel?.text = text("Passkey") + " · " + (key.user.isEmpty ? login.account : key.user)
            cell.imageView?.image = UIImage(systemName: "person.badge.key.fill")
        case .code(let login):
            cell.textLabel?.text = login.name
            cell.detailTextLabel?.text = login.account
            cell.imageView?.image = UIImage(systemName: "123.rectangle.fill")
        }
        cell.detailTextLabel?.textColor = .secondaryLabel
        cell.imageView?.tintColor = .systemBlue
        return cell
    }

    func tableView(_ tableView: UITableView, didSelectRowAt path: IndexPath) {
        tableView.deselectRow(at: path, animated: true)
        let rows = sections[path.section].rows
        guard path.row < rows.count else { return }
        switch rows[path.row] {
        case .password(let login): fill(login.id)
        case .passkey(let login, let key): signIn(login, key)
        case .code(let login): giveCode(login.id)
        }
    }

    // MARK: - Saving

    /// The save page: the site's tile, what is saved, where it goes when the vault has the
    /// login already, and the button's words for that choice.
    private func buildSheet() {
        sheetStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        choices = []
        revealed = false
        let site: String, user: String, password: String?
        switch ask {
        case .make(let rp, let u, _, _): (site, user, password) = (rp, u, nil)
        case .save(let u, let p): (site, user, password) = (host, u, p)
        default: return
        }
        let updating = saving && existing != nil
        let title = making ? text("Save a passkey") : (updating ? text("Update password?") : text("Save password"))
        let sub = updating ? String(format: text("%@ is already in your vault"), user)
            : (site.isEmpty ? user : String(format: text("for %@"), site))
        let top = hero(site: site, title: title, sub: sub)
        sheetStack.addArrangedSubview(top)

        var rows: [UIView] = []
        if !updating && !user.isEmpty { rows.append(row("person.fill", text("Account"), user).0) }
        if let password { rows.append(passwordRow(password, key: updating ? text("New password") : text("Password"))) }
        if existing == nil && !site.isEmpty { rows.append(row("globe", text("Website"), site).0) }
        let details = card(rows)
        sheetStack.addArrangedSubview(details)

        if let existing {
            sheetStack.setCustomSpacing(18, after: details)
            let label = UILabel()
            label.text = text("Where it goes")
            label.font = Self.font(13, .semibold, .footnote)
            label.textColor = .secondaryLabel
            label.adjustsFontForContentSizeCategory = true
            let heading = UIStackView(arrangedSubviews: [label])
            heading.isLayoutMarginsRelativeArrangement = true
            heading.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 0, leading: 4, bottom: 0, trailing: 4)
            sheetStack.addArrangedSubview(heading)
            sheetStack.setCustomSpacing(8, after: heading)
            let first = Choice(
                title: saving ? text("Update password") : String(format: text("In the %@ login you already have"), existing.name),
                detail: saving ? text("Replace the old password with the new one") : text("One login keeps both the password and the passkey"))
            let second = Choice(
                title: saving ? text("Keep both") : text("As a login of its own"),
                detail: saving ? text("Add a new login, the old one stays as it is")
                    : String(format: text("The %@ login stays as it is"), existing.name))
            choices = [first, second]
            for c in choices {
                c.addTarget(self, action: #selector(choose(_:)), for: .touchUpInside)
                sheetStack.addArrangedSubview(c)
            }
            sheetStack.setCustomSpacing(8, after: first)
        } else {
            sheetStack.setCustomSpacing(14, after: details)
            sheetStack.addArrangedSubview(note(making
                ? String(format: text("Next time you sign in to %@, Face ID is all it takes. The key stays in your vault."), site)
                : text("The password is encrypted in your vault. Next time, tap the sign-in field for a suggestion.")))
        }
        saveButton.isEnabled = true
        refreshChoice()
    }

    private func refreshChoice() {
        for (i, c) in choices.enumerated() { c.isSelected = (i == 0) == attach }
        saveButton.configuration?.title = making ? text("Save passkey")
            : (existing != nil && attach ? text("Update password") : text("Save password"))
    }

    @objc private func choose(_ sender: Choice) {
        attach = sender === choices.first
        refreshChoice()
    }

    @objc private func saveTapped() {
        saveButton.isEnabled = false
        making ? make() : savePassword()
    }

    /// The site's first letter on a colour of its own, with a badge for a passkey or a password.
    private func hero(site: String, title: String, sub: String) -> UIView {
        let tile = UIView()
        tile.backgroundColor = Self.tint(site)
        tile.layer.cornerRadius = 17
        tile.layer.cornerCurve = .continuous
        tile.translatesAutoresizingMaskIntoConstraints = false
        let letter = UILabel()
        letter.text = Self.niceName(site).first.map { String($0).uppercased() } ?? ""
        letter.font = .systemFont(ofSize: 26, weight: .bold)
        letter.textColor = .white
        letter.translatesAutoresizingMaskIntoConstraints = false
        tile.addSubview(letter)
        // The badge sits in a ring of the page's colour, over the tile's corner.
        let ring = UIView()
        ring.backgroundColor = .systemGroupedBackground
        ring.layer.cornerRadius = 16
        ring.translatesAutoresizingMaskIntoConstraints = false
        let badge = UIImageView(image: UIImage(systemName: making ? "person.badge.key.fill" : "key.fill",
                                               withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .semibold)))
        badge.contentMode = .center
        badge.tintColor = .label
        badge.backgroundColor = .secondarySystemGroupedBackground
        badge.layer.cornerRadius = 13
        badge.translatesAutoresizingMaskIntoConstraints = false
        ring.addSubview(badge)
        let holder = UIView()
        holder.addSubview(tile)
        holder.addSubview(ring)
        holder.accessibilityElementsHidden = true
        NSLayoutConstraint.activate([
            holder.widthAnchor.constraint(equalToConstant: 60),
            holder.heightAnchor.constraint(equalToConstant: 60),
            tile.topAnchor.constraint(equalTo: holder.topAnchor),
            tile.leadingAnchor.constraint(equalTo: holder.leadingAnchor),
            tile.trailingAnchor.constraint(equalTo: holder.trailingAnchor),
            tile.bottomAnchor.constraint(equalTo: holder.bottomAnchor),
            letter.centerXAnchor.constraint(equalTo: tile.centerXAnchor),
            letter.centerYAnchor.constraint(equalTo: tile.centerYAnchor),
            ring.widthAnchor.constraint(equalToConstant: 32),
            ring.heightAnchor.constraint(equalToConstant: 32),
            ring.trailingAnchor.constraint(equalTo: tile.trailingAnchor, constant: 9),
            ring.bottomAnchor.constraint(equalTo: tile.bottomAnchor, constant: 9),
            badge.widthAnchor.constraint(equalToConstant: 26),
            badge.heightAnchor.constraint(equalToConstant: 26),
            badge.centerXAnchor.constraint(equalTo: ring.centerXAnchor),
            badge.centerYAnchor.constraint(equalTo: ring.centerYAnchor),
        ])
        let head = UILabel()
        head.text = title
        head.font = Self.font(21, .bold, .title2)
        head.numberOfLines = 0
        head.textAlignment = .center
        head.adjustsFontForContentSizeCategory = true
        head.accessibilityTraits = .header
        let line = UILabel()
        line.text = sub
        line.font = Self.font(14, .regular, .subheadline)
        line.textColor = .secondaryLabel
        line.numberOfLines = 0
        line.textAlignment = .center
        line.adjustsFontForContentSizeCategory = true
        let stack = UIStackView(arrangedSubviews: [holder, head, line])
        stack.axis = .vertical
        stack.alignment = .center
        stack.setCustomSpacing(14, after: holder)
        stack.setCustomSpacing(5, after: head)
        stack.isLayoutMarginsRelativeArrangement = true
        stack.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 14, leading: 4, bottom: 18, trailing: 4)
        return stack
    }

    /// One line of the card: a small icon, what it is, and its value.
    private func row(_ symbol: String, _ key: String, _ value: String, trailing: UIView? = nil) -> (UIView, UILabel) {
        let icon = UIImageView(image: UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold)))
        icon.contentMode = .center
        icon.tintColor = .label
        icon.backgroundColor = .tertiarySystemFill
        icon.layer.cornerRadius = 9
        icon.layer.cornerCurve = .continuous
        icon.translatesAutoresizingMaskIntoConstraints = false
        let k = UILabel()
        k.text = key
        k.font = Self.font(12, .regular, .caption1)
        k.textColor = .secondaryLabel
        k.adjustsFontForContentSizeCategory = true
        let v = UILabel()
        v.text = value
        v.font = Self.font(16, .medium)
        v.lineBreakMode = .byTruncatingMiddle
        v.adjustsFontForContentSizeCategory = true
        let words = UIStackView(arrangedSubviews: [k, v])
        words.axis = .vertical
        words.spacing = 1
        let line = UIStackView(arrangedSubviews: [icon] + [words] + (trailing.map { [$0] } ?? []))
        line.spacing = 11
        line.alignment = .center
        line.isLayoutMarginsRelativeArrangement = true
        line.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 11, leading: 13, bottom: 11, trailing: 13)
        NSLayoutConstraint.activate([
            icon.widthAnchor.constraint(equalToConstant: 30),
            icon.heightAnchor.constraint(equalToConstant: 30),
        ])
        words.isAccessibilityElement = true
        words.accessibilityLabel = key
        words.accessibilityValue = value
        return (line, v)
    }

    private static let hidden = String(repeating: "•", count: 12)

    /// The password, hidden until the eye is tapped.
    private func passwordRow(_ password: String, key: String) -> UIView {
        let eye = UIButton(type: .system)
        eye.tintColor = .secondaryLabel
        eye.translatesAutoresizingMaskIntoConstraints = false
        eye.widthAnchor.constraint(equalToConstant: 36).isActive = true
        eye.heightAnchor.constraint(equalToConstant: 36).isActive = true
        let (line, value) = row("key.fill", key, Self.hidden, trailing: eye)
        let words = value.superview
        let refresh = { [weak self, weak eye, weak value, weak words] in
            guard let self, let eye, let value else { return }
            value.text = self.revealed ? password : Self.hidden
            value.numberOfLines = self.revealed ? 0 : 1
            value.lineBreakMode = self.revealed ? .byCharWrapping : .byTruncatingMiddle
            value.font = self.revealed ? UIFontMetrics.default.scaledFont(for: .monospacedSystemFont(ofSize: 15, weight: .medium))
                : Self.font(16, .medium)
            eye.setImage(UIImage(systemName: self.revealed ? "eye.slash" : "eye"), for: .normal)
            eye.accessibilityLabel = self.revealed ? self.text("Hide password") : self.text("Show password")
            // VoiceOver reads it only once it shows.
            words?.accessibilityValue = self.revealed ? password : nil
        }
        refresh()
        eye.addAction(UIAction { [weak self] _ in
            self?.revealed.toggle()
            refresh()
        }, for: .touchUpInside)
        return line
    }

    /// Lines on a rounded card, with hairlines between them.
    private func card(_ rows: [UIView]) -> UIView {
        let stack = UIStackView()
        stack.axis = .vertical
        for (i, r) in rows.enumerated() {
            if i > 0 {
                let hair = UIView()
                hair.backgroundColor = .separator
                hair.translatesAutoresizingMaskIntoConstraints = false
                let pad = UIView()
                pad.addSubview(hair)
                NSLayoutConstraint.activate([
                    pad.heightAnchor.constraint(equalToConstant: 1 / max(view.traitCollection.displayScale, 1)),
                    hair.topAnchor.constraint(equalTo: pad.topAnchor),
                    hair.bottomAnchor.constraint(equalTo: pad.bottomAnchor),
                    hair.leadingAnchor.constraint(equalTo: pad.leadingAnchor, constant: 54),
                    hair.trailingAnchor.constraint(equalTo: pad.trailingAnchor),
                ])
                stack.addArrangedSubview(pad)
            }
            stack.addArrangedSubview(r)
        }
        stack.backgroundColor = .secondarySystemGroupedBackground
        stack.layer.cornerRadius = 14
        stack.layer.cornerCurve = .continuous
        stack.clipsToBounds = true
        return stack
    }

    /// A short line under the card, with a green shield.
    private func note(_ s: String) -> UIView {
        let shield = UIImageView(image: UIImage(systemName: "checkmark.shield.fill",
                                                withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold)))
        shield.tintColor = UIColor { $0.userInterfaceStyle == .dark
            ? UIColor(red: 0x5f / 255, green: 0xd1 / 255, blue: 0xa4 / 255, alpha: 1)
            : UIColor(red: 0x1f / 255, green: 0x7a / 255, blue: 0x5c / 255, alpha: 1) }
        shield.setContentHuggingPriority(.required, for: .horizontal)
        let label = UILabel()
        label.text = s
        label.font = Self.font(13, .regular, .footnote)
        label.textColor = .secondaryLabel
        label.numberOfLines = 0
        label.adjustsFontForContentSizeCategory = true
        let stack = UIStackView(arrangedSubviews: [shield, label])
        stack.spacing = 8
        stack.alignment = .firstBaseline
        stack.isLayoutMarginsRelativeArrangement = true
        stack.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 0, leading: 6, bottom: 0, trailing: 6)
        return stack
    }

    /// The app icon's green.
    private static let brand = UIColor(red: 0x2d / 255, green: 0x6b / 255, blue: 0x5a / 255, alpha: 1)

    /// A colour for a site, always the same one (white letters read on all of them).
    private static func tint(_ site: String) -> UIColor {
        let palette: [UInt32] = [0x2D6B5A, 0x24292F, 0x3B5BDB, 0xC2410C, 0x7C3AED, 0x0E7490, 0xBE123C, 0x4D7C0F]
        let n = site.unicodeScalars.reduce(UInt32(0)) { ($0 &* 31 &+ $1.value) & 0xFFFF }
        let c = palette[Int(n % UInt32(palette.count))]
        return UIColor(red: CGFloat(c >> 16 & 0xFF) / 255, green: CGFloat(c >> 8 & 0xFF) / 255,
                       blue: CGFloat(c & 0xFF) / 255, alpha: 1)
    }

    private static func font(_ size: CGFloat, _ weight: UIFont.Weight, _ style: UIFont.TextStyle = .body) -> UIFont {
        UIFontMetrics(forTextStyle: style).scaledFont(for: .systemFont(ofSize: size, weight: weight))
    }

    private static func titleFont(_ size: CGFloat) -> UIConfigurationTextAttributesTransformer {
        UIConfigurationTextAttributesTransformer { attrs in
            var out = attrs
            out.font = font(size, .semibold, .headline)
            return out
        }
    }

    /// Makes the key in the vault (Rust keeps it), tells iOS about it and hands back the
    /// public part.
    private func make() {
        guard #available(iOS 17.0, *), case .make(let rp, let user, let handle, let hash) = ask else { return }
        let login = attach ? existing?.id : nil
        let name = Self.niceName(rp)
        let made = Self.withOptional(login) { lid in
            name.withCString { n in rp.withCString { r in user.withCString { u in
                Self.b64url(handle).withCString { h in Self.json(cs_ext_passkey_create(lid, n, r, u, h)) }
            } } }
        } as? [String: Any]
        close()
        guard let made, let item = made["itemId"] as? String,
              let credB64 = made["credentialId"] as? String, let cred = Self.data(credB64),
              let att = (made["attestationObject"] as? String).flatMap(Self.data)
        else {
            return show(text("Couldn't save the passkey. Open Cozy Safe and try again."), retry: false)
        }
        // Offered on the keyboard and in the system's sheet from now on (the app sends
        // the whole list again the next time the vault opens).
        let identity = ASPasskeyCredentialIdentity(
            relyingPartyIdentifier: rp, userName: user, credentialID: cred, userHandle: handle,
            recordIdentifier: item)
        ASCredentialIdentityStore.shared.saveCredentialIdentities([identity]) { _, _ in }
        extensionContext.completeRegistrationRequest(using: ASPasskeyRegistrationCredential(
            relyingParty: rp, clientDataHash: hash, credentialID: cred, attestationObject: att))
    }

    /// Saves the form's password in the vault (Rust writes it), tells iOS it can offer that
    /// login from now on, and closes the vault.
    private func savePassword() {
        guard #available(iOS 26.2, *), case .save(let user, let password) = ask else { return }
        let login = attach ? existing?.id : nil
        let name = host.isEmpty ? user : Self.niceName(host)
        let site = host
        let saved = Self.withOptional(login) { lid in
            name.withCString { n in user.withCString { u in password.withCString { p in
                site.withCString { h in Self.json(cs_ext_save_password(lid, n, u, p, h)) }
            } } }
        } as? [String: Any]
        close()
        guard let item = saved?["itemId"] as? String else {
            return show(text("Couldn't save the vault. Check free space and try again."), retry: false)
        }
        if !site.isEmpty {
            let identity = ASPasswordCredentialIdentity(
                serviceIdentifier: ASCredentialServiceIdentifier(identifier: site, type: .domain),
                user: user, recordIdentifier: item)
            ASCredentialIdentityStore.shared.saveCredentialIdentities([identity]) { _, _ in }
        }
        extensionContext.completeSavePasswordRequest(completionHandler: nil)
    }

    /// Signs the site's challenge with one passkey and closes the vault.
    private func signIn(_ login: Login, _ key: Passkey) {
        guard #available(iOS 17.0, *), case .passkey(let rp, let hash) = ask else { return }
        let res = login.id.withCString { i in key.id.withCString { c in rp.withCString { r in
            hash.withUnsafeBytes { raw in
                Self.json(cs_ext_passkey_assert(i, c, r, raw.bindMemory(to: UInt8.self).baseAddress, raw.count))
            }
        } } } as? [String: Any]
        close()
        guard let res, let auth = (res["authenticatorData"] as? String).flatMap(Self.data),
              let sig = (res["signature"] as? String).flatMap(Self.data),
              let cred = Self.data(key.id)
        else {
            return show(text("Couldn't open your vault. Open Cozy Safe and try again."), retry: false)
        }
        let handle = (res["userHandle"] as? String).flatMap(Self.data) ?? Data()
        extensionContext.completeAssertionRequest(using: ASPasskeyAssertionCredential(
            userHandle: handle, relyingParty: rp, signature: sig, clientDataHash: hash,
            authenticatorData: auth, credentialID: cred))
    }

    /// `github.com` → `Github`: a login's name made from its site (as on Android's save page).
    private static func niceName(_ host: String) -> String {
        var parts = host.split(separator: ".").map(String.init)
        if parts.first == "www" { parts.removeFirst() }
        let main = parts.count >= 2 ? parts[parts.count - 2] : (parts.first ?? host)
        return main.isEmpty ? host : main.prefix(1).uppercased() + main.dropFirst()
    }

    private static func withOptional<T>(_ s: String?, _ body: (UnsafePointer<CChar>?) -> T) -> T {
        guard let s else { return body(nil) }
        return s.withCString { body($0) }
    }

    static func b64url(_ d: Data) -> String {
        d.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    static func data(_ s: String) -> Data? {
        var b = s.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while b.count % 4 != 0 { b += "=" }
        return Data(base64Encoded: b)
    }

    /// Hands the code of one item to iOS (worked out by Rust; the secret stays there).
    private func giveCode(_ id: String) {
        let res = id.withCString { Self.json(cs_ext_code($0)) } as? [String: Any]
        close()
        guard #available(iOS 18.0, *), let code = res?["code"] as? String else {
            return show(text("Couldn't open your vault. Open Cozy Safe and try again."), retry: false)
        }
        extensionContext.completeOneTimeCodeRequest(using: ASOneTimeCodeCredential(code: code))
    }

    /// Hands one login to iOS and closes the vault.
    private func fill(_ id: String) {
        let doc = id.withCString { Self.json(cs_ext_login($0)) } as? [String: Any]
        close()
        guard let doc else { return show(text("Couldn't open your vault. Open Cozy Safe and try again."), retry: false) }
        let user = doc["username"] as? String ?? ""
        let password = doc["password"] as? String ?? ""
        extensionContext.completeRequest(withSelectedCredential: ASPasswordCredential(user: user, password: password))
    }

    func updateSearchResults(for searchController: UISearchController) {
        query = searchController.searchBar.text ?? ""
        table.reloadData()
    }

    @objc private func cancel() {
        close()
        extensionContext.cancelRequest(withError: NSError(
            domain: ASExtensionErrorDomain, code: ASExtensionError.userCanceled.rawValue))
    }
}

/// One of two choices on the save page: a card with a round mark, outlined when picked.
/// The outline and the mark are views in front of views (not layer borders), so their
/// colours follow light and dark mode by themselves.
private final class Choice: UIControl {
    private let inner = UIView()
    private let radio = UIView()
    private let hole = UIView()
    private let dot = UIView()

    init(title: String, detail: String) {
        super.init(frame: .zero)
        layer.cornerRadius = 14
        layer.cornerCurve = .continuous
        inner.backgroundColor = .secondarySystemGroupedBackground
        inner.layer.cornerRadius = 12.5
        inner.layer.cornerCurve = .continuous
        radio.layer.cornerRadius = 10
        hole.layer.cornerRadius = 8.2
        dot.layer.cornerRadius = 4
        dot.backgroundColor = .secondarySystemGroupedBackground
        let head = UILabel()
        head.text = title
        head.font = UIFontMetrics(forTextStyle: .body).scaledFont(for: .systemFont(ofSize: 15, weight: .semibold))
        head.numberOfLines = 0
        head.adjustsFontForContentSizeCategory = true
        let sub = UILabel()
        sub.text = detail
        sub.font = UIFontMetrics(forTextStyle: .footnote).scaledFont(for: .systemFont(ofSize: 13))
        sub.textColor = .secondaryLabel
        sub.numberOfLines = 0
        sub.adjustsFontForContentSizeCategory = true
        let words = UIStackView(arrangedSubviews: [head, sub])
        words.axis = .vertical
        words.spacing = 2
        for v in [inner, radio, hole, dot, words] as [UIView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            v.isUserInteractionEnabled = false
        }
        addSubview(inner)
        inner.addSubview(radio)
        radio.addSubview(hole)
        hole.addSubview(dot)
        inner.addSubview(words)
        NSLayoutConstraint.activate([
            inner.topAnchor.constraint(equalTo: topAnchor, constant: 1.5),
            inner.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 1.5),
            inner.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -1.5),
            inner.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -1.5),
            radio.widthAnchor.constraint(equalToConstant: 20),
            radio.heightAnchor.constraint(equalToConstant: 20),
            radio.leadingAnchor.constraint(equalTo: inner.leadingAnchor, constant: 12),
            radio.topAnchor.constraint(equalTo: inner.topAnchor, constant: 12),
            hole.widthAnchor.constraint(equalToConstant: 16.4),
            hole.heightAnchor.constraint(equalToConstant: 16.4),
            hole.centerXAnchor.constraint(equalTo: radio.centerXAnchor),
            hole.centerYAnchor.constraint(equalTo: radio.centerYAnchor),
            dot.widthAnchor.constraint(equalToConstant: 8),
            dot.heightAnchor.constraint(equalToConstant: 8),
            dot.centerXAnchor.constraint(equalTo: hole.centerXAnchor),
            dot.centerYAnchor.constraint(equalTo: hole.centerYAnchor),
            words.leadingAnchor.constraint(equalTo: radio.trailingAnchor, constant: 11),
            words.trailingAnchor.constraint(equalTo: inner.trailingAnchor, constant: -12),
            words.topAnchor.constraint(equalTo: inner.topAnchor, constant: 11),
            words.bottomAnchor.constraint(equalTo: inner.bottomAnchor, constant: -11),
        ])
        isAccessibilityElement = true
        accessibilityLabel = title + ", " + detail
        refresh()
    }

    required init?(coder: NSCoder) { nil }

    override var isSelected: Bool { didSet { refresh() } }
    override var isHighlighted: Bool { didSet { alpha = isHighlighted ? 0.7 : 1 } }

    private func refresh() {
        backgroundColor = isSelected ? .label : .clear
        radio.backgroundColor = isSelected ? .label : .secondaryLabel
        hole.backgroundColor = isSelected ? .label : .secondarySystemGroupedBackground
        dot.isHidden = !isSelected
        accessibilityTraits = isSelected ? [.button, .selected] : .button
    }
}
