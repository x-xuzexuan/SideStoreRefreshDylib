#if canImport(UIKit)
import Foundation
import UIKit
import UniformTypeIdentifiers

@_cdecl("sidestore_refresh_auto_init")
public func sidestore_refresh_auto_init() {
    DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
        RefreshOverlayManager.shared.install()
    }
}

@_cdecl("sidestore_refresh_present_panel")
public func sidestore_refresh_present_panel() {
    DispatchQueue.main.async {
        RefreshOverlayManager.shared.install()
        RefreshOverlayManager.shared.presentPanel()
    }
}

@MainActor
final class RefreshOverlayManager: NSObject {
    static let shared = RefreshOverlayManager()

    private var installed = false
    private weak var attachedWindow: UIWindow?

    func install() {
        guard !installed else { return }
        installed = true

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(attachGestureIfNeeded),
            name: UIApplication.didBecomeActiveNotification,
            object: nil
        )
        attachGestureIfNeeded()
    }

    @objc func attachGestureIfNeeded() {
        guard let window = Self.activeKeyWindow() else { return }
        if attachedWindow === window { return }

        let tap = UITapGestureRecognizer(target: self, action: #selector(presentPanel))
        tap.numberOfTouchesRequired = 3
        tap.numberOfTapsRequired = 2
        tap.cancelsTouchesInView = false
        window.addGestureRecognizer(tap)
        attachedWindow = window
    }

    @objc func presentPanel() {
        guard let topVC = Self.topViewController() else { return }
        if topVC is RefreshPanelViewController || topVC.presentedViewController is RefreshPanelViewController {
            return
        }
        let nav = UINavigationController(rootViewController: RefreshPanelViewController())
        nav.modalPresentationStyle = .formSheet
        topVC.present(nav, animated: true)
    }

    static func activeKeyWindow() -> UIWindow? {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap { $0.windows }
            .first { $0.isKeyWindow }
            ?? UIApplication.shared.windows.first { $0.isKeyWindow }
    }

    static func topViewController(base: UIViewController? = nil) -> UIViewController? {
        let root = base ?? activeKeyWindow()?.rootViewController
        if let nav = root as? UINavigationController {
            return topViewController(base: nav.visibleViewController)
        }
        if let tab = root as? UITabBarController, let selected = tab.selectedViewController {
            return topViewController(base: selected)
        }
        if let presented = root?.presentedViewController {
            return topViewController(base: presented)
        }
        return root
    }
}

@MainActor
private final class RefreshPanelViewController: UIViewController, UIDocumentPickerDelegate {
    private static weak var active: RefreshPanelViewController?

    private enum DefaultsKey {
        static let appleID = "sidestore.refresh.ui.apple_id"
        static let pairingContent = "sidestore.refresh.ui.pairing_content"
        static let pairingName = "sidestore.refresh.ui.pairing_name"
        static let teamID = "sidestore.refresh.ui.team_id"
    }

    private let appleIDField = UITextField()
    private let passwordField = UITextField()
    private let teamIDField = UITextField()
    private let savePasswordSwitch = UISwitch()
    private let pairingLabel = UILabel()
    private let logView = UITextView()

    override func viewDidLoad() {
        super.viewDidLoad()
        Self.active = self
        title = "SideStore 7天续签"
        view.backgroundColor = .systemBackground

        navigationItem.rightBarButtonItem = UIBarButtonItem(
            barButtonSystemItem: .close,
            target: self,
            action: #selector(closeTapped)
        )

        setupUI()
        registerCallback()
        loadSavedDefaults()
    }

    private func setupUI() {
        let scroll = UIScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scroll)

