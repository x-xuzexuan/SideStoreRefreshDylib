#if canImport(UIKit)
import Foundation
import UIKit
import UniformTypeIdentifiers

@_cdecl("sidestore_refresh_auto_init")
public func sidestore_refresh_auto_init() {
    // No auto-start or global gesture; presented on demand from Settings entry.
}

@_cdecl("sidestore_refresh_present_panel")
public func sidestore_refresh_present_panel() {
    DispatchQueue.main.async {
        RefreshOverlayManager.shared.presentPanel()
    }
}

@MainActor
final class RefreshOverlayManager: NSObject {
    static let shared = RefreshOverlayManager()

    func presentPanel() {
        guard let topVC = Self.topViewController() else { return }
        if topVC is RefreshPanelViewController || topVC.presentedViewController is RefreshPanelViewController {
            return
        }
        let vc = RefreshPanelViewController()
        vc.modalPresentationStyle = .pageSheet
        topVC.present(vc, animated: true)
    }

    static func activeKeyWindow() -> UIWindow? {
        let sceneWindows = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap { $0.windows }
        return sceneWindows.first { $0.isKeyWindow }
            ?? sceneWindows.first { !$0.isHidden && $0.rootViewController != nil }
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
        static let enabled = "sidestore.refresh.enabled"
        static let appleID = "sidestore.refresh.ui.apple_id"
        static let pairingContent = "sidestore.refresh.ui.pairing_content"
        static let pairingName = "sidestore.refresh.ui.pairing_name"
        static let teamID = "sidestore.refresh.ui.team_id"
    }

    private let scrollView = UIScrollView()
    private let contentStack = UIStackView()

    private let statusSubtitleLabel = UILabel()
    private let enableSwitch = UISwitch()
    private let savePasswordSwitch = UISwitch()

    private let appleIDField = UITextField()
    private let passwordField = UITextField()
    private let teamIDField = UITextField()

    private let loginBadgeLabel = UILabel()
    private let pairingBadgeLabel = UILabel()
    private let refreshBadgeLabel = UILabel()
    private let logBadgeLabel = UILabel()

    private let logContainer = UIView()
    private let logView = UITextView()
    private var logExpanded = false

    override func viewDidLoad() {
        super.viewDidLoad()
        Self.active = self
        view.backgroundColor = .systemGroupedBackground

        setupUI()
        registerCallback()
        loadSavedDefaults()

        let tapDismiss = UITapGestureRecognizer(target: self, action: #selector(dismissKeyboard))
        tapDismiss.cancelsTouchesInView = false
        view.addGestureRecognizer(tapDismiss)
    }

    @objc private func dismissKeyboard() {
        view.endEditing(true)
    }

    private func setupUI() {
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.alwaysBounceVertical = true
        scrollView.keyboardDismissMode = .interactive
        view.addSubview(scrollView)

        contentStack.axis = .vertical
        contentStack.spacing = 16
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        scrollView.addSubview(contentStack)

        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            contentStack.topAnchor.constraint(equalTo: scrollView.topAnchor, constant: 12),
            contentStack.leadingAnchor.constraint(equalTo: scrollView.leadingAnchor, constant: 16),
            contentStack.trailingAnchor.constraint(equalTo: scrollView.trailingAnchor, constant: -16),
            contentStack.bottomAnchor.constraint(equalTo: scrollView.bottomAnchor, constant: -28),
            contentStack.widthAnchor.constraint(equalTo: scrollView.widthAnchor, constant: -32),
        ])

        // Top bar with circular '<' back button
        let topBar = UIView()
        topBar.translatesAutoresizingMaskIntoConstraints = false
        topBar.heightAnchor.constraint(equalToConstant: 40).isActive = true

