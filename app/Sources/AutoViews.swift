import UIKit

// MARK: - 自动模式的单面板

final class AutoPaneView: UIView {
    private let titleLabel = makeLabel("自动对话", size: 12, color: .ykMuted, weight: .medium)
    var onPlayToggle: (() -> Void)?
    private let playButton = UIButton(type: .system)
    private let scroll = UIScrollView()
    private let content = UIStackView()
    private var lastLatestID: ObjectIdentifier?

    override init(frame: CGRect) {
        super.init(frame: frame)
        translatesAutoresizingMaskIntoConstraints = false
        clipsToBounds = true
        layer.cornerRadius = 18
        layer.borderWidth = 1.5
        backgroundColor = .ykCard
        layer.borderColor = UIColor.ykAccent.withAlphaComponent(0.55).cgColor

        scroll.isScrollEnabled = true
        scroll.showsVerticalScrollIndicator = false
        scroll.alwaysBounceVertical = true
        scroll.contentInsetAdjustmentBehavior = .never
        scroll.translatesAutoresizingMaskIntoConstraints = false
        content.axis = .vertical
        content.spacing = 10
        content.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.translatesAutoresizingMaskIntoConstraints = false

        playButton.setTitle("▶", for: .normal)
        playButton.setTitleColor(.ykFg, for: .normal)
        playButton.titleLabel?.font = .systemFont(ofSize: 13, weight: .semibold)
        playButton.backgroundColor = UIColor(white: 0, alpha: 0.28)
        playButton.layer.cornerRadius = 14
        playButton.translatesAutoresizingMaskIntoConstraints = false
        playButton.addTarget(self, action: #selector(playTapped), for: .touchUpInside)

        addSubview(titleLabel)
        addSubview(playButton)
        addSubview(scroll)
        scroll.addSubview(content)
        NSLayoutConstraint.activate([
            titleLabel.topAnchor.constraint(equalTo: topAnchor, constant: 12),
            titleLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: playButton.leadingAnchor, constant: -8),
            playButton.topAnchor.constraint(equalTo: topAnchor, constant: 9),
            playButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            playButton.widthAnchor.constraint(equalToConstant: 28),
            playButton.heightAnchor.constraint(equalToConstant: 28),
            scroll.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 10),
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -12),
            content.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
            content.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
            content.leadingAnchor.constraint(equalTo: scroll.frameLayoutGuide.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: scroll.frameLayoutGuide.trailingAnchor),
        ])
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
    }

    func setPlaying(_ playing: Bool) {
        playButton.setTitle(playing ? "■" : "▶", for: .normal)
    }

    @objc private func playTapped() {
        onPlayToggle?()
    }

    func update(turns: [AutoEngine.Turn], scale: CGFloat, textColor: UIColor, placeholder: String) {
        let latestID = turns.last.map(ObjectIdentifier.init)
        let latestChanged = latestID != lastLatestID
        lastLatestID = latestID
        content.arrangedSubviews.forEach { $0.removeFromSuperview() }
        if turns.isEmpty {
            content.addArrangedSubview(makeLabel(placeholder, size: 14, color: .ykMuted))
            setNeedsLayout()
            if latestChanged { scrollToTop() }
            return
        }
        for (index, turn) in turns.reversed().enumerated() {
            if index > 1 {
                let line = UIView()
                line.backgroundColor = UIColor(white: 1, alpha: 0.12)
                line.heightAnchor.constraint(equalToConstant: 1).isActive = true
                content.addArrangedSubview(line)
            }
            content.addArrangedSubview(block(turn, latest: index == 0, scale: scale, textColor: textColor))
        }
        setNeedsLayout()
        if latestChanged { scrollToTop() }
    }

    func scrollToTop(animated: Bool = false) {
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            self.layoutIfNeeded()
            self.scroll.setContentOffset(.zero, animated: animated)
        }
    }

    private func block(_ turn: AutoEngine.Turn, latest: Bool,
                       scale: CGFloat, textColor: UIColor) -> UIView {
        let isMine = turn.who == .me
        let tag = makeLabel((isMine ? "我 · " : "对方 · ")
                            + Engine.langName(turn.source) + " → " + Engine.langName(turn.target),
                            size: latest ? 12 : 11,
                            color: isMine ? .ykAccent : .ykAmber)
        let main = makeLabel(turn.translation.isEmpty ? "翻译中…" : turn.translation,
                             size: (latest ? 26 : 20) * scale,
                             color: textColor,
                             weight: latest ? .semibold : .regular)
        let original = makeLabel("原文：" + turn.text,
                                 size: (latest ? 13 : 12) * scale,
                                 color: .ykMuted)
        let stack = UIStackView(arrangedSubviews: [tag, main, original])
        stack.axis = .vertical
        stack.spacing = latest ? 4 : 3
        return stack
    }
}

