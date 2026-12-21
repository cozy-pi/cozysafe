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
    private struct Login {
        let id: String
        let name: String
        let account: String
        let hosts: [String]
    }

    private var host = ""
    /// The login picked from the keyboard's suggestions, if that is how this was opened.
    private var wanted: String?
    private var mine: [Login] = []
    private var others: [Login] = []
    private var query = ""
    private var open = false

    private let table = UITableView(frame: .zero, style: .insetGrouped)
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

    private enum KeyResult { case key(Data), none, cancelled }

    /// The Face ID key (lib/biometric.dart: service "cozysafe.biometric", account
    /// "vault-unlock-key", a base64 string); iOS asks for Face ID to read it.
    private static func readKey(group: String, reason: String) -> KeyResult {
        let context = LAContext()
        context.localizedReason = reason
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
        guard status == errSecSuccess, let data = item as? Data,
              let b64 = String(data: data, encoding: .utf8), let key = Data(base64Encoded: b64)
        else { return .none }
        return .key(key)
    }

    private func opened(_ result: KeyResult, library: String, support: URL) {
        var key: Data
        switch result {
        case .cancelled:
            return show(text("Your passwords stay locked until Face ID."))
        case .none:
            return show(text("Turn on Face ID in Cozy Safe and open your vault there once."), retry: false)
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
        let all = (Self.json(cs_ext_logins()) as? [[String: Any]] ?? []).map {
            Login(id: $0["id"] as? String ?? "", name: $0["name"] as? String ?? "",
                  account: $0["account"] as? String ?? "", hosts: $0["hosts"] as? [String] ?? [])
        }.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        if let wanted, all.contains(where: { $0.id == wanted }) { return fill(wanted) }
        mine = all.filter { Self.matches(host, $0.hosts) }
        others = all.filter { !Self.matches(host, $0.hosts) }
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

    private func section(_ i: Int) -> [Login] { i == 0 ? shown(mine) : shown(others) }

    func numberOfSections(in tableView: UITableView) -> Int { 2 }

    func tableView(_ tableView: UITableView, numberOfRowsInSection s: Int) -> Int {
        // The site's section always shows, to say when it has nothing.
        s == 0 && section(0).isEmpty && query.isEmpty ? 1 : section(s).count
    }

    func tableView(_ tableView: UITableView, titleForHeaderInSection s: Int) -> String? {
        if s == 0 {
            if host.isEmpty { return nil }
            return String(format: text("For %@"), host)
        }
        return section(1).isEmpty ? nil : text("Other passwords")
    }

    func tableView(_ tableView: UITableView, cellForRowAt path: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell(style: .subtitle, reuseIdentifier: nil)
        let rows = section(path.section)
        if rows.isEmpty {
            cell.textLabel?.text = host.isEmpty ? text("No passwords yet") : text("No password saved for this site")
            cell.textLabel?.textColor = .secondaryLabel
            cell.selectionStyle = .none
            return cell
        }
        let login = rows[path.row]
        cell.textLabel?.text = login.name
        cell.detailTextLabel?.text = login.account
        cell.detailTextLabel?.textColor = .secondaryLabel
        cell.imageView?.image = UIImage(systemName: "key.fill")
        cell.imageView?.tintColor = .systemBlue
        return cell
    }

    func tableView(_ tableView: UITableView, didSelectRowAt path: IndexPath) {
        tableView.deselectRow(at: path, animated: true)
        let rows = section(path.section)
        guard path.row < rows.count else { return }
        fill(rows[path.row].id)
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