        let backBtn = UIButton(type: .system)
        backBtn.translatesAutoresizingMaskIntoConstraints = false
        let backCfg = UIImage.SymbolConfiguration(pointSize: 15, weight: .semibold)
        backBtn.setImage(UIImage(systemName: "chevron.left", withConfiguration: backCfg), for: .normal)
        backBtn.tintColor = .label
        backBtn.backgroundColor = .secondarySystemGroupedBackground
        backBtn.layer.cornerRadius = 18
        backBtn.layer.shadowColor = UIColor.black.cgColor
        backBtn.layer.shadowOpacity = 0.06
        backBtn.layer.shadowRadius = 6
        backBtn.layer.shadowOffset = CGSize(width: 0, height: 2)
        backBtn.addTarget(self, action: #selector(closeTapped), for: .touchUpInside)
        topBar.addSubview(backBtn)

        NSLayoutConstraint.activate([
            backBtn.leadingAnchor.constraint(equalTo: topBar.leadingAnchor),
            backBtn.centerYAnchor.constraint(equalTo: topBar.centerYAnchor),
            backBtn.widthAnchor.constraint(equalToConstant: 36),
            backBtn.heightAnchor.constraint(equalToConstant: 36),
        ])
        contentStack.addArrangedSubview(topBar)

        // Header block (icon + title + subtitle)
        let headerStack = UIStackView()
        headerStack.axis = .vertical
        headerStack.alignment = .center
        headerStack.spacing = 6

        let heroContainer = UIView()
        heroContainer.translatesAutoresizingMaskIntoConstraints = false
        heroContainer.backgroundColor = .secondarySystemGroupedBackground
        heroContainer.layer.cornerRadius = 34
        heroContainer.layer.shadowColor = UIColor.black.cgColor
        heroContainer.layer.shadowOpacity = 0.06
        heroContainer.layer.shadowRadius = 10
        heroContainer.layer.shadowOffset = CGSize(width: 0, height: 4)
        NSLayoutConstraint.activate([
            heroContainer.widthAnchor.constraint(equalToConstant: 68),
            heroContainer.heightAnchor.constraint(equalToConstant: 68),
        ])

        let heroIcon = UIImageView(image: UIImage(
            systemName: "arrow.triangle.2.circlepath.circle.fill",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 34, weight: .medium)
        ))
        heroIcon.translatesAutoresizingMaskIntoConstraints = false
        heroIcon.tintColor = .label
        heroContainer.addSubview(heroIcon)
        NSLayoutConstraint.activate([
            heroIcon.centerXAnchor.constraint(equalTo: heroContainer.centerXAnchor),
            heroIcon.centerYAnchor.constraint(equalTo: heroContainer.centerYAnchor),
        ])

        let titleLabel = UILabel()
        titleLabel.text = "SideStore 续签"
        titleLabel.font = .systemFont(ofSize: 21, weight: .bold)
        titleLabel.textColor = .label

        let bundleLabel = UILabel()
        bundleLabel.text = Bundle.main.bundleIdentifier ?? "Unknown Bundle ID"
        bundleLabel.font = .systemFont(ofSize: 13, weight: .regular)
        bundleLabel.textColor = .secondaryLabel

        statusSubtitleLabel.font = .systemFont(ofSize: 12, weight: .medium)
        statusSubtitleLabel.textColor = .tertiaryLabel

        headerStack.addArrangedSubview(heroContainer)
        headerStack.setCustomSpacing(10, after: heroContainer)
        headerStack.addArrangedSubview(titleLabel)
        headerStack.addArrangedSubview(bundleLabel)
        headerStack.addArrangedSubview(statusSubtitleLabel)
        contentStack.addArrangedSubview(headerStack)