// MARK: - 自动模式页面

final class AutoController: UIViewController {
    override var supportedInterfaceOrientations: UIInterfaceOrientationMask { DisplayOrientation.shared.mask }

    private let stateDot = UIView()
    private let stateLabel = makeLabel("", size: 20, color: .ykFg, weight: .semibold, lines: 1)
    private let routeLabel = makeLabel("", size: 14, color: .ykMuted)
    private let manualButton = makePillLink("手动")
    private let settingsButton = makePillLink("设置")
    private let pane = AutoPaneView()
    private let meterBack = UIView()
    private let meterFill = UIView()
    private var meterWidth: NSLayoutConstraint?
    private let startButton = makeButton("开始自动", size: 17, weight: .semibold,
                                         color: .ykBg, background: .ykAccent,
                                         radius: 14, height: 52)
    private let noticeLabel = makeLabel("", size: 12, color: .ykAmber, lines: 2)
    private let flipButton = UIButton(type: .system)
    private let reverseButton = UIButton(type: .system)
    private var flipped = false
    private var lastMediaKeyAt: Double = 0

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .ykBg

        stateDot.backgroundColor = .ykMuted
        stateDot.layer.cornerRadius = 6
        stateDot.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            stateDot.widthAnchor.constraint(equalToConstant: 10),
            stateDot.heightAnchor.constraint(equalToConstant: 10),
        ])
        stateLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        routeLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let stateRow = UIStackView(arrangedSubviews: [stateDot, stateLabel, routeLabel])
        stateRow.axis = .horizontal
        stateRow.alignment = .center
        stateRow.spacing = 8
        let gap = UIView()
        gap.setContentHuggingPriority(.defaultLow, for: .horizontal)
        manualButton.addTarget(self, action: #selector(goManual), for: .touchUpInside)
        settingsButton.addTarget(self, action: #selector(openSettings), for: .touchUpInside)
        let topRow = UIStackView(arrangedSubviews: [stateRow, gap, manualButton, settingsButton])
        topRow.axis = .horizontal
        topRow.alignment = .center
        topRow.spacing = 8

        // 顶部电平条：和手动页一样，用来确认麦克风到底有没有在录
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
        meterWidth = meterFill.widthAnchor.constraint(equalToConstant: 0)
        meterWidth?.isActive = true

        pane.setContentHuggingPriority(UILayoutPriority(1), for: .vertical)
        pane.heightAnchor.constraint(greaterThanOrEqualToConstant: 180).isActive = true
        pane.onPlayToggle = { AutoEngine.shared.togglePlayback() }

        startButton.addTarget(self, action: #selector(startTapped), for: .touchUpInside)

        flipButton.setTitle("翻转", for: .normal)
        flipButton.setTitleColor(.ykBg, for: .normal)
        flipButton.titleLabel?.font = .systemFont(ofSize: 14, weight: .semibold)
        flipButton.backgroundColor = .ykAccent
        flipButton.layer.cornerRadius = 12
        flipButton.contentEdgeInsets = UIEdgeInsets(top: 0, left: 14, bottom: 0, right: 14)
        flipButton.heightAnchor.constraint(equalToConstant: 32).isActive = true
        flipButton.addTarget(self, action: #selector(flipPane), for: .touchUpInside)

        reverseButton.setTitle("倒屏", for: .normal)
        reverseButton.setTitleColor(.ykBg, for: .normal)
        reverseButton.titleLabel?.font = .systemFont(ofSize: 14, weight: .semibold)
        reverseButton.backgroundColor = .ykAccent
        reverseButton.layer.cornerRadius = 12
        reverseButton.contentEdgeInsets = UIEdgeInsets(top: 0, left: 14, bottom: 0, right: 14)
        reverseButton.heightAnchor.constraint(equalToConstant: 32).isActive = true
        reverseButton.addTarget(self, action: #selector(toggleReverseDisplay), for: .touchUpInside)
        updateReverseDisplayButton()
        NotificationCenter.default.addObserver(self, selector: #selector(displayOrientationChanged),
                                               name: DisplayOrientation.didChange, object: nil)

        let helpButton = makeSmallPill("操作说明")
        helpButton.addTarget(self, action: #selector(openHelp), for: .touchUpInside)
        let historyButton = makeSmallPill("对话记录")
        historyButton.addTarget(self, action: #selector(openHistory), for: .touchUpInside)
        let centerButtons = UIStackView(arrangedSubviews: [flipButton, reverseButton])
        centerButtons.axis = .horizontal
        centerButtons.alignment = .center
        centerButtons.spacing = 8
        centerButtons.translatesAutoresizingMaskIntoConstraints = false
        let bottomRow = UIView()
        bottomRow.translatesAutoresizingMaskIntoConstraints = false
        bottomRow.heightAnchor.constraint(equalToConstant: 32).isActive = true
        for item in [helpButton, centerButtons, historyButton] {
            item.translatesAutoresizingMaskIntoConstraints = false
            bottomRow.addSubview(item)
        }
        NSLayoutConstraint.activate([
            helpButton.leadingAnchor.constraint(equalTo: bottomRow.leadingAnchor),
            helpButton.centerYAnchor.constraint(equalTo: bottomRow.centerYAnchor),
            historyButton.trailingAnchor.constraint(equalTo: bottomRow.trailingAnchor),
            historyButton.centerYAnchor.constraint(equalTo: bottomRow.centerYAnchor),
            centerButtons.centerXAnchor.constraint(equalTo: bottomRow.centerXAnchor),
            centerButtons.centerYAnchor.constraint(equalTo: bottomRow.centerYAnchor),
        ])

        noticeLabel.textAlignment = .center
        noticeLabel.isHidden = true

        let stack = UIStackView(arrangedSubviews: [topRow, meterBack, pane, startButton, bottomRow, noticeLabel])
        stack.axis = .vertical
        stack.spacing = 8
        stack.setCustomSpacing(2, after: topRow)
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: -4),
            stack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 10),
            stack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -10),
            stack.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -12),
        ])

        AutoEngine.shared.onStateChange = { [weak self] in self?.render() }
        AutoEngine.shared.onTurnsChange = { [weak self] in self?.render() }
        AutoEngine.shared.onPlayingChange = { [weak self] playing in self?.pane.setPlaying(playing) }
        AutoEngine.shared.onNotice = { [weak self] in self?.render() }
        AutoEngine.shared.onLevel = { [weak self] level in self?.showLevel(level) }
        // 先声明手动引擎让位，再 prepare() 进入 A2DP 媒体键待命 + NowPlaying，保证一进页单击就能触发
        Engine.shared.suspendedForAuto = true
        Engine.shared.autoMediaKeyHandler = { [weak self] commandID in
            self?.handleAutoMediaKey(commandID)
        }
        AutoEngine.shared.prepare()
        render()
    }

    /// 耳机媒体键在自动页的语义：带 0.4 秒防抖，待开始/已暂停 → 开始/继续；监听中 → 暂停
    private func handleAutoMediaKey(_ commandID: String) {
        guard commandID == "playPause" else { return }
        let now = Date().timeIntervalSince1970
        guard now - lastMediaKeyAt >= 0.4 else { return }
        lastMediaKeyAt = now
        switch AutoEngine.shared.state {
        case .ready:
            AutoEngine.shared.start()
        case .paused:
            AutoEngine.shared.resume()
        case .listening, .recognizing, .translating:
            AutoEngine.shared.pause()
        case .speaking:
            AutoEngine.shared.togglePlayback()
        }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        navigationController?.setNavigationBarHidden(true, animated: animated)
        AutoEngine.shared.refreshStandbyIfIdle()
        updateReverseDisplayButton()
        render()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        navigationController?.setNavigationBarHidden(false, animated: animated)
        if isMovingFromParent {
            Engine.shared.suspendedForAuto = false
            Engine.shared.autoMediaKeyHandler = nil
            AutoEngine.shared.stop(leavingPage: true)
        }
    }

    private func render() {
        let engine = AutoEngine.shared
        let route = "中文→" + Engine.langName(engine.targetLang) + (Settings.shared.model.offlineMode ? " · 离线" : "")
        stateLabel.text = engine.state.label
        routeLabel.text = route
        switch engine.state {
        case .ready:
            stateDot.backgroundColor = .ykMuted
        case .paused:
            stateDot.backgroundColor = .ykAmber
        default:
            stateDot.backgroundColor = .ykAccent
        }
        switch engine.state {
        case .ready:
            startButton.setTitle("开始自动", for: .normal)
            startButton.backgroundColor = UIColor.ykAccent.withAlphaComponent(0.18)
            startButton.setTitleColor(.ykAccent, for: .normal)
            startButton.layer.borderWidth = 1
            startButton.layer.borderColor = UIColor.ykAccent.withAlphaComponent(0.40).cgColor
        case .paused:
            startButton.setTitle("继续自动", for: .normal)
            startButton.backgroundColor = UIColor.ykAccent.withAlphaComponent(0.18)
            startButton.setTitleColor(.ykAccent, for: .normal)
            startButton.layer.borderWidth = 1
            startButton.layer.borderColor = UIColor.ykAccent.withAlphaComponent(0.40).cgColor
        default:
            startButton.setTitle("停止", for: .normal)
            startButton.backgroundColor = UIColor.ykAmber.withAlphaComponent(0.16)
            startButton.setTitleColor(.ykAmber, for: .normal)
            startButton.layer.borderWidth = 1
            startButton.layer.borderColor = UIColor.ykAmber.withAlphaComponent(0.38).cgColor
        }
        let scale = CGFloat(Settings.shared.model.cardFontScale)
        let color = UIColor.ykHex(Settings.shared.model.cardTextColor)
        let placeholder: String
        switch engine.state {
        case .ready:
            placeholder = "点下面“开始自动”"
        case .paused:
            placeholder = "已暂停，点“继续自动”"
        default:
            placeholder = engine.turns.isEmpty ? "直接说话，自动识别语言" : ""
        }
        pane.update(turns: engine.turns, scale: scale, textColor: color, placeholder: placeholder)
        pane.setPlaying(engine.isPlaying)
        noticeLabel.text = engine.notice
        noticeLabel.isHidden = engine.notice.isEmpty
        if engine.state != .listening && engine.state != .recognizing {
            showLevel(0)
        }
    }

    private func showLevel(_ level: Float) {
        let fraction = CGFloat(max(0, min(1, Double(level) * 4)))
        meterWidth?.constant = meterBack.bounds.width * fraction
        meterFill.backgroundColor = .ykAccent
    }

    @objc private func goManual() {
        navigationController?.popViewController(animated: false)
    }

    @objc private func openSettings() {
        navigationController?.pushViewController(SettingsHomeController(), animated: true)
    }

    @objc private func startTapped() {
        switch AutoEngine.shared.state {
        case .ready:
            AutoEngine.shared.start()
        case .paused:
            AutoEngine.shared.resume()
        default:
            AutoEngine.shared.stop()
        }
    }

    @objc private func flipPane() {
        flipped.toggle()
        UIView.animate(withDuration: 0.3) {
            self.pane.transform = self.flipped ? CGAffineTransform(rotationAngle: .pi) : .identity
        }
        flipButton.setTitle(flipped ? "翻回来" : "翻转", for: .normal)
        pane.scrollToTop()
    }

    @objc private func toggleReverseDisplay() {
        DisplayOrientation.shared.toggle()
    }

    @objc private func displayOrientationChanged() {
        updateReverseDisplayButton()
    }

    private func updateReverseDisplayButton() {
        let on = DisplayOrientation.shared.upsideDown
        reverseButton.setTitle(on ? "回正屏" : "倒屏", for: .normal)
        reverseButton.setTitleColor(.ykBg, for: .normal)
        reverseButton.backgroundColor = on ? .ykAmber : .ykAccent
    }

    @objc private func openHelp() {
        navigationController?.pushViewController(HelpController(), animated: true)
    }

    @objc private func openHistory() {
        navigationController?.pushViewController(AutoHistoryController(), animated: true)
    }
}

