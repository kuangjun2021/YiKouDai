import UIKit

extension UIColor {
    static let ykBg = UIColor(red: 0.055, green: 0.09, blue: 0.19, alpha: 1)
    static let ykCard = UIColor(red: 0.09, green: 0.13, blue: 0.29, alpha: 1)
    static let ykFg = UIColor(red: 0.92, green: 0.94, blue: 0.98, alpha: 1)
    static let ykMuted = UIColor(red: 0.64, green: 0.69, blue: 0.80, alpha: 1)
    static let ykAccent = UIColor(red: 0.47, green: 0.85, blue: 0.82, alpha: 1)
}

private func makeLabel(_ text: String, size: CGFloat, color: UIColor,
                       weight: UIFont.Weight = .regular, lines: Int = 0) -> UILabel {
    let label = UILabel()
    label.text = text
    label.font = .systemFont(ofSize: size, weight: weight)
    label.textColor = color
    label.numberOfLines = lines
    return label
}

/// 没填 Key 就显示设置页，填了就显示状态页
final class RootController: UIViewController {
    private var current: UIViewController?

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .ykBg
        NotificationCenter.default.addObserver(forName: .yikoudaiSettingsChanged, object: nil, queue: .main) { [weak self] _ in
            self?.showRoot()
        }
        showRoot()
    }

    private func showRoot() {
        if let old = current {
            old.willMove(toParent: nil)
            old.view.removeFromSuperview()
            old.removeFromParent()
        }
        let next: UIViewController = Settings.shared.isConfigured ? StatusController() : SetupController()
        addChild(next)
        next.view.frame = view.bounds
        next.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(next.view)
        next.didMove(toParent: self)
        current = next
    }
}

/// 状态页：手机在口袋里用不上，拿出来时能一眼看到现在什么状态、上一句是什么
final class StatusController: UIViewController {
    private static let hint = """
    播放/暂停 = 我说        下一曲 = 对方说
    上一曲 = 重读上一句（连按两下切换对方语言）
    听完再按同一个键 = 说完了        连按两下 = 取消
    """

    private let stateLabel = makeLabel("待命", size: 34, color: .ykAccent, weight: .semibold, lines: 1)
    private let detailLabel = makeLabel("", size: 19, color: .ykFg)
    private let hintLabel = makeLabel(StatusController.hint, size: 14, color: .ykMuted)
    private let logLabel = makeLabel("", size: 12, color: .ykMuted)
    private let meterBack = UIView()
    private let meterFill = UIView()
    private var meterWidth: NSLayoutConstraint?

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .ykBg

        let title = makeLabel("译口袋", size: 22, color: .ykFg, weight: .semibold, lines: 1)
        let settings = UIButton(type: .system)
        settings.setTitle("设置", for: .normal)
        settings.setTitleColor(.ykAccent, for: .normal)
        settings.titleLabel?.font = .systemFont(ofSize: 17, weight: .medium)
        settings.addTarget(self, action: #selector(openSettings), for: .touchUpInside)
        let top = UIStackView(arrangedSubviews: [title, settings])
        top.axis = .horizontal
        top.alignment = .center

        stateLabel.textAlignment = .center
        detailLabel.textAlignment = .center
        hintLabel.textAlignment = .center

        meterBack.backgroundColor = UIColor(white: 1, alpha: 0.12)
        meterBack.layer.cornerRadius = 3
        meterBack.clipsToBounds = true
        meterBack.heightAnchor.constraint(equalToConstant: 6).isActive = true
        meterFill.backgroundColor = .ykAccent
        meterFill.translatesAutoresizingMaskIntoConstraints = false
        meterBack.addSubview(meterFill)
        NSLayoutConstraint.activate([
            meterFill.topAnchor.constraint(equalTo: meterBack.topAnchor),
            meterFill.bottomAnchor.constraint(equalTo: meterBack.bottomAnchor),
            meterFill.leadingAnchor.constraint(equalTo: meterBack.leadingAnchor),
        ])
        let width = meterFill.widthAnchor.constraint(equalToConstant: 0)
        width.isActive = true
        meterWidth = width

        let card = UIView()
        card.backgroundColor = .ykCard
        card.layer.cornerRadius = 18
        let cardStack = UIStackView(arrangedSubviews: [stateLabel, meterBack, detailLabel])
        cardStack.axis = .vertical
        cardStack.spacing = 14
        cardStack.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(cardStack)
        card.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            cardStack.topAnchor.constraint(equalTo: card.topAnchor, constant: 22),
            cardStack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -22),
            cardStack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 18),
            cardStack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -18),
        ])

        let stack = UIStackView(arrangedSubviews: [top, card, hintLabel, logLabel])
        stack.axis = .vertical
        stack.spacing = 16
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 16),
            stack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -20),
            stack.bottomAnchor.constraint(lessThanOrEqualTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -16),
        ])

        Engine.shared.onStateChange = { [weak self] _ in self?.render() }
        Engine.shared.onLog = { [weak self] in self?.renderLog() }
        Engine.shared.onLevel = { [weak self] level in self?.showLevel(level) }
        render()
        renderLog()
    }

    private func render() {
        let state = Engine.shared.state
        stateLabel.text = state.rawValue
        stateLabel.textColor = state == .idle ? .ykMuted : .ykAccent
        detailLabel.text = Engine.shared.statusInfo()
    }

    private func renderLog() {
        logLabel.text = Engine.shared.logs.suffix(10).joined(separator: "\n")
    }

    private func showLevel(_ level: Float) {
        let fraction = CGFloat(max(0, min(1, Double(level) * 4)))
        meterWidth?.constant = meterBack.bounds.width * fraction
    }

    @objc private func openSettings() {
        let setup = SetupController()
        present(UINavigationController(rootViewController: setup), animated: true)
    }
}