        // Section 1: 插件开关
        contentStack.addArrangedSubview(makeSectionHeader("插件开关"))
        let switchCard = makeCard([
            makeSwitchRow(icon: "power", title: "启用自签续签", toggle: enableSwitch, action: #selector(enableSwitchChanged)),
            makeSwitchRow(icon: "key.fill", title: "保存密码到 Keychain", toggle: savePasswordSwitch, action: nil),
        ])
        savePasswordSwitch.isOn = true
        contentStack.addArrangedSubview(switchCard)

        // Section 2: Apple 账号与设备
        contentStack.addArrangedSubview(makeSectionHeader("账号与设备"))
        configureField(appleIDField, placeholder: "输入 Apple ID 邮箱", keyboard: .emailAddress, secure: false)
        configureField(passwordField, placeholder: "输入密码（已保存可留空）", keyboard: .default, secure: true)
        configureField(teamIDField, placeholder: "Team ID（可选，自动获取）", keyboard: .asciiCapable, secure: false)

        let accountCard = makeCard([
            makeInputRow(icon: "person.crop.circle", title: "Apple ID", field: appleIDField),
            makeInputRow(icon: "lock.shield", title: "密码", field: passwordField),
            makeInputRow(icon: "person.2.badge.key", title: "Team ID", field: teamIDField),
            makeActionRow(icon: "arrow.up.right.circle", title: "登录 Apple ID", badge: loginBadgeLabel, action: #selector(loginTapped)),
            makeActionRow(icon: "doc.badge.gearshape", title: "Pairing File", badge: pairingBadgeLabel, action: #selector(pickPairingTapped)),
        ])
        contentStack.addArrangedSubview(accountCard)

        // Section 3: 续签操作
        contentStack.addArrangedSubview(makeSectionHeader("续签操作"))
        refreshBadgeLabel.text = "10.7.0.1"
        logBadgeLabel.text = "展开"
        let actionCard = makeCard([
            makeActionRow(icon: "arrow.triangle.2.circlepath", title: "立即续签当前 App", badge: refreshBadgeLabel, action: #selector(refreshTapped)),
            makeActionRow(icon: "terminal", title: "运行日志", badge: logBadgeLabel, action: #selector(toggleLogTapped)),
        ])
        contentStack.addArrangedSubview(actionCard)

        // Collapsible log card
        logContainer.backgroundColor = .secondarySystemGroupedBackground
        logContainer.layer.cornerRadius = 16
        logContainer.clipsToBounds = true
        logContainer.isHidden = true

        logView.translatesAutoresizingMaskIntoConstraints = false
        logView.isEditable = false
        logView.font = .monospacedSystemFont(ofSize: 11.5, weight: .regular)
        logView.backgroundColor = .clear
        logView.textColor = .secondaryLabel
        logView.textContainerInset = UIEdgeInsets(top: 12, left: 10, bottom: 12, right: 10)
        logContainer.addSubview(logView)
        NSLayoutConstraint.activate([
            logView.topAnchor.constraint(equalTo: logContainer.topAnchor),
            logView.leadingAnchor.constraint(equalTo: logContainer.leadingAnchor),
            logView.trailingAnchor.constraint(equalTo: logContainer.trailingAnchor),
            logView.bottomAnchor.constraint(equalTo: logContainer.bottomAnchor),
            logView.heightAnchor.constraint(equalToConstant: 180),
        ])
        contentStack.addArrangedSubview(logContainer)
    }

    private func makeSectionHeader(_ text: String) -> UILabel {
        let label = UILabel()
        label.text = "  \(text)"
        label.font = .systemFont(ofSize: 13, weight: .medium)
        label.textColor = .secondaryLabel
        return label
    }

    private func makeCard(_ rows: [UIView]) -> UIView {
        let card = UIView()
        card.backgroundColor = .secondarySystemGroupedBackground
        card.layer.cornerRadius = 16
        card.clipsToBounds = true

        let stack = UIStackView()
        stack.axis = .vertical
        stack.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: card.topAnchor),
            stack.leadingAnchor.constraint(equalTo: card.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: card.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: card.bottomAnchor),
        ])

        for (idx, row) in rows.enumerated() {
            stack.addArrangedSubview(row)
            if idx < rows.count - 1 {
                let sepWrap = UIView()
                sepWrap.heightAnchor.constraint(equalToConstant: 0.5).isActive = true
                let sep = UIView()
                sep.backgroundColor = .separator
                sep.translatesAutoresizingMaskIntoConstraints = false
                sepWrap.addSubview(sep)
                NSLayoutConstraint.activate([
                    sep.leadingAnchor.constraint(equalTo: sepWrap.leadingAnchor, constant: 56),
                    sep.trailingAnchor.constraint(equalTo: sepWrap.trailingAnchor, constant: -16),
                    sep.topAnchor.constraint(equalTo: sepWrap.topAnchor),
                    sep.bottomAnchor.constraint(equalTo: sepWrap.bottomAnchor),
                ])
                stack.addArrangedSubview(sepWrap)
            }
        }
        return card
    }

    private func makeIconBox(_ systemName: String) -> UIView {
        let box = UIView()
        box.translatesAutoresizingMaskIntoConstraints = false
        box.backgroundColor = .tertiarySystemFill
        box.layer.cornerRadius = 8
        NSLayoutConstraint.activate([
            box.widthAnchor.constraint(equalToConstant: 30),
            box.heightAnchor.constraint(equalToConstant: 30),
        ])
        let img = UIImageView(image: UIImage(
            systemName: systemName,
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 14, weight: .medium)
        ))
        img.translatesAutoresizingMaskIntoConstraints = false
        img.tintColor = .label
        box.addSubview(img)
        NSLayoutConstraint.activate([
            img.centerXAnchor.constraint(equalTo: box.centerXAnchor),
            img.centerYAnchor.constraint(equalTo: box.centerYAnchor),
        ])
        return box
    }