// MARK: - 自动模式设置

final class AutoSettingsController: UIViewController {
    private let routeStack = UIStackView()
    private let endSilenceButton = makeButton("900 毫秒", size: 15, weight: .medium, radius: 11, height: 36)
    private let autoSpeakSwitch = UISwitch()
    private let prewarmButton = makeButton("预热离线模型（Tiny + 中文 + 翻译）", size: 16, weight: .medium,
                                            radius: 12, height: 44)
    private let statusLabel = makeLabel("", size: 13, color: .ykMuted)

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "自动模式"
        view.backgroundColor = .ykBg
        routeStack.axis = .vertical
        routeStack.spacing = 10
        let stack = makeForm(in: view)
        stack.addArrangedSubview(makeLabel("只在安静环境用。自动模式的开关在主页顶部“自动”。", size: 14, color: .ykMuted))
        stack.addArrangedSubview(makeLabel("听到中文，播报成", size: 13, color: .ykMuted))
        stack.addArrangedSubview(routeStack)
        stack.addArrangedSubview(makeLabel("听到英文 → 播报中文（固定）", size: 15, color: .ykFg))
        stack.addArrangedSubview(makeLabel("听到马来文 → 播报中文（固定）", size: 15, color: .ykFg))
        stack.addArrangedSubview(makeLabel("中文只播一种，不会同时播英+马。自动模式与手动模式互不影响；手动模式的“我说中文，播报成”仍在 朗读 页。", size: 13, color: .ykMuted))

