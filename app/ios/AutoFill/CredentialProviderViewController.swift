import AuthenticationServices
import UIKit

/// Cozy Safe's AutoFill extension (lib/autofill.dart): iOS lists it as a password provider
/// once the person turns it on in Settings, General, AutoFill & Passwords.
///
/// An extension gets about 120 MB, too little for Flutter or for the password's key
/// derivation (128 MiB), so this page is native and the vault opens only with the Face ID
/// key the app shares through the App Group. Nothing is read before Face ID.
///
/// First step (2026-12-21): the extension is built, signed and listed; opening the vault
/// comes next, so for now the page says so and closes.
class CredentialProviderViewController: ASCredentialProviderViewController {
    private let message = UILabel()

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemGroupedBackground

        let lock = UIImageView(image: UIImage(systemName: "lock.fill"))
        lock.tintColor = .secondaryLabel
        lock.contentMode = .scaleAspectFit
        lock.translatesAutoresizingMaskIntoConstraints = false

        let title = UILabel()
        title.text = "Cozy Safe"
        title.font = .preferredFont(forTextStyle: .title2)
        title.adjustsFontForContentSizeCategory = true

        message.text = NSLocalizedString("Filling from Cozy Safe is coming in the next update.", comment: "")
        message.font = .preferredFont(forTextStyle: .body)
        message.textColor = .secondaryLabel
        message.numberOfLines = 0
        message.textAlignment = .center
        message.adjustsFontForContentSizeCategory = true

        let close = UIButton(type: .system)
        close.setTitle(NSLocalizedString("Cancel", comment: ""), for: .normal)
        close.titleLabel?.font = .preferredFont(forTextStyle: .headline)
        close.addTarget(self, action: #selector(cancel), for: .touchUpInside)

        let stack = UIStackView(arrangedSubviews: [lock, title, message, close])
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 16
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            lock.heightAnchor.constraint(equalToConstant: 48),
            lock.widthAnchor.constraint(equalToConstant: 48),
            stack.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            stack.leadingAnchor.constraint(equalTo: view.layoutMarginsGuide.leadingAnchor, constant: 8),
            stack.trailingAnchor.constraint(equalTo: view.layoutMarginsGuide.trailingAnchor, constant: -8),
        ])
    }

    /// The list for a site (the key in the keyboard, or "Passwords" in a field's menu).
    override func prepareCredentialList(for serviceIdentifiers: [ASCredentialServiceIdentifier]) {}

    /// A login suggested on the keyboard: never filled without Face ID.
    override func provideCredentialWithoutUserInteraction(for credentialIdentity: ASPasswordCredentialIdentity) {
        extensionContext.cancelRequest(withError: NSError(
            domain: ASExtensionErrorDomain, code: ASExtensionError.userInteractionRequired.rawValue))
    }

    @objc private func cancel() {
        extensionContext.cancelRequest(withError: NSError(
            domain: ASExtensionErrorDomain, code: ASExtensionError.userCanceled.rawValue))
    }
}