    private func makeSwitchRow(icon: String, title: String, toggle: UISwitch, action: Selector?) -> UIView {
        let row = UIView()
        row.heightAnchor.constraint(greaterThanOrEqualToConstant: 52).isActive = true

        let iconBox = makeIconBox(icon)
        let label = UILabel()
        label.text = title
        label.font = .systemFont(ofSize: 15, weight: .medium)
        label.textColor = .label

        toggle.translatesAutoresizingMaskIntoConstraints = false
        if let action {
            toggle.addTarget(self, action: action, for: .valueChanged)
        }

        let hStack = UIStackView(arrangedSubviews: [iconBox, label, toggle])
        hStack.axis = .horizontal
        hStack.alignment = .center
        hStack.spacing = 12
        hStack.translatesAutoresizingMaskIntoConstraints = false
        row.addSubview(hStack)
        NSLayoutConstraint.activate([
            hStack.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: 14),
            hStack.trailingAnchor.constraint(equalTo: row.trailingAnchor, constant: -14),
            hStack.topAnchor.constraint(equalTo: row.topAnchor, constant: 10),
            hStack.bottomAnchor.constraint(equalTo: row.bottomAnchor, constant: -10),
        ])
        return row
    }

    private func makeInputRow(icon: String, title: String, field: UITextField) -> UIView {
        let row = UIView()
        row.heightAnchor.constraint(greaterThanOrEqualToConstant: 52).isActive = true

        let iconBox = makeIconBox(icon)
        let label = UILabel()
        label.text = title
        label.font = .systemFont(ofSize: 15, weight: .medium)
        label.textColor = .label
        label.setContentHuggingPriority(.required, for: .horizontal)
        label.widthAnchor.constraint(greaterThanOrEqualToConstant: 70).isActive = true

        field.textAlignment = .right
        field.font = .systemFont(ofSize: 14)

        let hStack = UIStackView(arrangedSubviews: [iconBox, label, field])
        hStack.axis = .horizontal
        hStack.alignment = .center
        hStack.spacing = 12
        hStack.translatesAutoresizingMaskIntoConstraints = false
        row.addSubview(hStack)
        NSLayoutConstraint.activate([
            hStack.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: 14),
            hStack.trailingAnchor.constraint(equalTo: row.trailingAnchor, constant: -14),
            hStack.topAnchor.constraint(equalTo: row.topAnchor, constant: 10),
            hStack.bottomAnchor.constraint(equalTo: row.bottomAnchor, constant: -10),
        ])
        return row
    }

    private func makeActionRow(icon: String, title: String, badge: UILabel, action: Selector) -> UIView {
        let btn = UIButton(type: .system)
        btn.heightAnchor.constraint(greaterThanOrEqualToConstant: 52).isActive = true
        btn.addTarget(self, action: action, for: .touchUpInside)

        let iconBox = makeIconBox(icon)
        iconBox.isUserInteractionEnabled = false

        let label = UILabel()
        label.text = title
        label.font = .systemFont(ofSize: 15, weight: .medium)
        label.textColor = .label
        label.isUserInteractionEnabled = false

        let pill = UIView()
        pill.backgroundColor = .tertiarySystemFill
        pill.layer.cornerRadius = 11
        pill.isUserInteractionEnabled = false
        badge.font = .systemFont(ofSize: 12, weight: .medium)
        badge.textColor = .secondaryLabel
        badge.translatesAutoresizingMaskIntoConstraints = false
        pill.addSubview(badge)
        NSLayoutConstraint.activate([
            badge.leadingAnchor.constraint(equalTo: pill.leadingAnchor, constant: 9),
            badge.trailingAnchor.constraint(equalTo: pill.trailingAnchor, constant: -9),
            badge.topAnchor.constraint(equalTo: pill.topAnchor, constant: 4),
            badge.bottomAnchor.constraint(equalTo: pill.bottomAnchor, constant: -4),
        ])

        let chevron = UIImageView(image: UIImage(
            systemName: "chevron.right",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .semibold)
        ))
        chevron.tintColor = .tertiaryLabel
        chevron.setContentHuggingPriority(.required, for: .horizontal)
        chevron.isUserInteractionEnabled = false

        let spacer = UIView()
        spacer.isUserInteractionEnabled = false

        let hStack = UIStackView(arrangedSubviews: [iconBox, label, spacer, pill, chevron])
        hStack.axis = .horizontal
        hStack.alignment = .center
        hStack.spacing = 10
        hStack.isUserInteractionEnabled = false
        hStack.translatesAutoresizingMaskIntoConstraints = false
        btn.addSubview(hStack)
        NSLayoutConstraint.activate([
            hStack.leadingAnchor.constraint(equalTo: btn.leadingAnchor, constant: 14),
            hStack.trailingAnchor.constraint(equalTo: btn.trailingAnchor, constant: -14),
            hStack.topAnchor.constraint(equalTo: btn.topAnchor, constant: 10),
            hStack.bottomAnchor.constraint(equalTo: btn.bottomAnchor, constant: -10),
        ])
        return btn
    }

    private func configureField(
        _ field: UITextField,
        placeholder: String,
        keyboard: UIKeyboardType,
        secure: Bool
    ) {
        field.placeholder = placeholder
        field.borderStyle = .none
        field.autocapitalizationType = .none
        field.autocorrectionType = .no
        field.keyboardType = keyboard
        field.isSecureTextEntry = secure
        field.clearButtonMode = .whileEditing
    }

    private func loadSavedDefaults() {
        let defaults = UserDefaults.standard
        enableSwitch.isOn = defaults.bool(forKey: DefaultsKey.enabled)
        appleIDField.text = defaults.string(forKey: DefaultsKey.appleID)
        teamIDField.text = defaults.string(forKey: DefaultsKey.teamID)
        updateStatusBadges()
    }

    private func updateStatusBadges() {
        let defaults = UserDefaults.standard
        let enabled = enableSwitch.isOn
        let hasAppleID = !(appleIDField.text?.isEmpty ?? true)
        let pairingName = defaults.string(forKey: DefaultsKey.pairingName)
        let hasPairing = !(defaults.string(forKey: DefaultsKey.pairingContent) ?? "").isEmpty

        statusSubtitleLabel.text = enabled ? "状态：已启用" : "状态：已关闭（需先开启开关）"
        loginBadgeLabel.text = hasAppleID ? "已填写" : "去登录"
        pairingBadgeLabel.text = hasPairing ? (pairingName ?? "已导入") : "未导入"
    }

    @objc private func enableSwitchChanged() {
        UserDefaults.standard.set(enableSwitch.isOn, forKey: DefaultsKey.enabled)
        updateStatusBadges()
    }

    @objc private func toggleLogTapped() {
        logExpanded.toggle()
        logContainer.isHidden = !logExpanded
        logBadgeLabel.text = logExpanded ? "收起" : "展开"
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
            if let ok = obj["ok"] as? Bool, ok {
                loginBadgeLabel.text = "已登录"
                if let team = obj["team_id"] as? String {
                    teamIDField.text = team
                    UserDefaults.standard.set(team, forKey: DefaultsKey.teamID)
                }
            } else {
                loginBadgeLabel.text = "登录失败"
            }
        case "refresh_result":
            if let ok = obj["ok"] as? Bool {
                refreshBadgeLabel.text = ok ? "续签成功" : "续签失败"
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
        guard enableSwitch.isOn else {
            showAlert(title: "请先开启插件", message: "请先打开顶部的「启用自签续签」开关。")
            return
        }
        let appleID = appleIDField.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let password = passwordField.text ?? ""
        let teamID = teamIDField.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        UserDefaults.standard.set(appleID, forKey: DefaultsKey.appleID)
        if !teamID.isEmpty {
            UserDefaults.standard.set(teamID, forKey: DefaultsKey.teamID)
        }
        updateStatusBadges()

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

        loginBadgeLabel.text = "登录中..."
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
            updateStatusBadges()
            appendLog("已导入 Pairing File: \(url.lastPathComponent)")
        } catch {
            appendLog("读取 Pairing File 失败: \(error.localizedDescription)")
        }
    }

    @objc private func refreshTapped() {
        guard enableSwitch.isOn else {
            showAlert(title: "请先开启插件", message: "请先打开顶部的「启用自签续签」开关。")
            return
        }
        let pairingContent = UserDefaults.standard.string(forKey: DefaultsKey.pairingContent) ?? ""
        guard !pairingContent.isEmpty else {
            showAlert(title: "缺少 Pairing File", message: "请先导入 .mobiledevicepairing 文件。")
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

        refreshBadgeLabel.text = "续签中..."
        appendLog("开始续签...")
        json.withCString { _ = sidestore_refresh_start($0) }
    }

    private func showAlert(title: String, message: String) {
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "好", style: .default))
        present(alert, animated: true)
    }
}
#endif