        stack.addArrangedSubview(makeLabel("离线自动模式", size: 15, color: .ykFg, weight: .semibold))
        endSilenceButton.contentHorizontalAlignment = .trailing
        endSilenceButton.addTarget(self, action: #selector(endSilenceTapped), for: .touchUpInside)
        stack.addArrangedSubview(makeRow("句尾静音多久算说完", endSilenceButton))
        stack.addArrangedSubview(makeLabel("离线自动模式说话停顿超过这个时间才断句。太长反应慢，太短容易把一句话切碎；默认 900 毫秒，可填 300~3000 毫秒（例如有停顿可填 1500 或 2000）。", size: 13, color: .ykMuted))

        autoSpeakSwitch.addAction(UIAction { [weak self] _ in
            Settings.shared.model.offlineAutoSpeak = self?.autoSpeakSwitch.isOn ?? true
            Settings.shared.save()
        }, for: .valueChanged)
        stack.addArrangedSubview(makeRow("自动朗读译文（关=只上屏）", autoSpeakSwitch))

        prewarmButton.addTarget(self, action: #selector(prewarmTapped), for: .touchUpInside)
        stack.addArrangedSubview(prewarmButton)
        statusLabel.numberOfLines = 0
        stack.addArrangedSubview(statusLabel)

        refresh()
    }

    private func refresh() {
        routeStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let selected = Settings.shared.model.autoBroadcastTarget
        let options: [(String, String)] = [("马来语", "ms"), ("英语", "en")]
        for (title, value) in options {
            let chosen = selected == value
            let button = makeButton((chosen ? "✓  " : "") + title, size: 17, weight: .medium,
                                    color: chosen ? .ykBg : .ykFg,
                                    background: chosen ? .ykAccent : .ykCard,
                                    radius: 14, height: 50)
            button.contentHorizontalAlignment = .leading
            button.contentEdgeInsets = UIEdgeInsets(top: 0, left: 16, bottom: 0, right: 16)
            button.addAction(UIAction { [weak self] _ in
                Settings.shared.model.autoBroadcastTarget = value
                Settings.shared.save()
                self?.refresh()
            }, for: .touchUpInside)
            routeStack.addArrangedSubview(button)
        }
        let ms = Int((Settings.shared.model.offlineAutoEndSilence * 1000).rounded())
        endSilenceButton.setTitle("\(ms) 毫秒", for: .normal)
        autoSpeakSwitch.isOn = Settings.shared.model.offlineAutoSpeak
    }

    @objc private func endSilenceTapped() {
        let currentMs = Int((Settings.shared.model.offlineAutoEndSilence * 1000).rounded())
        let alert = UIAlertController(title: "离线自动断句等待（毫秒）",
                                      message: "说话停顿超过这个时间才认为一句结束。可填 300~3000 毫秒；太长反应慢，太短容易把一句切碎；默认 900。",
                                      preferredStyle: .alert)
        alert.addTextField { field in
            field.text = "\(currentMs)"
            field.placeholder = "900"
            field.keyboardType = .numberPad
            field.textAlignment = .right
            field.textColor = .label
        }
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        alert.addAction(UIAlertAction(title: "保存", style: .default) { [weak self, weak alert] _ in
            let text = alert?.textFields?.first?.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard let value = Int(text) else { return }
            let clamped = max(300, min(3000, value))
            Settings.shared.model.offlineAutoEndSilence = Double(clamped) / 1000.0
            Settings.shared.save()
            Engine.shared.note("离线自动断句等待：\(clamped) 毫秒")
            self?.refresh()
        })
        present(alert, animated: true)
    }

    @objc private func prewarmTapped() {
        prewarmButton.isEnabled = false
        statusLabel.text = "正在预热离线模型…"
        let group = DispatchGroup()
        var asrError: Error?
        group.enter()
        OfflineASR.shared.prewarm { error in
            asrError = error
            group.leave()
        }
        group.enter()
        OfflineTranslationService.shared.prewarm {
            group.leave()
        }
        group.notify(queue: .main) { [weak self] in
            guard let self = self else { return }
            self.prewarmButton.isEnabled = true
            if let error = asrError {
                self.statusLabel.text = "预热失败：\(error.localizedDescription)"
            } else {
                self.statusLabel.text = "离线模型预热完成，可以开始使用。"
            }
        }
    }
}

// MARK: - 自动对话记录

final class AutoHistoryController: UIViewController {
    override func viewDidLoad() {
        super.viewDidLoad()
        title = "自动对话记录"
        view.backgroundColor = .ykBg
        let stack = makeForm(in: view)
        let turns = AutoEngine.shared.turns
        if turns.isEmpty {
            stack.addArrangedSubview(makeLabel("还没有自动对话。", size: 15, color: .ykMuted))
            return
        }
        for turn in turns.reversed() {
            let isMine = turn.who == .me
            let tag = makeLabel((isMine ? "我 · " : "对方 · ")
                                + Engine.langName(turn.source) + " → " + Engine.langName(turn.target),
                                size: 12, color: isMine ? .ykAccent : .ykAmber)
            let original = makeLabel("原文：" + turn.text, size: 13, color: .ykMuted)
            let translation = makeLabel(turn.translation.isEmpty ? "翻译中…" : turn.translation,
                                        size: 18, color: .ykFg, weight: .semibold)
            let block = UIStackView(arrangedSubviews: [tag, translation, original])
            block.axis = .vertical
            block.spacing = 4
            let save = makeMiniTermPill("存", background: .ykAccent)
            save.accessibilityLabel = "存为术语"
            save.isEnabled = !turn.text.isEmpty
            save.alpha = turn.text.isEmpty ? 0.35 : 1
            save.addAction(UIAction { [weak self] _ in
                self?.presentAutoTerm(turn, markingWrong: false)
            }, for: .touchUpInside)
            let fix = makeMiniTermPill("纠", background: .ykAmber)
            fix.accessibilityLabel = "修正这条错译"
            fix.isEnabled = !turn.text.isEmpty
            fix.alpha = turn.text.isEmpty ? 0.35 : 1
            fix.addAction(UIAction { [weak self] _ in
                self?.presentAutoTerm(turn, markingWrong: true)
            }, for: .touchUpInside)
            let row = UIStackView(arrangedSubviews: [block, save, fix])
            row.axis = .horizontal
            row.alignment = .top
            row.spacing = 8
            stack.addArrangedSubview(row)
        }
    }