        let stack = UIStackView()
        stack.axis = .vertical
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(stack)

        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            stack.topAnchor.constraint(equalTo: scroll.topAnchor, constant: 16),
            stack.leadingAnchor.constraint(equalTo: scroll.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: scroll.trailingAnchor, constant: -16),
            stack.bottomAnchor.constraint(equalTo: scroll.bottomAnchor, constant: -16),
            stack.widthAnchor.constraint(equalTo: scroll.widthAnchor, constant: -32),
        ])

        let bundleLabel = UILabel()
        bundleLabel.font = .preferredFont(forTextStyle: .footnote)
        bundleLabel.textColor = .secondaryLabel
        bundleLabel.text = "当前 Bundle ID: \(Bundle.main.bundleIdentifier ?? "未知")\n提示：三指双击任意界面可随时呼出此面板"
        bundleLabel.numberOfLines = 0
        stack.addArrangedSubview(bundleLabel)

        configureTextField(appleIDField, placeholder: "Apple ID 邮箱", keyboard: .emailAddress)
        configureTextField(passwordField, placeholder: "Apple ID 密码（已保存会话可留空）", secure: true)
        configureTextField(teamIDField, placeholder: "Team ID（可选，登录后自动获取）")

        stack.addArrangedSubview(appleIDField)
        stack.addArrangedSubview(passwordField)
        stack.addArrangedSubview(teamIDField)

        let saveRow = UIStackView()
        saveRow.axis = .horizontal
        saveRow.alignment = .center
        let saveLabel = UILabel()
        saveLabel.text = "保存密码到 Keychain"
        saveLabel.font = .preferredFont(forTextStyle: .subheadline)
        saveRow.addArrangedSubview(saveLabel)
        saveRow.addArrangedSubview(savePasswordSwitch)
        savePasswordSwitch.isOn = true
        stack.addArrangedSubview(saveRow)

        let loginButton = makeButton(title: "1. 登录 Apple ID", color: .systemBlue, action: #selector(loginTapped))
        stack.addArrangedSubview(loginButton)

        pairingLabel.font = .preferredFont(forTextStyle: .footnote)
        pairingLabel.textColor = .secondaryLabel
        pairingLabel.numberOfLines = 0
        stack.addArrangedSubview(pairingLabel)

        let pairingButton = makeButton(title: "2. 选择 Pairing File (.mobiledevicepairing)", color: .systemIndigo, action: #selector(pickPairingTapped))
        stack.addArrangedSubview(pairingButton)

        let refreshButton = makeButton(title: "3. 立即续签 (需开启 10.7.0.1 回环)", color: .systemGreen, action: #selector(refreshTapped))
        stack.addArrangedSubview(refreshButton)

        logView.isEditable = false
        logView.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        logView.backgroundColor = .secondarySystemBackground
        logView.layer.cornerRadius = 8
        logView.heightAnchor.constraint(equalToConstant: 220).isActive = true
        stack.addArrangedSubview(logView)
    }

    private func configureTextField(
        _ field: UITextField,
        placeholder: String,
        keyboard: UIKeyboardType = .default,
        secure: Bool = false
    ) {
        field.placeholder = placeholder
        field.borderStyle = .roundedRect
        field.autocapitalizationType = .none
        field.autocorrectionType = .no
        field.keyboardType = keyboard
        field.isSecureTextEntry = secure
    }

    private func makeButton(title: String, color: UIColor, action: Selector) -> UIButton {
        let button = UIButton(type: .system)
        button.setTitle(title, for: .normal)
        button.setTitleColor(.white, for: .normal)
        button.backgroundColor = color
        button.layer.cornerRadius = 8
        button.titleLabel?.font = .boldSystemFont(ofSize: 15)
        button.heightAnchor.constraint(equalToConstant: 44).isActive = true
        button.addTarget(self, action: action, for: .touchUpInside)
        return button
    }

    private func loadSavedDefaults() {
        let defaults = UserDefaults.standard
        appleIDField.text = defaults.string(forKey: DefaultsKey.appleID)
        teamIDField.text = defaults.string(forKey: DefaultsKey.teamID)
        if let name = defaults.string(forKey: DefaultsKey.pairingName),
           let content = defaults.string(forKey: DefaultsKey.pairingContent), !content.isEmpty {
            pairingLabel.text = "已加载 Pairing File: \(name) (\(content.count) 字节)"
        } else {
            pairingLabel.text = "未选择 Pairing File（续签前请先导入）"
        }
    }

    private func registerCallback() {
        sidestore_refresh_init({ jsonPtr, _ in
            guard let jsonPtr else { return }
            let json = String(cString: jsonPtr)
            Task { @MainActor in
                RefreshPanelViewController.active?.handleEventJSON(json)
            }
        }, nil)
    }

    private func appendLog(_ text: String) {
        let prefix = logView.text.isEmpty ? "" : "\n"
        logView.text += "\(prefix)\(text)"
        let range = NSRange(location: max(logView.text.count - 1, 0), length: 1)
        logView.scrollRangeToVisible(range)
    }

    private func handleEventJSON(_ json: String) {
        appendLog(json)
        guard let data = json.data(using: .utf8),
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let event = obj["event"] as? String
        else { return }

        switch event {
        case "two_factor_request":
            promptTwoFactor(obj)
        case "login_result":
            if let ok = obj["ok"] as? Bool, ok, let team = obj["team_id"] as? String {
                teamIDField.text = team
                UserDefaults.standard.set(team, forKey: DefaultsKey.teamID)
            }
        default:
            break
        }
    }

    private func promptTwoFactor(_ obj: [String: Any]) {
        let mode = (obj["mode"] as? String) ?? "trustedDevice"
        let alert = UIAlertController(
            title: "需要两步验证 (\(mode))",
            message: "请输入 6 位 Apple 验证码",
            preferredStyle: .alert
        )
        alert.addTextField { tf in
            tf.placeholder = "6 位验证码"
            tf.keyboardType = .numberPad
        }
        alert.addAction(UIAlertAction(title: "取消", style: .cancel) { _ in
            let cancelJSON = "{\"type\":\"cancel\"}"
            cancelJSON.withCString { _ = sidestore_refresh_submit_two_factor($0) }
        })
        alert.addAction(UIAlertAction(title: "提交", style: .default) { _ in
            let code = alert.textFields?.first?.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let payload: [String: Any] = ["type": "code", "code": code]
            if let data = try? JSONSerialization.data(withJSONObject: payload),
               let str = String(data: data, encoding: .utf8) {
                str.withCString { _ = sidestore_refresh_submit_two_factor($0) }
            }
        })
        present(alert, animated: true)
    }

    @objc private func closeTapped() {
        dismiss(animated: true)
    }

    @objc private func loginTapped() {
        let appleID = appleIDField.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let password = passwordField.text ?? ""
        let teamID = teamIDField.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        UserDefaults.standard.set(appleID, forKey: DefaultsKey.appleID)
        if !teamID.isEmpty {
            UserDefaults.standard.set(teamID, forKey: DefaultsKey.teamID)
        }

        var payload: [String: Any] = [
            "apple_id": appleID,
            "save_password": savePasswordSwitch.isOn,
            "keychain_service": "sidestore.refresh",
        ]
        if !password.isEmpty { payload["password"] = password }
        if !teamID.isEmpty { payload["team_id"] = teamID }

        guard let data = try? JSONSerialization.data(withJSONObject: payload),
              let json = String(data: data, encoding: .utf8)
        else { return }

        appendLog("开始登录...")
        json.withCString { _ = sidestore_refresh_login($0) }
    }

    @objc private func pickPairingTapped() {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.item, .data])
        picker.delegate = self
        picker.allowsMultipleSelection = false
        present(picker, animated: true)
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        guard let url = urls.first else { return }
        let accessed = url.startAccessingSecurityScopedResource()
        defer {
            if accessed { url.stopAccessingSecurityScopedResource() }
        }
        do {
            let content = try String(contentsOf: url, encoding: .utf8)
            UserDefaults.standard.set(content, forKey: DefaultsKey.pairingContent)
            UserDefaults.standard.set(url.lastPathComponent, forKey: DefaultsKey.pairingName)
            pairingLabel.text = "已加载 Pairing File: \(url.lastPathComponent) (\(content.count) 字节)"
            appendLog("已导入 Pairing File: \(url.lastPathComponent)")
        } catch {
            appendLog("读取 Pairing File 失败: \(error.localizedDescription)")
        }
    }

    @objc private func refreshTapped() {
        let pairingContent = UserDefaults.standard.string(forKey: DefaultsKey.pairingContent) ?? ""
        guard !pairingContent.isEmpty else {
            appendLog("请先选择 Pairing File")
            return
        }

        var payload: [String: Any] = [
            "install": true,
            "pairing_file_content": pairingContent,
            "keychain_service": "sidestore.refresh",
        ]
        if let bundleID = Bundle.main.bundleIdentifier, !bundleID.isEmpty {
            payload["bundle_id"] = bundleID
        }
        let teamID = teamIDField.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !teamID.isEmpty {
            payload["team_id"] = teamID
        }

        guard let data = try? JSONSerialization.data(withJSONObject: payload),
              let json = String(data: data, encoding: .utf8)
        else { return }

        appendLog("开始续签...")
        json.withCString { _ = sidestore_refresh_start($0) }
    }
}
#endif
