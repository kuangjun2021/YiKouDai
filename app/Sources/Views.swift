import UIKit

extension UIColor {
    static let ykBg = UIColor(red: 0.055, green: 0.09, blue: 0.19, alpha: 1)
    static let ykCard = UIColor(red: 0.09, green: 0.13, blue: 0.29, alpha: 1)
    static let ykMine = UIColor(red: 0.12, green: 0.22, blue: 0.27, alpha: 1)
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

/// 没填 Key 就显示设置页，填了就显示主页面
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
        let next: UIViewController = Settings.shared.isConfigured ? StatusController() : SetupController(modal: false)
        addChild(next)
        next.view.frame = view.bounds
        next.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(next.view)
        next.didMove(toParent: self)
        current = next
    }
}

/// 主页面：状态 + 对话流水 + 三个备用按钮。手机平时在口袋里，拿出来时用它看刚才翻了什么
final class StatusController: UIViewController {
    private let stateDot = UIView()
    private let stateLabel = makeLabel("待命", size: 28, color: .ykFg, weight: .semibold, lines: 1)
    private let meterBack = UIView()
    private let meterFill = UIView()
    private var meterWidth: NSLayoutConstraint?
    private let feedScroll = UIScrollView()
    private let feedStack = UIStackView()
    private let inputLabel = makeLabel("", size: 12, color: .ykMuted)
    private let logLabel = makeLabel("", size: 12, color: .ykMuted)
    private let meButton = UIButton(type: .system)
    private let themButton = UIButton(type: .system)
    private let replayButton = UIButton(type: .system)

    private static let hint = "耳机键：播放/暂停 = 我说，下一曲 = 对方说，上一曲 = 重读，连按两下 = 取消"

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