    private func presentAutoTerm(_ turn: AutoEngine.Turn, markingWrong: Bool) {
        let source = turn.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !source.isEmpty else { return }
        let alert = UIAlertController(title: markingWrong ? "修正这条错译并存入术语库" : "存为翻译术语",
                                      message: "原文可改；译文留空就不存。保存后识别热词需后端同步重启才生效。",
                                      preferredStyle: .alert)
        alert.addTextField { $0.text = source; $0.placeholder = "原文（≤100字）" }
        alert.addTextField { $0.text = turn.translation; $0.placeholder = "译文（留空不存）" }
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        alert.addAction(UIAlertAction(title: "保存", style: .default) { _ in
            guard let fields = alert.textFields, fields.count >= 2 else { return }
            let src = fields[0].text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let dst = fields[1].text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !src.isEmpty else {
                showTermResult("原文为空，请先填写再保存。", host: self, title: "没有原文")
                return
            }
            guard !dst.isEmpty else {
                showTermResult("译文为空，请先填写再保存。", host: self, title: "没有译文")
                return
            }
            let lang = ["zh", "en", "ms"].contains(turn.target) ? turn.target : ""
            TermsStore.shared.depositContext(source: src, pairs: [(target: dst, lang: lang)]) { message in
                DispatchQueue.main.async {
                    showTermResult(message, host: self)
                }
            }
        })
        present(alert, animated: true)
    }
}