/// 设置页：第一次填一次
final class SetupController: UIViewController, UITextFieldDelegate {
    private let baseField = UITextField()
    private let keyField = UITextField()
    private let nameField = UITextField()
    private let bluetoothSwitch = UISwitch()
    private let autoFollowSwitch = UISwitch()
    private let termsSwitch = UISwitch()
    private let myChannelControl = UISegmentedControl(items: ["第 1 个", "第 2 个"])
    private let theirChannelControl = UISegmentedControl(items: ["第 1 个", "第 2 个"])
    private let resultLabel = makeLabel("", size: 14, color: .ykMuted)
    private let inputLabel = makeLabel("", size: 13, color: .ykMuted)

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .ykBg
        title = "连接设置"
        navigationItem.leftBarButtonItem = UIBarButtonItem(title: "返回", style: .plain, target: self, action: #selector(goBack))

        let model = Settings.shared.model
        baseField.text = model.apiBase
        keyField.text = model.apiKey
        nameField.text = model.clientName
        keyField.isSecureTextEntry = true
        baseField.keyboardType = .URL
        baseField.autocapitalizationType = .none
        baseField.autocorrectionType = .no
        keyField.autocapitalizationType = .none
        keyField.autocorrectionType = .no
        nameField.autocorrectionType = .no
        nameField.autocapitalizationType = .none
        for field in [baseField, keyField, nameField] { style(field) }

        bluetoothSwitch.isOn = model.useBluetoothMic
        autoFollowSwitch.isOn = model.autoFollow
        termsSwitch.isOn = model.termsEnabled
        myChannelControl.selectedSegmentIndex = model.myChannel > 0 ? 1 : 0
        theirChannelControl.selectedSegmentIndex = model.theirChannel > 0 ? 1 : 0

        let testButton = UIButton(type: .system)
        testButton.setTitle("保存并测试", for: .normal)
        testButton.setTitleColor(.ykBg, for: .normal)
        testButton.titleLabel?.font = .systemFont(ofSize: 18, weight: .semibold)
        testButton.backgroundColor = .ykAccent
        testButton.layer.cornerRadius = 14
        testButton.heightAnchor.constraint(equalToConstant: 52).isActive = true
        testButton.addTarget(self, action: #selector(saveAndTest), for: .touchUpInside)

        let enterButton = UIButton(type: .system)
        enterButton.setTitle("进入", for: .normal)
        enterButton.setTitleColor(.ykAccent, for: .normal)
        enterButton.titleLabel?.font = .systemFont(ofSize: 17, weight: .medium)
        enterButton.heightAnchor.constraint(equalToConstant: 44).isActive = true
        enterButton.addTarget(self, action: #selector(enter), for: .touchUpInside)

        var rows: [UIView] = [
            makeLabel("第一次用填一次。手机锁屏后按耳机键就能用。", size: 15, color: .ykMuted),
            row("后端地址", baseField, stretch: true),
            row("Key", keyField, stretch: true),
            row("设备名", nameField, stretch: true),
            row("用蓝牙耳机的麦克风", bluetoothSwitch),
            row("我说完自动接着听对方", autoFollowSwitch),
            row("翻译时套用术语库", termsSwitch),
            row("我的麦是", myChannelControl),
            row("对方的麦是", theirChannelControl),
            testButton,
            resultLabel,
            enterButton,
            makeLabel("现在的输入设备", size: 13, color: .ykMuted),
            inputLabel,
        ]
        if presentingViewController == nil { rows.removeAll { $0 === enterButton } }
        inputLabel.text = Capture.inputDescription() + "；可选：" + Capture.availableInputNames().joined(separator: "、")

        let stack = UIStackView(arrangedSubviews: rows)
        stack.axis = .vertical
        stack.spacing = 14
        stack.translatesAutoresizingMaskIntoConstraints = false
        let scroll = UIScrollView()
        scroll.keyboardDismissMode = .interactive
        scroll.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scroll)
        scroll.addSubview(stack)
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 16),
            stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -16),
            stack.leadingAnchor.constraint(equalTo: scroll.frameLayoutGuide.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: scroll.frameLayoutGuide.trailingAnchor, constant: -20),
        ])
    }

    private func row(_ title: String, _ control: UIView, stretch: Bool = false) -> UIView {
        let label = makeLabel(title, size: 16, color: .ykFg, lines: 1)
        let stack = UIStackView(arrangedSubviews: [label, control])
        stack.axis = .horizontal
        stack.alignment = .center
        stack.spacing = 12
        label.setContentHuggingPriority(stretch ? .required : .defaultLow, for: .horizontal)
        control.setContentHuggingPriority(stretch ? .defaultLow : .required, for: .horizontal)
        return stack
    }

    private func style(_ field: UITextField) {
        field.delegate = self
        field.borderStyle = .none
        field.layer.cornerRadius = 10
        field.layer.borderWidth = 1
        field.layer.borderColor = UIColor(white: 1, alpha: 0.18).cgColor
        field.textColor = .ykFg
        field.backgroundColor = .ykCard
        field.font = .systemFont(ofSize: 16)
        field.keyboardAppearance = .dark
        field.heightAnchor.constraint(equalToConstant: 44).isActive = true
        let pad = UIView(frame: CGRect(x: 0, y: 0, width: 12, height: 1))
        field.leftView = pad
        field.leftViewMode = .always
        field.rightView = pad
        field.rightViewMode = .always
    }

    private func collect() {
        var model = Settings.shared.model
        model.apiBase = (baseField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        model.apiKey = (keyField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        model.clientName = (nameField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if model.clientName.isEmpty { model.clientName = "yikoudai" }
        model.useBluetoothMic = bluetoothSwitch.isOn
        model.autoFollow = autoFollowSwitch.isOn
        model.termsEnabled = termsSwitch.isOn
        model.myChannel = myChannelControl.selectedSegmentIndex
        model.theirChannel = theirChannelControl.selectedSegmentIndex
        Settings.shared.model = model
        Settings.shared.save()
        Engine.shared.applySession()
    }

    @objc private func saveAndTest() {
        view.endEditing(true)
        collect()
        inputLabel.text = Capture.inputDescription() + "；可选：" + Capture.availableInputNames().joined(separator: "、")
        resultLabel.text = "正在测试连接…"
        Backend.shared.health { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self else { return }
                switch result {
                case .failure(let error):
                    self.resultLabel.text = "没连上：\(error.localizedDescription)"
                case .success(let body):
                    self.resultLabel.text = "连上了。" + String(body.prefix(160))
                }
            }
        }
    }

    @objc private func enter() {
        view.endEditing(true)
        collect()
        if presentingViewController != nil {
            dismiss(animated: true) {
                NotificationCenter.default.post(name: .yikoudaiSettingsChanged, object: nil)
            }
        } else {
            // 第一次设置时本页就是根页面，没有可关的窗口，直接让根页面换页
            NotificationCenter.default.post(name: .yikoudaiSettingsChanged, object: nil)
        }
    }

    @objc private func goBack() {
        view.endEditing(true)
        if presentingViewController != nil {
            dismiss(animated: true)
        } else {
            collect()
            NotificationCenter.default.post(name: .yikoudaiSettingsChanged, object: nil)
        }
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        view.endEditing(true)
        return true
    }
}