        stateDot.backgroundColor = .ykMuted
        stateDot.layer.cornerRadius = 6
        stateDot.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            stateDot.widthAnchor.constraint(equalToConstant: 12),
            stateDot.heightAnchor.constraint(equalToConstant: 12),
        ])
        let stateRow = UIStackView(arrangedSubviews: [stateDot, stateLabel])
        stateRow.axis = .horizontal
        stateRow.alignment = .center
        stateRow.spacing = 10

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

        feedScroll.showsVerticalScrollIndicator = false
        feedScroll.translatesAutoresizingMaskIntoConstraints = false
        feedScroll.setContentHuggingPriority(.defaultLow, for: .vertical)
        feedStack.axis = .vertical
        feedStack.spacing = 12
        feedStack.translatesAutoresizingMaskIntoConstraints = false
        feedScroll.addSubview(feedStack)
        NSLayoutConstraint.activate([
            feedStack.topAnchor.constraint(equalTo: feedScroll.contentLayoutGuide.topAnchor, constant: 12),
            feedStack.bottomAnchor.constraint(equalTo: feedScroll.contentLayoutGuide.bottomAnchor, constant: -12),
            feedStack.leadingAnchor.constraint(equalTo: feedScroll.contentLayoutGuide.leadingAnchor),
            feedStack.trailingAnchor.constraint(equalTo: feedScroll.contentLayoutGuide.trailingAnchor),
            feedStack.widthAnchor.constraint(equalTo: feedScroll.frameLayoutGuide.widthAnchor),
            feedScroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 80),
        ])

        styleControl(meButton, title: "我说")
        styleControl(themButton, title: "对方说")
        styleControl(replayButton, title: "重读上一句")
        let buttons = UIStackView(arrangedSubviews: [meButton, themButton, replayButton])
        buttons.axis = .horizontal
        buttons.distribution = .fillEqually
        buttons.spacing = 10

        let hintLabel = makeLabel(StatusController.hint, size: 12, color: .ykMuted)
        hintLabel.numberOfLines = 0
        logLabel.numberOfLines = 0

        let stack = UIStackView(arrangedSubviews: [top, stateRow, meterBack, feedScroll, buttons, hintLabel, inputLabel, logLabel])
        stack.axis = .vertical
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 14),
            stack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -20),
            stack.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -12),
        ])

        Engine.shared.onStateChange = { [weak self] _ in self?.render() }
        Engine.shared.onLog = { [weak self] in self?.renderLog() }
        Engine.shared.onLevel = { [weak self] level in self?.showLevel(level) }
        render()
    }

    private func styleControl(_ button: UIButton, title: String) {
        button.setTitle(title, for: .normal)
        button.titleLabel?.font = .systemFont(ofSize: 17, weight: .semibold)
        button.layer.cornerRadius = 16
        button.heightAnchor.constraint(equalToConstant: 56).isActive = true
        button.addTarget(self, action: #selector(controlTapped(_:)), for: .touchUpInside)
    }

    private func render() {
        let state = Engine.shared.state
        stateLabel.text = state.rawValue
        stateDot.backgroundColor = state == .idle ? .ykMuted : .ykAccent
        let listeningMe = state == .listeningMe
        let listeningThem = state == .listeningThem
        meButton.setTitle(listeningMe ? "说完了" : "我说", for: .normal)
        themButton.setTitle(listeningThem ? "对方说完了" : "对方说", for: .normal)
        setControl(meButton, active: listeningMe)
        setControl(themButton, active: listeningThem)
        setControl(replayButton, active: false)
        inputLabel.text = "输入：" + Capture.inputDescription()
        rebuildFeed()
        renderLog()
    }

    private func setControl(_ button: UIButton, active: Bool) {
        button.backgroundColor = active ? .ykAccent : .ykCard
        button.setTitleColor(active ? .ykBg : .ykFg, for: .normal)
    }

    private func renderLog() {
        logLabel.text = Engine.shared.logs.suffix(6).joined(separator: "\n")
    }

    private func showLevel(_ level: Float) {
        let fraction = CGFloat(max(0, min(1, Double(level) * 4)))
        meterWidth?.constant = meterBack.bounds.width * fraction
    }

    // MARK: - 对话流水

    private func rebuildFeed() {
        feedStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let turns = Engine.shared.turns
        if turns.isEmpty {
            let empty = makeLabel("还没开始。\n按耳机键，或者按下面的按钮。", size: 17, color: .ykMuted)
            empty.textAlignment = .center
            feedStack.addArrangedSubview(empty)
        }
        // 气泡最宽占八成六，文字的换行宽度按这个算，长句才能算对高度
        let textMax = max(180, (view.bounds.width - 40) * 0.86 - 30)
        for turn in turns {
            feedStack.addArrangedSubview(cell(for: turn, textMax: textMax))
        }
        scrollToBottom()
    }

    /// 一句话一个气泡：我的靠右、青绿描边；对方的靠左
    private func cell(for turn: Engine.Turn, textMax: CGFloat) -> UIView {
        let mine = turn.who == .me
        let bubble = UIView()
        bubble.backgroundColor = mine ? .ykMine : .ykCard
        bubble.layer.cornerRadius = 16
        if mine {
            bubble.layer.borderWidth = 1
            bubble.layer.borderColor = UIColor(red: 0.47, green: 0.85, blue: 0.82, alpha: 0.6).cgColor
        }
        let source = Engine.langName(turn.source.isEmpty ? "zh" : turn.source)
        var lines = [makeLabel(mine ? "我 · \(source)" : "对方 · \(source)", size: 12, color: .ykMuted)]
        if turn.text.isEmpty {
            lines.append(makeLabel(mine ? "正在听我说…" : "正在听对方说…", size: 17, color: .ykMuted))
        } else if mine {
            lines.append(makeLabel(turn.text, size: 21, color: .ykFg, weight: .semibold))
            if let en = turn.translations["en"] { lines.append(makeLabel("英语  \(en)", size: 15, color: .ykFg)) }
            if let ms = turn.translations["ms"] { lines.append(makeLabel("马来语  \(ms)", size: 15, color: .ykFg)) }
            if turn.translations.isEmpty { lines.append(makeLabel("翻译中…", size: 15, color: .ykMuted)) }
        } else {
            lines.append(makeLabel(turn.text, size: 15, color: .ykMuted))
            if let zh = turn.translations["zh"] {
                lines.append(makeLabel(zh, size: 21, color: .ykFg, weight: .semibold))
            } else {
                lines.append(makeLabel("翻译中…", size: 15, color: .ykMuted))
            }
        }
        for label in lines { label.preferredMaxLayoutWidth = textMax }

        let inner = UIStackView(arrangedSubviews: lines)
        inner.axis = .vertical
        inner.spacing = 6
        let container = UIView()
        bubble.translatesAutoresizingMaskIntoConstraints = false
        inner.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(bubble)
        bubble.addSubview(inner)
        NSLayoutConstraint.activate([
            inner.topAnchor.constraint(equalTo: bubble.topAnchor, constant: 12),
            inner.bottomAnchor.constraint(equalTo: bubble.bottomAnchor, constant: -12),
            inner.leadingAnchor.constraint(equalTo: bubble.leadingAnchor, constant: 14),
            inner.trailingAnchor.constraint(equalTo: bubble.trailingAnchor, constant: -14),
            bubble.topAnchor.constraint(equalTo: container.topAnchor),
            bubble.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            bubble.widthAnchor.constraint(lessThanOrEqualTo: container.widthAnchor, multiplier: 0.86),
        ])
        if mine {
            NSLayoutConstraint.activate([bubble.trailingAnchor.constraint(equalTo: container.trailingAnchor)])
        } else {
            NSLayoutConstraint.activate([bubble.leadingAnchor.constraint(equalTo: container.leadingAnchor)])
        }
        return container
    }

    private func scrollToBottom() {
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            self.feedScroll.layoutIfNeeded()
            let bottom = self.feedScroll.contentSize.height - self.feedScroll.bounds.height
            if bottom > 0 {
                self.feedScroll.setContentOffset(CGPoint(x: 0, y: bottom), animated: false)
            }
        }
    }

    // MARK: - 操作

    /// 屏幕上的按钮和耳机键走同一套规则
    @objc private func controlTapped(_ sender: UIButton) {
        if sender === meButton {
            Engine.shared.keyPressed(.me)
        } else if sender === themButton {
            Engine.shared.keyPressed(.them)
        } else {
            Engine.shared.keyPressed(.aux)
        }
    }

    @objc private func openSettings() {
        present(UINavigationController(rootViewController: SetupController(modal: true)), animated: true)
    }
}

