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

    private let table = UITableView(frame: .zero, style: .insetGrouped)
    private var navItem: UINavigationItem?
    private let search = UISearchController(searchResultsController: nil)
    private let message = UILabel()
    private let retry = UIButton(type: .system)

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

        let nav = UINavigationBar()
        nav.translatesAutoresizingMaskIntoConstraints = false
        let item = UINavigationItem(title: "Cozy Safe")
        navItem = item
        item.leftBarButtonItem = UIBarButtonItem(barButtonSystemItem: .cancel, target: self, action: #selector(cancel))
        nav.items = [item]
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

        message.numberOfLines = 0
        message.textAlignment = .center
        message.font = .preferredFont(forTextStyle: .body)
        message.textColor = .secondaryLabel
        message.adjustsFontForContentSizeCategory = true
        retry.setTitle(text("Unlock with Face ID"), for: .normal)
        retry.titleLabel?.font = .preferredFont(forTextStyle: .headline)
        retry.addTarget(self, action: #selector(unlock), for: .touchUpInside)
        let lock = UIImageView(image: UIImage(systemName: "lock.fill"))
        lock.tintColor = .secondaryLabel
        lock.contentMode = .scaleAspectFit
        let stack = UIStackView(arrangedSubviews: [lock, message, retry])
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 16
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.tag = 1
        view.addSubview(stack)

        NSLayoutConstraint.activate([
            nav.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            nav.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            nav.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            table.topAnchor.constraint(equalTo: nav.bottomAnchor),
            table.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            table.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            table.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            lock.heightAnchor.constraint(equalToConstant: 48),
            lock.widthAnchor.constraint(equalToConstant: 48),
            stack.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            stack.leadingAnchor.constraint(equalTo: view.layoutMarginsGuide.leadingAnchor, constant: 8),
            stack.trailingAnchor.constraint(equalTo: view.layoutMarginsGuide.trailingAnchor, constant: -8),
        ])
        show(text("Your passwords stay locked until Face ID."))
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

    private func show(_ text: String, retry: Bool = true) {
        message.text = text
        self.retry.isHidden = !retry
        table.isHidden = true
        view.viewWithTag(1)?.isHidden = false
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
        guard let support = Self.support else {
            return show(text("Open Cozy Safe once, then try again."), retry: false)
        }
        let library = support.appendingPathComponent("library").path
        let reason = text("Open your vault to fill a password.")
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
        var key: Data
        switch result {
        case .cancelled:
            return show(text("Your passwords stay locked until Face ID."))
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
        if form {
            table.tableHeaderView = nil
            navItem?.title = making ? text("Save a passkey") : text("Save to Cozy Safe")
        }
        view.viewWithTag(1)?.isHidden = true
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
        if form { return [] }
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

    func numberOfSections(in tableView: UITableView) -> Int { form ? (existing == nil ? 2 : 3) : sections.count }

    func tableView(_ tableView: UITableView, numberOfRowsInSection s: Int) -> Int {
        if form { return makeRows(s) }
        let rows = sections[s].rows
        // The first section always shows, to say when it has nothing.
        return rows.isEmpty && s == 0 && query.isEmpty ? 1 : rows.count
    }

    func tableView(_ tableView: UITableView, titleForHeaderInSection s: Int) -> String? {
        if form { return existing != nil && s == 1 ? text("Where it goes") : nil }
        return sections[s].title
    }

    func tableView(_ tableView: UITableView, titleForFooterInSection s: Int) -> String? {
        guard making, s == 0, case .make(let rp, _, _, _) = ask else { return nil }
        return String(format: text("Next time you sign in to %@, Face ID is all it takes. The key stays in your vault."), rp)
    }

    func tableView(_ tableView: UITableView, cellForRowAt path: IndexPath) -> UITableViewCell {
        if form { return makeCell(path) }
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
        if form { return makeTap(path) }
        let rows = sections[path.section].rows
        guard path.row < rows.count else { return }
        switch rows[path.row] {
        case .password(let login): fill(login.id)
        case .passkey(let login, let key): signIn(login, key)
        case .code(let login): giveCode(login.id)
        }
    }

    // MARK: - Making a passkey

    private func makeRows(_ s: Int) -> Int {
        if existing != nil && s == 1 { return 2 }
        return 1
    }

    private func makeCell(_ path: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell(style: .subtitle, reuseIdentifier: nil)
        let last = existing == nil ? 1 : 2
        switch path.section {
        case 0:
            let site: String, user: String
            switch ask {
            case .make(let rp, let u, _, _): (site, user) = (rp, u)
            case .save(let u, _): (site, user) = (host, u)
            default: (site, user) = (host, "")
            }
            cell.textLabel?.text = user.isEmpty ? site : user
            cell.textLabel?.font = .preferredFont(forTextStyle: .headline)
            cell.detailTextLabel?.text = site
            cell.detailTextLabel?.textColor = .secondaryLabel
            cell.imageView?.image = UIImage(systemName: making ? "person.badge.key.fill" : "key.fill")
            cell.imageView?.tintColor = .systemBlue
            cell.selectionStyle = .none
        case last:
            cell.textLabel?.text = making ? text("Save passkey") : text("Save")
            cell.textLabel?.textColor = .systemBlue
            cell.textLabel?.textAlignment = .center
            cell.textLabel?.font = .preferredFont(forTextStyle: .headline)
        default:
            let first = path.row == 0
            cell.textLabel?.text = saving
                ? (first ? text("Update password") : text("Keep both"))
                : (first ? text("With the password you already have") : text("As a login of its own"))
            if first, let existing {
                cell.detailTextLabel?.text = existing.name + " · " + existing.account
                cell.detailTextLabel?.textColor = .secondaryLabel
            }
            cell.accessoryType = (first == attach) ? .checkmark : .none
        }
        return cell
    }

    private func makeTap(_ path: IndexPath) {
        let last = existing == nil ? 1 : 2
        if path.section == last { return making ? make() : savePassword() }
        if existing != nil && path.section == 1 {
            attach = path.row == 0
            table.reloadSections(IndexSet(integer: 1), with: .none)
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