/// 设置页：第一次填一次
final class SetupController: UIViewController, UITextFieldDelegate {
    private let isModal: Bool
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
    private var autoEntering = false

    init(modal: Bool) {
        isModal = modal
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        isModal = false
        super.init(coder: coder)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .ykBg
        if isModal {
            title = "连接设置"
            navigationItem.leftBarButtonItem = UIBarButtonItem(title: "返回", style: .plain, target: self, action: #selector(goBack))
            navigationItem.leftBarButtonItem?.tintColor = .ykAccent
        }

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
        enterButton.setTitle(isModal ? "完成" : "进入", for: .normal)
        enterButton.setTitleColor(.ykBg, for: .normal)
        enterButton.titleLabel?.font = .systemFont(ofSize: 18, weight: .semibold)
        enterButton.backgroundColor = .ykAccent
        enterButton.layer.cornerRadius = 14
        enterButton.heightAnchor.constraint(equalToConstant: 52).isActive = true
        enterButton.addTarget(self, action: #selector(enter), for: .touchUpInside)

        var rows: [UIView] = []
        if !isModal {
            rows.append(makeLabel("连接设置", size: 26, color: .ykFg, weight: .semibold, lines: 1))
        }
        rows.append(contentsOf: [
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
        ])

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
        showInput()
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

    private func showInput() {
        let options = Capture.availableInputNames().joined(separator: "、")
        inputLabel.text = Capture.inputDescription() + (options.isEmpty ? "" : "；可选：" + options)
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
        showInput()
    }

    @objc private func saveAndTest() {
        view.endEditing(true)
        collect()
        autoEntering = false
        resultLabel.text = "正在测试连接…"
        Backend.shared.health { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self else { return }
                switch result {
                case .failure(let error):
                    self.resultLabel.text = "没连上：\(error.localizedDescription)"
                case .success(let body):
                    self.resultLabel.text = "连上了。" + String(body.prefix(160))
                    // 连上了就自动进去，不用再找按钮
                    guard !self.autoEntering else { return }
                    self.autoEntering = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in self?.enter() }
                }
            }
        }
    }

    @objc private func enter() {
        view.endEditing(true)
        collect()
        if isModal {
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
        dismiss(animated: true)
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        view.endEditing(true)
        return true
    }
}
