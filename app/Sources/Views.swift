import UIKit
import AVFoundation
import AVKit
import MediaPlayer

extension UIColor {
    static let ykBg = UIColor(red: 0.055, green: 0.09, blue: 0.19, alpha: 1)
    static let ykCard = UIColor(red: 0.09, green: 0.13, blue: 0.29, alpha: 1)
    static let ykMine = UIColor(red: 0.12, green: 0.22, blue: 0.27, alpha: 1)
    static let ykTheirs = UIColor(red: 0.25, green: 0.18, blue: 0.08, alpha: 1)
    static let ykFg = UIColor(red: 0.92, green: 0.94, blue: 0.98, alpha: 1)
    static let ykMuted = UIColor(red: 0.64, green: 0.69, blue: 0.80, alpha: 1)
    static let ykAccent = UIColor(red: 0.47, green: 0.85, blue: 0.82, alpha: 1)
    static let ykAmber = UIColor(red: 0.96, green: 0.73, blue: 0.26, alpha: 1)
    /// 大字卡可以选的文字颜色
    static let ykTextColors = ["#EAF0FA", "#78D8D0", "#F5BA42", "#FFFFFF", "#FFB3A7", "#C5CCFF"]

    /// 把 "#RRGGBB" 或 "#RRGGBBAA" 变成颜色；6 位自动补满不透明
    static func ykHex(_ hex: String) -> UIColor {
        var text = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("#") { text.removeFirst() }
        if text.count == 6 { text += "FF" }
        guard text.count == 8, let value = UInt32(text, radix: 16) else { return .ykFg }
        return UIColor(red: CGFloat((value >> 24) & 0xFF) / 255,
                       green: CGFloat((value >> 16) & 0xFF) / 255,
                       blue: CGFloat((value >> 8) & 0xFF) / 255,
                       alpha: CGFloat(value & 0xFF) / 255)
    }
}

// MARK: - 小工具

func makeLabel(_ text: String, size: CGFloat, color: UIColor,
                       weight: UIFont.Weight = .regular, lines: Int = 0) -> UILabel {
    let label = UILabel()
    label.text = text
    label.font = .systemFont(ofSize: size, weight: weight)
    label.textColor = color
    label.numberOfLines = lines
    return label
}

func makeButton(_ title: String, size: CGFloat = 17, weight: UIFont.Weight = .semibold,
                        color: UIColor = .ykFg, background: UIColor = .ykCard,
                        radius: CGFloat = 16, height: CGFloat = 56) -> UIButton {
    let button = UIButton(type: .system)
    button.setTitle(title, for: .normal)
    button.setTitleColor(color, for: .normal)
    button.titleLabel?.font = .systemFont(ofSize: size, weight: weight)
    button.backgroundColor = background
    button.layer.cornerRadius = radius
    button.heightAnchor.constraint(equalToConstant: height).isActive = true
    return button
}

private func makeLink(_ title: String) -> UIButton {
    let button = UIButton(type: .system)
    button.setTitle(title, for: .normal)
    button.setTitleColor(.ykAccent, for: .normal)
    button.titleLabel?.font = .systemFont(ofSize: 17, weight: .medium)
    button.heightAnchor.constraint(equalToConstant: 32).isActive = true
    return button
}

/// 主页顶部的小按钮：字比重播按钮还小一点，底色和重播按钮一致
func makePillLink(_ title: String) -> UIButton {
    let button = UIButton(type: .system)
    button.setTitle(title, for: .normal)
    button.setTitleColor(.ykFg, for: .normal)
    button.titleLabel?.font = .systemFont(ofSize: 14, weight: .medium)
    button.backgroundColor = .ykCard
    button.layer.cornerRadius = 11
    button.contentEdgeInsets = UIEdgeInsets(top: 0, left: 12, bottom: 0, right: 12)
    button.heightAnchor.constraint(equalToConstant: 32).isActive = true
    return button
}

/// 主页最底下的小胶囊：操作说明 / 对话记录
func makeSmallPill(_ title: String) -> UIButton {
    let button = UIButton(type: .system)
    button.setTitle(title, for: .normal)
    button.setTitleColor(.ykFg, for: .normal)
    button.titleLabel?.font = .systemFont(ofSize: 12, weight: .medium)
    button.backgroundColor = .ykCard
    button.layer.cornerRadius = 9
    button.contentEdgeInsets = UIEdgeInsets(top: 0, left: 10, bottom: 0, right: 10)
    button.heightAnchor.constraint(equalToConstant: 26).isActive = true
    return button
}

/// 对话记录里的单字按钮：固定尺寸，整齐，不随文字长短变
func makeMiniTermPill(_ title: String, background: UIColor) -> UIButton {
    let button = UIButton(type: .system)
    button.setTitle(title, for: .normal)
    button.setTitleColor(.ykBg, for: .normal)
    button.titleLabel?.font = .systemFont(ofSize: 14, weight: .bold)
    button.backgroundColor = background
    button.layer.cornerRadius = 8
    button.widthAnchor.constraint(equalToConstant: 30).isActive = true
    button.heightAnchor.constraint(equalToConstant: 28).isActive = true
    return button
}

/// 对话记录里的存术语 / 标错译按钮：显眼一点，底色和文字都清楚
func makeTermPill(_ title: String, background: UIColor) -> UIButton {
    let button = UIButton(type: .system)
    button.setTitle(title, for: .normal)
    button.setTitleColor(.ykBg, for: .normal)
    button.titleLabel?.font = .systemFont(ofSize: 13, weight: .semibold)
    button.backgroundColor = background
    button.layer.cornerRadius = 9
    button.contentEdgeInsets = UIEdgeInsets(top: 0, left: 12, bottom: 0, right: 12)
    button.heightAnchor.constraint(equalToConstant: 30).isActive = true
    return button
}

func makeRow(_ title: String, _ control: UIView) -> UIView {
    let label = makeLabel(title, size: 16, color: .ykFg)
    let stack = UIStackView(arrangedSubviews: [label, control])
    stack.axis = .horizontal
    stack.alignment = .center
    stack.spacing = 12
    // 输入框要占满剩下的宽度，其他控件靠右就行
    let isField = control is UITextField
    label.setContentHuggingPriority(isField ? .defaultHigh : .defaultLow, for: .horizontal)
    control.setContentHuggingPriority(isField ? .defaultLow : .required, for: .horizontal)
    return stack
}

private func makeField(_ placeholder: String) -> UITextField {
    let field = UITextField()
    field.placeholder = placeholder
    field.borderStyle = .none
    field.layer.cornerRadius = 10
    field.layer.borderWidth = 1
    field.layer.borderColor = UIColor(white: 1, alpha: 0.18).cgColor
    field.textColor = .ykFg
    field.backgroundColor = .ykCard
    field.font = .systemFont(ofSize: 16)
    field.keyboardAppearance = .dark
    field.autocapitalizationType = .none
    field.autocorrectionType = .no
    field.heightAnchor.constraint(equalToConstant: 44).isActive = true
    let pad = UIView(frame: CGRect(x: 0, y: 0, width: 12, height: 1))
    field.leftView = pad
    field.leftViewMode = .always
    field.rightView = pad
    field.rightViewMode = .always
    return field
}

/// 一页的内容放在能滚动的框里，键盘弹出来也不会挡住
func makeForm(in view: UIView) -> UIStackView {
    let scroll = UIScrollView()
    scroll.keyboardDismissMode = .interactive
    scroll.alwaysBounceVertical = true
    scroll.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(scroll)
    let stack = UIStackView()
    stack.axis = .vertical
    stack.spacing = 14
    stack.translatesAutoresizingMaskIntoConstraints = false
    scroll.addSubview(stack)
    NSLayoutConstraint.activate([
        scroll.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
        scroll.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor),
        scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
        scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 16),
        stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -24),
        stack.leadingAnchor.constraint(equalTo: scroll.frameLayoutGuide.leadingAnchor, constant: 20),
        stack.trailingAnchor.constraint(equalTo: scroll.frameLayoutGuide.trailingAnchor, constant: -20),
    ])
    return stack
}

/// 设置首页的一行：点进去
private func makeNavRow(_ title: String, _ detail: String, action: @escaping () -> Void) -> UIView {
    let button = UIButton(type: .system)
    let text = NSMutableAttributedString(string: title + "\n", attributes: [
        .font: UIFont.systemFont(ofSize: 17, weight: .semibold),
        .foregroundColor: UIColor.ykFg,
    ])
    text.append(NSAttributedString(string: detail, attributes: [
        .font: UIFont.systemFont(ofSize: 13),
        .foregroundColor: UIColor.ykMuted,
    ]))
    button.setAttributedTitle(text, for: .normal)
    button.titleLabel?.numberOfLines = 0
    button.contentHorizontalAlignment = .left
    button.contentEdgeInsets = UIEdgeInsets(top: 12, left: 16, bottom: 12, right: 16)
    button.backgroundColor = .ykCard
    button.layer.cornerRadius = 14
    button.addAction(UIAction { _ in action() }, for: .touchUpInside)
    return button
}

// MARK: - 根控制器

final class RootController: UINavigationController {
    init() {
        super.init(nibName: nil, bundle: nil)
        navigationBar.barStyle = .black
        navigationBar.isTranslucent = false
        navigationBar.barTintColor = .ykBg
        navigationBar.tintColor = .ykAccent
        navigationBar.titleTextAttributes = [.foregroundColor: UIColor.ykFg]
        let first: UIViewController
        if Settings.shared.isConfigured || Settings.shared.model.offlineMode {
            first = MainController()
        } else {
            first = ConnectionController(firstRun: true)
        }
        setViewControllers([first], animated: false)
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
    }

    /// 设置连上了，换到主页
    func showMain() {
        setViewControllers([MainController()], animated: true)
    }

    // MARK: 整页倒屏 / 方向锁定

    /// 只允许当前模式对应的单一方向：普通=竖屏，倒屏=倒置竖屏；不会被重力感应来回切
    override var supportedInterfaceOrientations: UIInterfaceOrientationMask {
        DisplayOrientation.shared.mask
    }

    override var prefersStatusBarHidden: Bool {
        DisplayOrientation.shared.upsideDown
    }

    override var preferredStatusBarStyle: UIStatusBarStyle { .lightContent }

    override var childForStatusBarHidden: UIViewController? { nil }

    override var childForStatusBarStyle: UIViewController? { nil }
}

// MARK: - 对话分栏

/// 半边对话：上面标题，下面按“最新在上、旧的在下”排；最新一条完整显示，旧消息压成一行
final class TurnPaneView: UIView {
    let titleLabel = makeLabel("", size: 12, color: .ykMuted, weight: .medium)
    /// 点这一栏右上角的 ▶/■
    var onPlayToggle: (() -> Void)?
    private let playButton = UIButton(type: .system)
    private let scroll = UIScrollView()
    private let content = UIStackView()
    /// 这一栏最新一条的对象身份；只有换了新一条才回到顶部，当前这条文字更新不打断翻历史
    private var lastLatestID: ObjectIdentifier?

    override init(frame: CGRect) {
        super.init(frame: frame)
        translatesAutoresizingMaskIntoConstraints = false
        clipsToBounds = true
        layer.cornerRadius = 18
        layer.borderWidth = 1.5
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

    /// 这一栏在放声音时显示 ■，否则显示 ▶；始终只有一个符号
    func setPlaying(_ playing: Bool) {
        playButton.setTitle(playing ? "■" : "▶", for: .normal)
    }

    @objc private func playTapped() {
        onPlayToggle?()
    }

    func update(turns: [Engine.Turn], who: Engine.Who, spokenLang: String,
                showOriginal: Bool, scale: CGFloat, textColor: UIColor, placeholder: String) {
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
            // 最新一条和第一条历史之间不加分割线；旧消息之间保留细线
            if index > 1 {
                let line = UIView()
                line.backgroundColor = UIColor(white: 1, alpha: 0.12)
                line.heightAnchor.constraint(equalToConstant: 1).isActive = true
                content.addArrangedSubview(line)
            }
            if index == 0 {
                content.addArrangedSubview(fullBlock(turn, who: who, spokenLang: spokenLang,
                                                     showOriginal: showOriginal, scale: scale, textColor: textColor))
            } else {
                content.addArrangedSubview(olderBlock(turn, who: who, spokenLang: spokenLang,
                                                      showOriginal: showOriginal, scale: scale, textColor: textColor))
            }
        }
        setNeedsLayout()
        if latestChanged { scrollToTop() }
    }

    /// 回到内容顶部（最新一条）。翻到对面时也调用，保证同事先看到最新
    func scrollToTop(animated: Bool = false) {
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            self.layoutIfNeeded()
            self.scroll.setContentOffset(.zero, animated: animated)
        }
    }

    // MARK: 内容

    private func fullBlock(_ turn: Engine.Turn, who: Engine.Who, spokenLang: String,
                           showOriginal: Bool, scale: CGFloat, textColor: UIColor) -> UIView {
        let text = texts(turn, who: who, spokenLang: spokenLang)
        let tag = makeLabel(text.tag, size: 12, color: .ykMuted)
        let main = makeLabel(text.main, size: 26 * scale, color: textColor, weight: .semibold)
        let sub = makeLabel(text.sub, size: 15 * scale, color: textColor.withAlphaComponent(0.9))
        let original = makeLabel(text.original, size: 13 * scale, color: .ykMuted, lines: 2)

        let stack = UIStackView(arrangedSubviews: [tag, main])
        stack.axis = .vertical
        stack.spacing = 4
        if !text.sub.isEmpty { stack.addArrangedSubview(sub) }
        if showOriginal && !text.original.isEmpty && !(who == .them && turn.source.lowercased() == "zh") {
            stack.addArrangedSubview(original)
        }
        return stack
    }

    /// 旧消息：主译文 + 另一种译文/原文，完整换行，不再截成一行
    private func olderBlock(_ turn: Engine.Turn, who: Engine.Who, spokenLang: String,
                            showOriginal: Bool, scale: CGFloat, textColor: UIColor) -> UIView {
        let text = texts(turn, who: who, spokenLang: spokenLang)
        let tag = makeLabel(text.tag, size: 11, color: .ykMuted)
        let main = makeLabel(text.main, size: 20 * scale, color: textColor)
        let stack = UIStackView(arrangedSubviews: [tag, main])
        stack.axis = .vertical
        stack.spacing = 3
        // 上半栏：旧消息也补“另一种译文”，对方看英语或马来语都行
        if who == .me && !text.sub.isEmpty {
            stack.addArrangedSubview(makeLabel(text.sub, size: 12 * scale, color: textColor.withAlphaComponent(0.9)))
        }
        // 原文：上半栏是我说的中文（翻过去时隐藏）；下半栏是对方的外语原文，识别成中文时不重复
        if showOriginal && !text.original.isEmpty && !(who == .them && turn.source.lowercased() == "zh") {
            stack.addArrangedSubview(makeLabel(text.original, size: 12 * scale, color: .ykMuted, lines: 2))
        }
        return stack
    }

    private func texts(_ turn: Engine.Turn, who: Engine.Who,
                       spokenLang: String) -> (tag: String, main: String, sub: String, original: String) {
        let isMine = who == .me
        if turn.text.isEmpty {
            return (isMine ? "我 · 正在听" : "对方 · 正在听",
                    isMine ? "正在听我说…" : "正在听对方说…", "", "")
        }
        let language = turn.source.isEmpty ? (isMine ? "zh" : "") : turn.source
        let tag = (isMine ? "我 · " : "对方 · ") + (language.isEmpty ? "…" : Engine.langName(language))
        if isMine {
            let main = turn.translations[spokenLang] ?? turn.translations["ms"] ?? turn.translations["en"] ?? "翻译中…"
            let other = spokenLang == "en" ? "ms" : "en"
            let sub = turn.translations[other] ?? ""
            return (tag, main, sub, "我：" + turn.text)
        }
        let main = turn.translations["zh"] ?? "翻译中…"
        return (tag, main, "", "原文：" + turn.text)
    }
}

// MARK: - 主页

/// 状态行 + 工具行 + 拉满的大卡片 + 两个按钮。没有标题行，顶部直接拉满
final class MainController: UIViewController {

    override var supportedInterfaceOrientations: UIInterfaceOrientationMask { DisplayOrientation.shared.mask }

    private let stateDot = UIView()
    private let stateLabel = makeLabel("待命", size: 24, color: .ykFg, weight: .semibold, lines: 1)
    private let meterBack = UIView()
    private let meterFill = UIView()
    private var meterWidth: NSLayoutConstraint?
    private let powerButton = UIButton(type: .system)
    private let mePane = TurnPaneView(frame: .zero)
    private let themPane = TurnPaneView(frame: .zero)
    private let flipButton = UIButton(type: .system)
    private let reverseButton = UIButton(type: .system)
    private let meButton = UIButton(type: .system)
    private let themButton = UIButton(type: .system)
    private let alertLabel = makeLabel("", size: 12, color: .ykAmber, lines: 2)
    private var pressStart: [ObjectIdentifier: TimeInterval] = [:]
    /// 这一下是不是“从待命开始听”的那一下。第一下松手不能当成结束，后面再点一下才算
    private var pressStartedTurn: [ObjectIdentifier: Bool] = [:]
    private var flipped = false
    /// 进自动模式前手动是开着的；从自动页回来要恢复手动
    private var suspendedForAuto = false

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .ykBg

        // 状态和三个入口挤在同一行，右对齐
        stateDot.backgroundColor = .ykMuted
        stateDot.layer.cornerRadius = 6
        stateDot.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            stateDot.widthAnchor.constraint(equalToConstant: 10),
            stateDot.heightAnchor.constraint(equalToConstant: 10),
        ])
        stateLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        let stateRow = UIStackView(arrangedSubviews: [stateDot, stateLabel])
        stateRow.axis = .horizontal
        stateRow.alignment = .center
        stateRow.spacing = 10
        let linkGap = UIView()
        linkGap.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let historyLink = makePillLink("历史")
        historyLink.addTarget(self, action: #selector(openHistory), for: .touchUpInside)
        let autoLink = makePillLink("自动")
        autoLink.addTarget(self, action: #selector(openAuto), for: .touchUpInside)
        let settingsLink = makePillLink("设置")
        settingsLink.addTarget(self, action: #selector(openSettings), for: .touchUpInside)
        powerButton.setTitle("退出", for: .normal)
        powerButton.setTitleColor(.ykFg, for: .normal)
        powerButton.titleLabel?.font = .systemFont(ofSize: 14, weight: .medium)
        powerButton.backgroundColor = .ykCard
        powerButton.layer.cornerRadius = 11
        powerButton.contentEdgeInsets = UIEdgeInsets(top: 0, left: 12, bottom: 0, right: 12)
        powerButton.heightAnchor.constraint(equalToConstant: 32).isActive = true
        powerButton.addTarget(self, action: #selector(togglePower), for: .touchUpInside)
        let topRow = UIStackView(arrangedSubviews: [stateRow, linkGap, autoLink, historyLink, settingsLink, powerButton])
        topRow.axis = .horizontal
        topRow.alignment = .center
        topRow.spacing = 8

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

        // 底部中间并排两个小胶囊：翻转（只转上半区卡片）+ 倒屏（整页旋转）
        flipButton.setTitle("翻转", for: .normal)
        flipButton.setTitleColor(.ykBg, for: .normal)
        flipButton.titleLabel?.font = .systemFont(ofSize: 14, weight: .semibold)
        flipButton.backgroundColor = .ykAccent
        flipButton.layer.cornerRadius = 12
        flipButton.contentEdgeInsets = UIEdgeInsets(top: 0, left: 14, bottom: 0, right: 14)
        flipButton.heightAnchor.constraint(equalToConstant: 32).isActive = true
        flipButton.addTarget(self, action: #selector(flipCard), for: .touchUpInside)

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

        // 上下两个对话区：上半是我说的（可翻转），下半是对方说的（不翻）
        mePane.titleLabel.text = "我 → 对面"
        mePane.titleLabel.textColor = .ykAccent
        mePane.backgroundColor = .ykMine
        mePane.layer.borderColor = UIColor.ykAccent.withAlphaComponent(0.7).cgColor
        themPane.titleLabel.text = "对方 → 我"
        themPane.titleLabel.textColor = .ykAmber
        themPane.backgroundColor = .ykTheirs
        themPane.layer.borderColor = UIColor.ykAmber.withAlphaComponent(0.7).cgColor
        for pane in [mePane, themPane] {
            pane.setContentHuggingPriority(UILayoutPriority(1), for: .vertical)
            pane.heightAnchor.constraint(greaterThanOrEqualToConstant: 160).isActive = true
        }

        // 每栏右上角的 ▶/■ 各管各的音频
        mePane.onPlayToggle = { Engine.shared.togglePlayback(who: .me) }
        themPane.onPlayToggle = { Engine.shared.togglePlayback(who: .them) }

        meButton.setTitle("我说", for: .normal)
        themButton.setTitle("对方说", for: .normal)
        for button in [meButton, themButton] {
            button.titleLabel?.font = .systemFont(ofSize: 20, weight: .bold)
            button.layer.cornerRadius = 16
            button.heightAnchor.constraint(equalToConstant: 58).isActive = true
            button.addTarget(self, action: #selector(buttonDown(_:)), for: .touchDown)
            button.addTarget(self, action: #selector(buttonUp(_:)), for: [.touchUpInside, .touchUpOutside, .touchCancel])
        }
        let buttons = UIStackView(arrangedSubviews: [meButton, themButton])
        buttons.axis = .horizontal
        buttons.distribution = .fillEqually
        buttons.spacing = 12

        // 底部一行：操作说明（左）+ 中间并排的「翻转 / 倒屏」+ 对话记录（右）
        let helpButton = makeSmallPill("操作说明")
        helpButton.addTarget(self, action: #selector(openHelp), for: .touchUpInside)
        let historySmall = makeSmallPill("对话记录")
        historySmall.addTarget(self, action: #selector(openHistory), for: .touchUpInside)
        let centerButtons = UIStackView(arrangedSubviews: [flipButton, reverseButton])
        centerButtons.axis = .horizontal
        centerButtons.alignment = .center
        centerButtons.spacing = 8
        centerButtons.translatesAutoresizingMaskIntoConstraints = false
        let bottomRow = UIView()
        bottomRow.translatesAutoresizingMaskIntoConstraints = false
        bottomRow.heightAnchor.constraint(equalToConstant: 32).isActive = true
        for item in [helpButton, centerButtons, historySmall] {
            item.translatesAutoresizingMaskIntoConstraints = false
            bottomRow.addSubview(item)
        }
        NSLayoutConstraint.activate([
            helpButton.leadingAnchor.constraint(equalTo: bottomRow.leadingAnchor),
            helpButton.centerYAnchor.constraint(equalTo: bottomRow.centerYAnchor),
            historySmall.trailingAnchor.constraint(equalTo: bottomRow.trailingAnchor),
            historySmall.centerYAnchor.constraint(equalTo: bottomRow.centerYAnchor),
            // 翻转和倒屏并排固定在整行正中
            centerButtons.centerXAnchor.constraint(equalTo: bottomRow.centerXAnchor),
            centerButtons.centerYAnchor.constraint(equalTo: bottomRow.centerYAnchor),
        ])
        alertLabel.textAlignment = .center
        alertLabel.lineBreakMode = .byTruncatingTail
        alertLabel.isHidden = true

        let stack = UIStackView(arrangedSubviews: [topRow, meterBack, mePane, themPane, buttons, bottomRow, alertLabel])
        // 两块对话区一样高；等它们都进 stack 有共同父视图后再激活
        mePane.heightAnchor.constraint(equalTo: themPane.heightAnchor).isActive = true
        stack.axis = .vertical
        stack.spacing = 6
        stack.setCustomSpacing(2, after: topRow)
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            // 顶部与自动页统一；待命/按钮和电平条之间留 2pt
            stack.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: -4),
            // 两边留白从 20 收到 10，对话面板整体加宽，文字离屏幕边仍有余量
            stack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 10),
            stack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -10),
            stack.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -6),
        ])
        render()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        navigationController?.setNavigationBarHidden(true, animated: animated)
        Engine.shared.onStateChange = { [weak self] _ in self?.render() }
        Engine.shared.onLog = { [weak self] in self?.renderLog() }
        Engine.shared.onLevel = { [weak self] level in self?.showLevel(level) }
        Engine.shared.onPlaybackChange = { [weak self] who in
            self?.mePane.setPlaying(who == .me)
            self?.themPane.setPlaying(who == .them)
        }
        mePane.setPlaying(Engine.shared.playingWho == .me)
        themPane.setPlaying(Engine.shared.playingWho == .them)
        if suspendedForAuto {
            suspendedForAuto = false
            Engine.shared.wake()
        }
        updateReverseDisplayButton()
        render()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        navigationController?.setNavigationBarHidden(false, animated: animated)
    }

    // MARK: 刷新

    private func render() {
        let offlineTag = Settings.shared.model.offlineMode ? " · 离线" : ""
        // 离线字样多占两位：字号收一点，避免把右边几个入口挤掉
        stateLabel.font = .systemFont(ofSize: Settings.shared.model.offlineMode ? 20 : 24, weight: .semibold)
        if Engine.shared.isDormant {
            stateLabel.text = "未开启" + offlineTag
            stateDot.backgroundColor = .ykMuted
            powerButton.setTitle("开启", for: .normal)
            meButton.setTitle("我说", for: .normal)
            themButton.setTitle("对方说", for: .normal)
            meButton.backgroundColor = .ykCard
            meButton.setTitleColor(.ykFg, for: .normal)
            themButton.backgroundColor = .ykCard
            themButton.setTitleColor(.ykFg, for: .normal)
            renderPanes()
            renderLog()
            return
        }
        let state = Engine.shared.state
        stateLabel.text = state.rawValue + offlineTag
        powerButton.setTitle("退出", for: .normal)
        if state == .idle { meterWidth?.constant = 0 }
        switch state {
        case .idle: stateDot.backgroundColor = .ykMuted
        case .listeningMe: stateDot.backgroundColor = .ykAccent
        case .listeningThem: stateDot.backgroundColor = .ykAmber
        default: stateDot.backgroundColor = .ykFg
        }
        let listeningMe = state == .listeningMe
        let listeningThem = state == .listeningThem
        meButton.setTitle(listeningMe ? "说完了" : "我说", for: .normal)
        themButton.setTitle(listeningThem ? "对方说完了" : "对方说", for: .normal)
        meButton.backgroundColor = listeningMe ? .ykAccent : .ykCard
        meButton.setTitleColor(listeningMe ? .ykBg : .ykFg, for: .normal)
        themButton.backgroundColor = listeningThem ? .ykAmber : .ykCard
        themButton.setTitleColor(listeningThem ? .ykBg : .ykFg, for: .normal)
        renderPanes()
        renderLog()
    }

    /// 两块对话区各画各的：上半我说的话（可翻转），下半对方说的话
    private func renderPanes() {
        let model = Settings.shared.model
        let textColor = UIColor.ykHex(model.cardTextColor)
        let scale = CGFloat(model.cardFontScale)
        let spoken = Engine.shared.spokenLanguage()
        mePane.update(turns: Engine.shared.turns.filter { $0.who == .me },
                      who: .me, spokenLang: spoken, showOriginal: !flipped,
                      scale: scale, textColor: textColor,
                      placeholder: "按下面的“我说”开始")
        themPane.update(turns: Engine.shared.turns.filter { $0.who == .them },
                        who: .them, spokenLang: spoken, showOriginal: true,
                        scale: scale, textColor: textColor,
                        placeholder: "按下面的“对方说”开始")
    }

    private func renderLog() {
        let last = Engine.shared.logs.last ?? ""
        // 出问题时在主页底部亮一行；完整日志在 设置 → 诊断
        if last.contains("失败") || last.contains("超时") || last.contains("没要回来") {
            alertLabel.text = last
            alertLabel.isHidden = false
        } else {
            alertLabel.text = ""
            alertLabel.isHidden = true
        }
    }

    private func showLevel(_ level: Float) {
        let fraction = CGFloat(max(0, min(1, Double(level) * 4)))
        meterWidth?.constant = meterBack.bounds.width * fraction
        if Engine.shared.state == .listeningThem { meterFill.backgroundColor = .ykAmber }
        else { meterFill.backgroundColor = .ykAccent }
    }

    // MARK: 操作

    /// 按下就开始听；按住超过 0.4 秒松手就结束（按住说话），轻点则一直听，再点一下结束
    @objc private func buttonDown(_ sender: UIButton) {
        let id = ObjectIdentifier(sender)
        let started = Engine.shared.state == .idle
        pressStart[id] = Date().timeIntervalSince1970
        pressStartedTurn[id] = started
        if started {
            Engine.shared.keyPressed(sender === meButton ? .me : .them)
        }
    }

    @objc private func buttonUp(_ sender: UIButton) {
        let id = ObjectIdentifier(sender)
        guard let start = pressStart.removeValue(forKey: id) else { return }
        let startedHere = pressStartedTurn.removeValue(forKey: id) ?? false
        let held = Date().timeIntervalSince1970 - start
        // 只有正在听的那个按钮才算“说完了”，别在听我说的时候被对方说按钮误停
        let active = (sender === meButton && Engine.shared.state == .listeningMe)
            || (sender === themButton && Engine.shared.state == .listeningThem)
        guard active else { return }
        // 按住超过 0.4 秒 = 按住说话，松手结束；
        // 轻点 = 再点一下结束（但“开始听”的第一下松手不算，否则一点就停）
        if held >= 0.4 || !startedHere {
            Engine.shared.endTurnNow()
        }
    }

    /// 只把上半区（我说的翻译）转半圈给对方看；下半区永远正着给我看。按钮本身不转
    @objc private func flipCard() {
        flipped.toggle()
        UIView.animate(withDuration: 0.3) {
            self.mePane.transform = self.flipped ? CGAffineTransform(rotationAngle: .pi) : .identity
        }
        flipButton.setTitle(flipped ? "翻回来" : "翻转", for: .normal)
        // 翻过去时隐藏中文原文（那是给我看的），翻回来再显示
        renderPanes()
        // 翻到哪一面都先回到最新一条，别让同事看到停在很早的历史
        mePane.scrollToTop(animated: false)
    }

    /// 整页倒屏：和上面的“翻转”无关，互不覆盖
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

    /// 退出/开启：退出就是关掉后台保活，手机不再发热
    @objc private func togglePower() {
        if Engine.shared.isDormant {
            Engine.shared.wake()
        } else {
            Engine.shared.sleep()
        }
        render()
    }

    @objc private func openHistory() {
        navigationController?.pushViewController(HistoryController(), animated: true)
    }

    /// 进自动模式：手动先让出麦克风和音频会话，自动页回来时再恢复
    @objc private func openAuto() {
        let wasRunning = !Engine.shared.isDormant
        if wasRunning { Engine.shared.sleep() }
        suspendedForAuto = wasRunning
        navigationController?.pushViewController(AutoController(), animated: false)
    }

    @objc private func openSettings() {
        navigationController?.pushViewController(SettingsHomeController(), animated: true)
    }
}

// MARK: - 操作说明

/// 把各项操作按“开始/耳机/提示音/屏幕/设置”分开写清楚，别堆成一坨
final class HelpController: UIViewController {
    override func viewDidLoad() {
        super.viewDidLoad()
        title = "操作说明"
        view.backgroundColor = .ykBg
        let stack = makeForm(in: view)
        stack.spacing = 20
        stack.addArrangedSubview(makeLabel("手机放在口袋里也能用。下面按“开始、耳机、提示音、屏幕、设置”分开写。", size: 14, color: .ykMuted))

        stack.addArrangedSubview(section("怎么开始、怎么结束", """
        · 轻点“我说”或“对方说”开始听；说完再点同一个按钮（这时写着“说完了”）就结束。
        · 也可以按住按钮说话，松手就结束（对讲机式）。
        · 手机放口袋、锁屏也能按键，前提是右上角显示“退出”（表示已开启），不是“未开启”。
        · 锁屏黑屏时：双击（我说）可直接触发；三击（对方说）第一下会先点亮屏幕，再按一下才会触发（iOS 对黑屏下“上一曲”键的处理）。
        · 正在听的时候按另一个按钮不会打断这一句。
        """))

        stack.addArrangedSubview(section("耳机 / 遥控器", """
        · 双击耳机 = 我说；再双击 = 结束这一句。
        · 三击耳机 = 对方说；说完双击 = 结束。
        · 双击/三击各管哪一侧，在 设置 → 耳机手势 里改；换了耳机就在那里“手势校准”。
        · 单击和双击如果发同一个命令，会按双击处理。
        · 朗读中按任意键 = 停止朗读。
        · 戒指/多键遥控到货后，每个键各管一侧，不再靠双击/三击。
        """))

        stack.addArrangedSubview(section("提示音", """
        · 高音一声 = 开始听我说
        · 低音两声 = 开始听对方说
        · 很轻一声 = 说完了，去识别
        · 低而长 = 出错或没听清
        · 轻响一下 = 这一句取消了
        """))

        stack.addArrangedSubview(section("识别微调（设置 → 识别微调）", """
        · 在线手动（远程）：提示音后静音尾巴（默认 10 毫秒）、开头补静音（350）、结尾补静音（1350）、静音切段阈值（1200）、收尾等待（150）、按键结束等待（350）；单位毫秒，直接输入数字，保存后下一句生效。
        · 离线自动（本机 VAD）：句尾静音判定（默认 900 毫秒）、说话门槛（默认 0.012）、句尾保留静音（默认 500 毫秒）。
        · 在线和离线参数互不影响；默认值就是原来的行为，改坏了可在页面底部点“恢复识别微调默认值”。
        """))

        stack.addArrangedSubview(section("屏幕上的按钮", """
        · 上半区是我说的话（翻给对方看），下半区是对方说的话（给我看）。
        · 每半区各自上下滑动看历史，没有滚动条；最新一条在最上面，新消息来了自动回到顶部。旧消息也保留另一种译文和原文。
        · 两个半区各滚各的，互不影响。
        · 每块右上角一个圆按钮：▶ 重播这一栏最新一条；播放时变成 ■，点 ■ 停止。
        · “翻转”：只把上半区转 180° 给对面看，下半区不动；翻过去后同事在那一栏向上滑看历史，翻回来时回到顶部。
        · “倒屏”：把整个页面（状态栏、两栏卡片、按钮、底部胶囊、弹窗、软键盘）整体旋转 180°，手机倒过来拿/放时你这边看仍是正的，手机底部麦克风正好朝向对方；再点“回正屏”恢复。它和“翻转”互不影响，自动模式页也有。
        · 字号和文字颜色在 设置 → 显示 里调，带实时预览。
        · 右上角“退出”：关掉后台保活省电，耳机键回到系统音乐；要用时点“开启”。
        """))

        stack.addArrangedSubview(section("翻译模式（设置首页）", """
        · 每句手动：每次都要你按了才开始听（默认）。
        · 自动接话：我说完并朗读完，自动接着听对方。
        """))

        stack.addArrangedSubview(section("自动模式（安静环境）", """
        · 主页顶部“自动”进入自动页；自动页顶部“手动”回来。
        · 一直听，按语言走：中文→设置里选的马来语或英语（只一个）；英文/马来文→中文。
        · 只有一个翻译面板；最新一条在最上面，上滑看历史；▶ 重播最新一条；“翻转”给对面看。
        · 放音时停麦；两个人同时说会漏。
        · 路线在 设置 → 自动模式 里改，默认马来语；自动模式不影响手动模式。
        """))

        stack.addArrangedSubview(section("离线模式（设置 → 翻译引擎）", """
        · 设置首页“翻译引擎”可切“远端在线 / 本机离线”；离线时完全用手机识别、翻译、朗读，不连后端。
        · 第一次用切离线前，先到 设置 → 离线模型 点“准备 Whisper + ML Kit 基础模型（需联网）”，等 Whisper 和翻译模型都准备好；之后断网也能用。
        · 离线模型页可在 ML Kit / NLLB 600M / NLLB 1.3B / Qwen2.5 1.5B / Qwen2.5 3B 中手动切换；NLLB/Qwen 模型放到 Application Support/OfflineModels/translation/ 对应子目录即可。
        · 离线中文识别内置 Sherpa-ONNX zh-14M：“我说”中文直接用它；“对方说”用 Tiny Malaysian STT 识别马来语/英语/中文/泰米尔语及混说，再按文字自动判断语种（中文会再用 zh-14M 精修）；Whisper 只在 Tiny 模型异常时兜底。
        · NLLB 需要 8GB 及以上内存，6GB 机型会提示内存不足、不会闪退；6GB 机型离线翻译建议用 Qwen2.5 1.5B/3B 或 ML Kit。
        · 离线术语库：本机离线术语（设置 → 本机离线术语 / 离线模型页）可离线直接增删“翻译固定译法、识别纠错、热词”，手动/自动离线都会生效；云端术语仍可在离线模型页点“同步云端术语库到本机”缓存。
        · 离线自动模式：设置 → 自动模式 可调“句尾静音多久算说完”（数字输入毫秒，默认 900 毫秒，范围 300~3000）、开关自动朗读、预热离线模型；离线模型页可开关实时降噪（RNNoise，需要 48k 内置麦）和释放模型内存。
        · 离线系统音色在 设置 → 朗读 → “离线模式系统音色”里换成手机里装好的中文/英语/马来语语音。
        · 马来语系统自带标准版 Amira 比较机械；到 iPhone 设置 → 辅助功能 → 朗读内容 → 声音 → 马来语 → Amira 下载“增强”版（约 91MB），App 里会自动多出 Amira（增强）可选。
        · 离线时主页面状态旁会显示“离线”；识别会自动判断中文/英语/马来语，不再固定；外放增强不参与离线朗读。
        """))

        stack.addArrangedSubview(section("声音设备（设置 → 声音设备）", """
        · 录入：手机麦、Lightning 无线麦、蓝牙耳机麦，点哪个用哪个。
        · 播放：自动（耳机/蓝牙音箱）或手机扬声器。
        · 外放太小：把“系统音量”拉到 100%，打开“外放增强”；还听不清就接蓝牙音箱。
        · 注意：选蓝牙耳机麦，耳机上的按键可能不能用；要按键就换回手机麦或 Lightning 麦。
        """))

        stack.addArrangedSubview(section("音色（设置 → 朗读）", """
        · 中文、英语、马来语的音色从后端读取，点一下切换，按“试听”听效果。
        """))

        stack.addArrangedSubview(section("省电与后台", """
        · 开启时麦克风保持待命（顶部橙色点常亮），所以锁屏、装在口袋里按键也能直接触发；耗电会高一些。
        · 长时间不用就点右上角“退出”，麦克风和后台保活都关掉，耳机键回到系统音乐；下次用点“开启”。
        """))
    }

    private func section(_ title: String, _ body: String) -> UIView {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 5
        let label = UILabel()
        label.numberOfLines = 0
        label.attributedText = NSAttributedString(string: body, attributes: [
            .font: UIFont.systemFont(ofSize: 14),
            .foregroundColor: UIColor.ykFg,
            .paragraphStyle: paragraph,
        ])
        let stack = UIStackView(arrangedSubviews: [makeLabel(title, size: 16, color: .ykAccent, weight: .semibold), label])
        stack.axis = .vertical
        stack.spacing = 6
        return stack
    }
}

// MARK: - 对话记录

/// 用系统表格展示，稳当；原来自己拼的滚动布局不再用了
final class HistoryController: UITableViewController {
    override func viewDidLoad() {
        super.viewDidLoad()
        title = "对话记录"
        view.backgroundColor = .ykBg
        tableView.backgroundColor = .ykBg
        tableView.separatorColor = UIColor(white: 1, alpha: 0.08)
        tableView.rowHeight = UITableView.automaticDimension
        tableView.estimatedRowHeight = 76
        tableView.register(HistoryCell.self, forCellReuseIdentifier: "cell")
        navigationItem.rightBarButtonItem = UIBarButtonItem(title: "清空", style: .plain, target: self, action: #selector(clearAll))
    }

    /// 系统分区标题，不自己摆 frame，避免文字被裁掉
    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        "存 = 存术语，纠 = 改错译"
    }

    private var rows: [Engine.Turn] {
        Engine.shared.turns.reversed()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        tableView.reloadData()
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        rows.count
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "cell", for: indexPath)
        if let history = cell as? HistoryCell {
            history.configure(rows[indexPath.row])
            history.onSaveTerm = { [weak self] turn, markingWrong in
                guard let self = self else { return }
                presentSaveTerm(turn, host: self, markingWrong: markingWrong)
            }
        }
        return cell
    }

    @objc private func clearAll() {
        Engine.shared.clearHistory()
        tableView.reloadData()
    }
}

final class HistoryCell: UITableViewCell {
    private let tagLabel = makeLabel("", size: 12, color: .ykMuted)
    private let mainLabel = makeLabel("", size: 17, color: .ykFg)
    private let subLabel = makeLabel("", size: 13, color: .ykMuted)
    private let termButton = makeMiniTermPill("存", background: .ykAccent)
    private let wrongButton = makeMiniTermPill("纠", background: .ykAmber)
    private var turn: Engine.Turn?
    var onSaveTerm: ((Engine.Turn, Bool) -> Void)?

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        backgroundColor = .clear
        selectionStyle = .none
        mainLabel.numberOfLines = 0
        subLabel.numberOfLines = 0
        termButton.setContentHuggingPriority(.required, for: .horizontal)
        termButton.addTarget(self, action: #selector(termTapped), for: .touchUpInside)
        termButton.accessibilityLabel = "存为术语"
        wrongButton.setContentHuggingPriority(.required, for: .horizontal)
        wrongButton.addTarget(self, action: #selector(wrongTapped), for: .touchUpInside)
        wrongButton.accessibilityLabel = "修正这条错译"
        let stack = UIStackView(arrangedSubviews: [tagLabel, mainLabel, subLabel])
        stack.axis = .vertical
        stack.spacing = 4
        let row = UIStackView(arrangedSubviews: [stack, termButton, wrongButton])
        row.axis = .horizontal
        row.alignment = .top
        row.spacing = 8
        row.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(row)
        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 10),
            row.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -10),
            row.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 20),
            row.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -20),
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("not used")
    }

    @objc private func termTapped() {
        guard let turn = turn else { return }
        onSaveTerm?(turn, false)
    }

    @objc private func wrongTapped() {
        guard let turn = turn else { return }
        onSaveTerm?(turn, true)
    }

    func configure(_ turn: Engine.Turn) {
        self.turn = turn
        let mine = turn.who == .me
        let hasText = !turn.text.isEmpty
        termButton.isEnabled = hasText
        wrongButton.isEnabled = hasText
        termButton.alpha = hasText ? 1 : 0.35
        wrongButton.alpha = hasText ? 1 : 0.35
        tagLabel.text = (mine ? "我 · " : "对方 · ") + Engine.langName(turn.source.isEmpty ? "zh" : turn.source)
        if turn.text.isEmpty {
            mainLabel.text = "正在听…"
            mainLabel.textColor = .ykMuted
            subLabel.text = ""
        } else if mine {
            mainLabel.text = turn.text
            mainLabel.textColor = .ykFg
            var parts: [String] = []
            if let en = turn.translations["en"] { parts.append("英语  " + en) }
            if let ms = turn.translations["ms"] { parts.append("马来语  " + ms) }
            subLabel.text = parts.joined(separator: "\n")
        } else {
            mainLabel.text = turn.translations["zh"] ?? turn.text
            mainLabel.textColor = .ykFg
            subLabel.text = "原文  " + turn.text
        }
    }
}

// MARK: - 设置首页

final class SettingsHomeController: UIViewController {
    override func viewDidLoad() {
        super.viewDidLoad()
        title = "设置"
        view.backgroundColor = .ykBg
        let stack = makeForm(in: view)
        stack.spacing = 12

        func header(_ text: String) -> UILabel {
            makeLabel(text, size: 13, color: .ykMuted, weight: .medium)
        }
        func separator() -> UIView {
            let line = UIView()
            line.backgroundColor = UIColor(white: 1, alpha: 0.10)
            line.heightAnchor.constraint(equalToConstant: 1).isActive = true
            return line
        }
        func card(_ content: UIView) -> UIView {
            let box = UIView()
            box.backgroundColor = .ykCard
            box.layer.cornerRadius = 14
            box.clipsToBounds = true
            content.translatesAutoresizingMaskIntoConstraints = false
            box.addSubview(content)
            NSLayoutConstraint.activate([
                content.topAnchor.constraint(equalTo: box.topAnchor, constant: 14),
                content.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -14),
                content.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 14),
                content.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -14),
            ])
            return box
        }

        stack.addArrangedSubview(makeLabel("手机平时放口袋里，这里的东西设一次就行。", size: 14, color: .ykMuted))

        stack.addArrangedSubview(header("翻译"))

        // 翻译模式：每句手动，还是我方读完自动接对方
        let modeControl = UISegmentedControl(items: ["每句手动", "自动接话"])
        modeControl.selectedSegmentIndex = Settings.shared.model.autoFollow ? 1 : 0
        // 系统控件在浅色模式下是黑字，压在深色底上几乎看不见；这里显式定死两种状态的字色
        modeControl.selectedSegmentTintColor = .ykAccent
        modeControl.setTitleTextAttributes([.foregroundColor: UIColor.ykFg], for: .normal)
        modeControl.setTitleTextAttributes([.foregroundColor: UIColor.ykBg], for: .selected)
        modeControl.addAction(UIAction { _ in
            Settings.shared.model.autoFollow = modeControl.selectedSegmentIndex == 1
            Settings.shared.save()
        }, for: .valueChanged)

        let translateContent = UIStackView(arrangedSubviews: [
            makeRow("翻译模式", modeControl),
            makeLabel("每句手动：只有你按了“我说/对方说”或耳机键才开始听；自动接话：我方读完自动听对方。", size: 13, color: .ykMuted),
        ])
        translateContent.axis = .vertical
        translateContent.spacing = 10
        stack.addArrangedSubview(card(translateContent))

        // 翻译引擎：远端在线 / 本机离线
        let engineControl = UISegmentedControl(items: ["远端在线", "本机离线"])
        engineControl.selectedSegmentIndex = Settings.shared.model.offlineMode ? 1 : 0
        engineControl.selectedSegmentTintColor = .ykAccent
        engineControl.setTitleTextAttributes([.foregroundColor: UIColor.ykFg], for: .normal)
        engineControl.setTitleTextAttributes([.foregroundColor: UIColor.ykBg], for: .selected)
        engineControl.addAction(UIAction { _ in
            Settings.shared.model.offlineMode = engineControl.selectedSegmentIndex == 1
            Settings.shared.save()
            Engine.shared.note("翻译引擎：\(Settings.shared.model.offlineMode ? "本机离线" : "远端在线")")
            if !Settings.shared.model.offlineMode {
                OfflineTranslationService.shared.unloadAll()
            } else {
                OfflineASR.shared.prewarm()
                OfflineTranslationService.shared.prewarm()
            }
            Engine.shared.applySession()
            AutoEngine.shared.modeDidChange()
        }, for: .valueChanged)
        let engineContent = UIStackView(arrangedSubviews: [
            makeRow("翻译引擎", engineControl),
            makeLabel("本机离线：识别、翻译、朗读全在手机里完成，不连后端；首次使用前先到下面「离线模型」把模型下载好。远端在线：保持原来的服务器翻译。", size: 13, color: .ykMuted),
        ])
        engineContent.axis = .vertical
        engineContent.spacing = 10
        stack.addArrangedSubview(card(engineContent))

        stack.addArrangedSubview(makeNavRow("离线模型", "下载/检查本机离线用的 Whisper 和翻译模型") { [weak self] in
            self?.navigationController?.pushViewController(OfflineSettingsController(), animated: true)
        })
        stack.addArrangedSubview(makeNavRow("自动模式", "安静环境用；设置中文播报成马来语还是英语") { [weak self] in
            self?.navigationController?.pushViewController(AutoSettingsController(), animated: true)
        })
        stack.addArrangedSubview(makeNavRow("术语库", "术语纠错 + 翻译术语，手机直接加") { [weak self] in
            self?.navigationController?.pushViewController(TermsController(), animated: true)
        })
        stack.addArrangedSubview(makeNavRow("本机离线术语", "离线手动/自动可用；直接增删固定译法与识别纠错") { [weak self] in
            self?.navigationController?.pushViewController(LocalTermsController(), animated: true)
        })

        stack.addArrangedSubview(header("声音"))
        stack.addArrangedSubview(makeNavRow("声音设备", "用哪个麦录入，从哪放声音、调外放音量") { [weak self] in
            self?.navigationController?.pushViewController(MicController(), animated: true)
        })
        stack.addArrangedSubview(makeNavRow("耳机手势", "双击/三击分别管我说还是对方说") { [weak self] in
            Engine.shared.note("点击耳机手势")
            // 等这一下触摸处理完再推，且不开动画，避免标题出来了、页面卡在转场里
            DispatchQueue.main.async {
                let vc = GestureController()
                self?.navigationController?.pushViewController(vc, animated: false)
            }
        })
        stack.addArrangedSubview(makeNavRow("朗读", "播报语言（马来语/英语）、语速、音色、试听") { [weak self] in
            self?.navigationController?.pushViewController(SpeechController(), animated: true)
        })
        stack.addArrangedSubview(makeNavRow("识别微调", "提示音静音尾巴、补静音、断句静音、离线 VAD 参数，手机直接改数字") { [weak self] in
            self?.navigationController?.pushViewController(TuningController(), animated: true)
        })

        stack.addArrangedSubview(header("界面"))
        stack.addArrangedSubview(makeNavRow("显示", "字号、文字颜色，带实时预览") { [weak self] in
            self?.navigationController?.pushViewController(DisplayController(), animated: true)
        })

        stack.addArrangedSubview(header("连接"))
        stack.addArrangedSubview(makeNavRow("连接", "后端地址和 Key") { [weak self] in
            self?.navigationController?.pushViewController(ConnectionController(firstRun: false), animated: true)
        })

        stack.addArrangedSubview(header("其他"))
        stack.addArrangedSubview(makeNavRow("诊断", "日志和设备信息") { [weak self] in
            self?.navigationController?.pushViewController(DiagnosticsController(), animated: true)
        })
        stack.addArrangedSubview(makeNavRow("关于译口袋", "版本、系统介绍和版权") { [weak self] in
            self?.navigationController?.pushViewController(AboutController(), animated: true)
        })

        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"
        let footer = makeLabel("译口袋 \(version)（\(build)）", size: 12, color: .ykMuted)
        footer.textAlignment = .center
        stack.addArrangedSubview(footer)
    }
}

// MARK: - 离线模型设置

final class OfflineSettingsController: UIViewController {
    private let whisperLabel = makeLabel("", size: 14, color: .ykFg)
    private let translateLabel = makeLabel("", size: 14, color: .ykFg)
    private let statusLabel = makeLabel("", size: 13, color: .ykMuted)
    private let modelStack = UIStackView()
    private let modelHint = makeLabel("", size: 12, color: .ykMuted)
    private let termsLabel = makeLabel("", size: 13, color: .ykFg)
    private let localTermsButton = makeButton("管理本机离线术语（纠错 / 固定译法 / 热词）", size: 15, weight: .medium,
                                              radius: 12, height: 42)
    private let syncTermsButton = makeButton("同步云端术语库到本机（需联网）", size: 15, weight: .medium,
                                             radius: 12, height: 42)
    private let denoiseSwitch = UISwitch()
    private let releaseButton = makeButton("释放已加载的模型内存", size: 15, weight: .medium,
                                           radius: 12, height: 42)
    private let prepareButton = makeButton("准备 Whisper + ML Kit 基础模型（需联网）", size: 17, weight: .semibold,
                                           color: .ykBg, background: .ykAccent, radius: 14, height: 50)

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "离线模型"
        view.backgroundColor = .ykBg
        let stack = makeForm(in: view)
        stack.addArrangedSubview(makeLabel("本机离线识别已内置 Tiny Malaysian（马来/英语/中文/泰米尔/混说）和中文 zh-14M；“我说”中文走 zh-14M，“对方说”走 Tiny Malaysian。翻译模型可手动选择：ML Kit（首次联网下载）或本机 Qwen2.5 模型；Whisper 只在内置模型异常时兜底。", size: 14, color: .ykMuted))

        stack.addArrangedSubview(makeLabel("离线翻译模型（可手动选择测试）", size: 15, color: .ykFg, weight: .semibold))
        modelStack.axis = .vertical
        modelStack.spacing = 8
        stack.addArrangedSubview(modelStack)
        modelHint.numberOfLines = 0
        stack.addArrangedSubview(modelHint)

        whisperLabel.numberOfLines = 0
        translateLabel.numberOfLines = 0
        statusLabel.numberOfLines = 0
        stack.addArrangedSubview(whisperLabel)
        stack.addArrangedSubview(translateLabel)
        prepareButton.addTarget(self, action: #selector(prepareTapped), for: .touchUpInside)
        stack.addArrangedSubview(prepareButton)
        stack.addArrangedSubview(statusLabel)
        stack.addArrangedSubview(makeLabel("提示：本机翻译模型放到 Application Support/OfflineModels/translation/ 对应子目录；NLLB 需要 8GB 以上内存，6GB 机型已停用。", size: 13, color: .ykMuted))

        stack.addArrangedSubview(makeLabel("本机术语库（离线识别纠错 / 固定译法 / 热词）", size: 15, color: .ykFg, weight: .semibold))
        termsLabel.numberOfLines = 0
        stack.addArrangedSubview(termsLabel)
        localTermsButton.addTarget(self, action: #selector(localTermsTapped), for: .touchUpInside)
        stack.addArrangedSubview(localTermsButton)
        syncTermsButton.addTarget(self, action: #selector(syncTermsTapped), for: .touchUpInside)
        stack.addArrangedSubview(syncTermsButton)

        stack.addArrangedSubview(makeLabel("离线设置", size: 15, color: .ykFg, weight: .semibold))
        stack.addArrangedSubview(makeNavRow("自动模式设置", "断句静音时长、自动朗读、预热离线模型") { [weak self] in
            self?.navigationController?.pushViewController(AutoSettingsController(), animated: true)
        })
        denoiseSwitch.addAction(UIAction { [weak self] _ in
            Settings.shared.model.denoiseMode = self?.denoiseSwitch.isOn == true ? "rnnoise" : "off"
            Settings.shared.save()
            Capture.shared.applyDenoiseSetting()
            Engine.shared.note(self?.denoiseSwitch.isOn == true ? "实时降噪：RNNoise 开" : "实时降噪：关")
            self?.refresh()
        }, for: .valueChanged)
        stack.addArrangedSubview(makeRow("实时降噪（RNNoise，离线也可用）", denoiseSwitch))
        stack.addArrangedSubview(makeLabel("RNNoise 对内置麦克风（48k 输入）生效；蓝牙 HFP 16k 麦不可用。当前状态看主页底部或设置→声音设备。", size: 13, color: .ykMuted))
        releaseButton.addTarget(self, action: #selector(releaseModelsTapped), for: .touchUpInside)
        stack.addArrangedSubview(releaseButton)
        refresh()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        refresh()
    }

    private func refresh() {
        let status = OfflineModelManager.statusText()
        let selected = OfflineTranslationService.shared.selectedModel
        let tinyOK = OfflinePaths.tinyMalaysianFolder() != nil
        let zhOK = OfflinePaths.sherpaZhFolder() != nil
        whisperLabel.text = "离线识别：Tiny Malaysian \(tinyOK ? "内置就绪" : "缺失") · 中文 zh-14M \(zhOK ? "内置就绪" : "缺失") · Whisper 兜底：\(status.whisper)"
        if selected == .mlkit {
            translateLabel.text = "ML Kit 翻译模型：" + status.translate
        } else {
            let installed = OfflinePaths.translationModelInstalled(selected) ? "已安装" : "未找到模型文件"
            var text = "当前翻译模型：\(selected.title)（\(installed)）"
            if let warning = selected.memoryWarning {
                text += "\n\(warning)"
            }
            translateLabel.text = text
        }
        buildModelRows()
        let installed = OfflinePaths.translationModelInstalled(selected) ? "已安装" : "未找到模型文件"
        var hint = "当前：\(selected.title)（\(installed)）\n\(selected.detail)\n路径：\(OfflinePaths.translationLocationDescription(selected))"
        if let warning = selected.memoryWarning {
            hint += "\n\(warning)"
        }
        modelHint.text = hint
        // 内置识别模型 + ML Kit 基础模型都已就绪时，不再常驻“准备模型”按钮
        let basicsReady = (tinyOK && zhOK || OfflinePaths.whisperModelPresent) && OfflinePaths.translationModelInstalled(.mlkit)
        prepareButton.isHidden = basicsReady
        denoiseSwitch.isOn = Settings.shared.model.denoiseMode == "rnnoise"
        let term = OfflineTerms.shared.summary()
        let local = LocalTermsStore.shared.summary()
        let cachePart = term.synced
            ? "云端缓存：纠错 \(term.terms - local.terms) / 翻译术语 \(term.context - local.context) / 热词 \(term.hotwords - local.hotwords)"
            : "云端缓存：还没有同步过（联网后点下面同步一次）"
        termsLabel.text = "总计：纠错 \(term.terms) 条 / 翻译术语 \(term.context) 条 / 热词 \(term.hotwords) 条\n本机术语：纠错 \(local.terms) / 固定译法 \(local.context) / 热词 \(local.hotwords)（离线可直接新增）\n\(cachePart)"
    }

    private func buildModelRows() {
        modelStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let selected = OfflineTranslationService.shared.selectedModel
        for model in OfflineTranslationModel.allCases {
            let installed = OfflinePaths.translationModelInstalled(model)
            let mark = model == selected ? "✓ " : ""
            let state: String
            if !installed {
                state = "未安装"
            } else if !model.isRunnableOnThisDevice {
                state = "已安装 · 本机内存不足"
            } else {
                state = "已安装"
            }
            let button = makeButton("\(mark)\(model.title)  ·  \(state)", size: 14, weight: .semibold,
                                    color: model == selected ? .ykBg : .ykFg,
                                    background: model == selected ? .ykAccent : .ykCard,
                                    radius: 10, height: 42)
            button.contentHorizontalAlignment = .left
            button.contentEdgeInsets = UIEdgeInsets(top: 0, left: 12, bottom: 0, right: 12)
            button.addAction(UIAction { [weak self] _ in self?.selectModel(model) }, for: .touchUpInside)
            modelStack.addArrangedSubview(button)
        }
    }

    private func selectModel(_ model: OfflineTranslationModel) {
        Settings.shared.model.offlineTranslationModel = model.rawValue
        Settings.shared.save()
        OfflineTranslationService.shared.modelChanged()
        if !OfflinePaths.translationModelInstalled(model) {
            statusLabel.text = "已选 \(model.title)，但还没找到模型文件"
        } else if let warning = model.memoryWarning {
            statusLabel.text = "已选 \(model.title)，但\(warning)"
        } else {
            statusLabel.text = "已切换到 \(model.title)"
        }
        refresh()
    }

    @objc private func syncTermsTapped() {
        syncTermsButton.isEnabled = false
        statusLabel.text = "正在同步术语库…"
        TermsStore.shared.load { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.syncTermsButton.isEnabled = true
                switch result {
                case .failure(let error):
                    self.statusLabel.text = "同步术语库失败：\(error.localizedDescription)"
                case .success:
                    self.statusLabel.text = "术语库已缓存到本机，离线时也会生效"
                }
                self.refresh()
            }
        }
    }

    @objc private func localTermsTapped() {
        navigationController?.pushViewController(LocalTermsController(), animated: true)
    }

    @objc private func releaseModelsTapped() {
        releaseButton.isEnabled = false
        statusLabel.text = "正在释放已加载模型…"
        OfflineASR.shared.releaseModels {
            OfflineTranslationService.shared.unloadAll()
            DispatchQueue.main.async { [weak self] in
                self?.releaseButton.isEnabled = true
                self?.statusLabel.text = "已释放模型内存；下次开始使用时会自动重新加载"
                self?.refresh()
            }
        }
    }

    @objc private func prepareTapped() {
        view.endEditing(true)
        prepareButton.isEnabled = false
        prepareButton.alpha = 0.5
        statusLabel.text = "正在准备离线模型…"
        OfflineModelManager.prepareAll(progress: { [weak self] text in
            DispatchQueue.main.async { self?.statusLabel.text = text }
        }, completion: { [weak self] error in
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.prepareButton.isEnabled = true
                self.prepareButton.alpha = 1
                if let error = error {
                    self.statusLabel.text = "准备失败：\(error.localizedDescription)"
                } else {
                    self.statusLabel.text = "离线模型已准备好，可以切到「本机离线」并断网使用。"
                }
                self.refresh()
            }
        })
    }
}

// MARK: - 术语库

/// 存术语结果用弹窗明确告诉用户，不再只写日志
func showTermResult(_ message: String, host: UIViewController, title: String = "存术语") {
    let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
    alert.addAction(UIAlertAction(title: "好", style: .default))
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
        host.present(alert, animated: true)
    }
}

/// 从对话里存翻译术语：原文可改，译文留空就不存那条
func presentSaveTerm(_ turn: Engine.Turn, host: UIViewController, markingWrong: Bool = false) {
    let source = turn.text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !source.isEmpty else { return }
    let mine = turn.who == .me
    let alert = UIAlertController(title: markingWrong ? "修正这条错译并存入术语库" : "存为翻译术语",
                                  message: "原文可改；译文留空就不存那条。保存后识别热词需后端同步重启才生效。",
                                  preferredStyle: .alert)
    alert.addTextField { $0.text = source; $0.placeholder = "原文（≤100字）" }
    if mine {
        alert.addTextField { $0.text = turn.translations["en"] ?? ""; $0.placeholder = "英文译文（留空不存）" }
        alert.addTextField { $0.text = turn.translations["ms"] ?? ""; $0.placeholder = "马来语译文（留空不存）" }
    } else {
        alert.addTextField { $0.text = turn.translations["zh"] ?? ""; $0.placeholder = "中文译文（留空不存）" }
    }
    alert.addAction(UIAlertAction(title: "取消", style: .cancel))
    alert.addAction(UIAlertAction(title: "保存", style: .default) { _ in
        guard let fields = alert.textFields, fields.count >= 2 else { return }
        let src = fields[0].text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !src.isEmpty else {
            showTermResult("原文为空，请先填写再保存。", host: host, title: "没有原文")
            return
        }
        var pairs: [(target: String, lang: String)] = []
        if mine, fields.count >= 3 {
            if let en = fields[1].text?.trimmingCharacters(in: .whitespacesAndNewlines), !en.isEmpty { pairs.append((target: en, lang: "en")) }
            if let ms = fields[2].text?.trimmingCharacters(in: .whitespacesAndNewlines), !ms.isEmpty { pairs.append((target: ms, lang: "ms")) }
        } else if !mine {
            if let zh = fields[1].text?.trimmingCharacters(in: .whitespacesAndNewlines), !zh.isEmpty { pairs.append((target: zh, lang: "zh")) }
        }
        guard !pairs.isEmpty else {
            showTermResult("译文为空，请至少填写一条译文再保存。", host: host, title: "没有译文")
            return
        }
        TermsStore.shared.depositContext(source: src, pairs: pairs) { message in
            DispatchQueue.main.async {
                showTermResult(message, host: host)
            }
        }
    })
    host.present(alert, animated: true)
}

/// 本机离线术语库：不联网也能增删改；手动离线、自动离线共用
final class LocalTermsController: UIViewController {
    private let modeControl = UISegmentedControl(items: ["翻译术语", "识别纠错", "识别热词"])
    private let listStack = UIStackView()
    private let statusLabel = makeLabel("", size: 13, color: .ykMuted)
    private var data = LocalTermsData()

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "本机离线术语"
        view.backgroundColor = .ykBg
        modeControl.selectedSegmentIndex = 0
        modeControl.addAction(UIAction { [weak self] _ in self?.rebuild() }, for: .valueChanged)
        listStack.axis = .vertical
        listStack.spacing = 8
        statusLabel.numberOfLines = 0
        let addButton = makeButton("添加一条本机术语", size: 17, weight: .medium, radius: 14, height: 48)
        addButton.addTarget(self, action: #selector(addTapped), for: .touchUpInside)
        let exportButton = makeButton("导出到剪贴板（JSON）", size: 15, weight: .medium, radius: 12, height: 42)
        exportButton.addTarget(self, action: #selector(exportTapped), for: .touchUpInside)
        let importButton = makeButton("从剪贴板导入 JSON", size: 15, weight: .medium, radius: 12, height: 42)
        importButton.addTarget(self, action: #selector(importTapped), for: .touchUpInside)
        let stack = makeForm(in: view)
        stack.addArrangedSubview(makeLabel("本机术语保存在手机里，不联网也能直接增删；手动离线和自动离线都会生效。翻译术语会在翻译前保护并强制还原成固定译法（例如 被覆剂 → 英语 coating agent / 马来语固定写法）；识别纠错用于听错写法；热词先保存，用于 Whisper 兜底和中文提示。", size: 13, color: .ykMuted))
        stack.addArrangedSubview(modeControl)
        stack.addArrangedSubview(statusLabel)
        stack.addArrangedSubview(addButton)
        stack.addArrangedSubview(listStack)
        let row = UIStackView(arrangedSubviews: [exportButton, importButton])
        row.axis = .horizontal
        row.spacing = 8
        row.distribution = .fillEqually
        stack.addArrangedSubview(row)
        reload()
    }

    private func reload() {
        data = LocalTermsStore.shared.snapshot()
        let s = LocalTermsStore.shared.summary()
        statusLabel.text = "本机术语：翻译术语 \(s.context) 条 / 识别纠错 \(s.terms) 条 / 热词 \(s.hotwords) 条（离线生效）"
        rebuild()
    }

    private func rebuild() {
        listStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let mode = modeControl.selectedSegmentIndex
        if mode == 0 {
            if data.context.isEmpty {
                listStack.addArrangedSubview(makeLabel("还没有本机翻译术语。点上面“添加一条本机术语”，例如 被覆剂 → 英语/马来语固定写法。", size: 14, color: .ykMuted))
                return
            }
            let langNames = [("zh", "中文"), ("en", "英语"), ("ms", "马来语")]
            for (index, item) in data.context.enumerated() {
                let parts = langNames.compactMap { (code, label) -> String? in
                    guard let value = item.targets[code], !value.isEmpty else { return nil }
                    return "\(label)：\(value)"
                }
                let title = item.source + " → " + parts.joined(separator: " ｜ ")
                listStack.addArrangedSubview(knowledgeRow(title) { [weak self] in
                    LocalTermsStore.shared.removeTranslation(index)
                    self?.reload()
                })
            }
        } else if mode == 1 {
            if data.terms.isEmpty {
                listStack.addArrangedSubview(makeLabel("还没有本机识别纠错。", size: 14, color: .ykMuted))
                return
            }
            for (index, item) in data.terms.enumerated() {
                listStack.addArrangedSubview(knowledgeRow("\(item.wrong) → \(item.right)") { [weak self] in
                    LocalTermsStore.shared.removeCorrection(index)
                    self?.reload()
                })
            }
        } else {
            if data.hotwords.isEmpty {
                listStack.addArrangedSubview(makeLabel("还没有本机热词。", size: 14, color: .ykMuted))
                return
            }
            for (index, word) in data.hotwords.enumerated() {
                listStack.addArrangedSubview(knowledgeRow(word) { [weak self] in
                    LocalTermsStore.shared.removeHotword(index)
                    self?.reload()
                })
            }
        }
    }

    private func knowledgeRow(_ title: String, onDelete: @escaping () -> Void) -> UIView {
        let delete = makeSmallPill("删")
        delete.setContentHuggingPriority(.required, for: .horizontal)
        delete.addAction(UIAction { _ in onDelete() }, for: .touchUpInside)
        let row = UIStackView(arrangedSubviews: [makeLabel(title, size: 15, color: .ykFg), delete])
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = 8
        return row
    }

    @objc private func addTapped() {
        let mode = modeControl.selectedSegmentIndex
        let alert = UIAlertController(title: mode == 0 ? "添加本机翻译术语" : (mode == 1 ? "添加本机识别纠错" : "添加本机热词"),
                                      message: mode == 0 ? "源词填 被覆剂；英语/马来语固定译法至少填一个（也可以填中文）"
                                              : (mode == 1 ? "识别常听错的写法 → 正确写法" : "热词用空格、逗号或换行分隔"),
                                      preferredStyle: .alert)
        if mode == 0 {
            alert.addTextField { $0.placeholder = "原文（例：被覆剂）" }
            alert.addTextField { $0.placeholder = "英语译文（例：coating agent）" }
            alert.addTextField { $0.placeholder = "马来语译文（可留空）" }
            alert.addTextField { $0.placeholder = "中文译文（可留空）" }
        } else if mode == 1 {
            alert.addTextField { $0.placeholder = "听错写法" }
            alert.addTextField { $0.placeholder = "正确写法" }
        } else {
            alert.addTextField { $0.placeholder = "热词，例：被覆剂 压铸机 披锋" }
        }
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        alert.addAction(UIAlertAction(title: "保存", style: .default) { [weak self] _ in
            guard let self = self, let fields = alert.textFields else { return }
            if mode == 0, fields.count >= 4 {
                let source = fields[0].text ?? ""
                let en = fields[1].text ?? ""
                let ms = fields[2].text ?? ""
                let zh = fields[3].text ?? ""
                if LocalTermsStore.shared.addTranslation(source: source, en: en, ms: ms, zh: zh) {
                    self.reload()
                    self.modeControl.selectedSegmentIndex = 0
                    self.rebuild()
                } else {
                    self.statusLabel.text = "原文和至少一种译文都要填"
                }
            } else if mode == 1, fields.count >= 2 {
                let wrong = fields[0].text ?? ""
                let right = fields[1].text ?? ""
                if LocalTermsStore.shared.addCorrection(wrong: wrong, right: right) {
                    self.reload()
                } else {
                    self.statusLabel.text = "听错写法和正确写法都要填"
                }
            } else if mode == 2, fields.count >= 1 {
                let raw = fields[0].text ?? ""
                let words = raw.components(separatedBy: CharacterSet.whitespacesAndNewlines
                    .union(CharacterSet(charactersIn: ",，、")))
                if LocalTermsStore.shared.addHotwords(words) > 0 {
                    self.reload()
                } else {
                    self.statusLabel.text = "没有新的热词"
                }
            }
        })
        present(alert, animated: true)
    }

    @objc private func exportTapped() {
        UIPasteboard.general.string = LocalTermsStore.shared.exportJSON()
        statusLabel.text = "本机术语 JSON 已复制到剪贴板"
    }

    @objc private func importTapped() {
        guard let text = UIPasteboard.general.string, !text.isEmpty else {
            statusLabel.text = "剪贴板里没有内容"
            return
        }
        switch LocalTermsStore.shared.importJSON(text) {
        case .success:
            reload()
            let s = LocalTermsStore.shared.summary()
            statusLabel.text = "导入完成：翻译术语 \(s.context) / 识别纠错 \(s.terms) / 热词 \(s.hotwords)"
        case .failure(let error):
            statusLabel.text = "导入失败：\(error.localizedDescription)"
        }
    }
}

/// 术语库页：术语纠错（听错→正确）+ 翻译术语（原文→固定译法）
final class TermsController: UIViewController {
    private let modeControl = UISegmentedControl(items: ["术语纠错", "翻译术语", "识别热词"])
    private let listStack = UIStackView()
    private let statusLabel = makeLabel("读取中…", size: 13, color: .ykMuted)
    private var terms: [[String: Any]] = []
    private var context: [[String: Any]] = []
    private var hotwords: [String] = []
    private var hotwordsEffective: [String] = []
    private var canEdit = false
    private var reloadWork: DispatchWorkItem?

    deinit {
        reloadWork?.cancel()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "术语库"
        view.backgroundColor = .ykBg
        modeControl.selectedSegmentIndex = 0
        modeControl.addAction(UIAction { [weak self] _ in self?.rebuild() }, for: .valueChanged)
        listStack.axis = .vertical
        listStack.spacing = 8
        let addButton = makeButton("添加一条", size: 17, weight: .medium, radius: 14, height: 48)
        addButton.addTarget(self, action: #selector(addTapped), for: .touchUpInside)
        let stack = makeForm(in: view)
        stack.addArrangedSubview(makeLabel("术语纠错 = 听错写法 → 正确写法；翻译术语 = 原文 → 固定译法；识别热词 = 让识别更偏向这些词，保存后引擎会自动重启，约 10–30 秒生效。", size: 13, color: .ykMuted))
        stack.addArrangedSubview(modeControl)
        stack.addArrangedSubview(statusLabel)
        stack.addArrangedSubview(addButton)
        stack.addArrangedSubview(listStack)
        load()
    }

    private func load() {
        statusLabel.text = "读取中…"
        TermsStore.shared.load { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self else { return }
                switch result {
                case .failure(let error):
                    self.statusLabel.text = "读取失败：\(error.localizedDescription)"
                case .success(let obj):
                    self.terms = obj["terms"] as? [[String: Any]] ?? []
                    self.context = obj["context"] as? [[String: Any]] ?? []
                    self.hotwords = obj["hotwords"] as? [String] ?? []
                    self.hotwordsEffective = obj["hotwordsEffective"] as? [String] ?? []
                    self.canEdit = obj["can_edit"] as? Bool ?? false
                    self.statusLabel.text = self.canEdit
                        ? "纠错 \(self.terms.count) / 翻译术语 \(self.context.count) / 热词 \(self.hotwords.count)（生效 \(self.hotwordsEffective.count)）"
                        : "只读：这个 Key 没有术语库编辑权限"
                    self.rebuild()
                }
            }
        }
    }

    private func rebuild() {
        listStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let mode = modeControl.selectedSegmentIndex
        if mode == 0 {
            if terms.isEmpty {
                listStack.addArrangedSubview(makeLabel("还没有条目。", size: 14, color: .ykMuted))
                return
            }
            for (index, item) in terms.enumerated() {
                let wrong = item["wrong"] as? String ?? ""
                let right = item["right"] as? String ?? ""
                listStack.addArrangedSubview(knowledgeRow("\(wrong) → \(right)") { [weak self] in
                    guard let self = self, self.canEdit, index < self.terms.count else { return }
                    self.terms.remove(at: index)
                    self.saveItems()
                })
            }
        } else if mode == 1 {
            if context.isEmpty {
                listStack.addArrangedSubview(makeLabel("还没有条目。", size: 14, color: .ykMuted))
                return
            }
            for (index, item) in context.enumerated() {
                let source = item["source"] as? String ?? ""
                let target = item["target"] as? String ?? ""
                let lang = item["targetLang"] as? String ?? ""
                let title = "\(source) → \(target)" + (lang.isEmpty ? "" : "（\(lang)）")
                listStack.addArrangedSubview(knowledgeRow(title) { [weak self] in
                    guard let self = self, self.canEdit, index < self.context.count else { return }
                    self.context.remove(at: index)
                    self.saveItems()
                })
            }
        } else {
            if hotwords.isEmpty {
                listStack.addArrangedSubview(makeLabel("还没有自己加的热词。", size: 14, color: .ykMuted))
            }
            for (index, word) in hotwords.enumerated() {
                listStack.addArrangedSubview(knowledgeRow(word) { [weak self] in
                    guard let self = self, self.canEdit, index < self.hotwords.count else { return }
                    self.hotwords.remove(at: index)
                    self.saveItems()
                })
            }
            if !hotwordsEffective.isEmpty {
                listStack.addArrangedSubview(makeLabel("已生效热词（默认词库 + 术语库 + 自己加的，共 \(hotwordsEffective.count) 条，只能在这里看）：", size: 12, color: .ykMuted))
                listStack.addArrangedSubview(makeLabel(hotwordsEffective.joined(separator: "  "), size: 12, color: .ykMuted))
            }
        }
    }

    private func knowledgeRow(_ title: String, onDelete: @escaping () -> Void) -> UIView {
        let delete = makeSmallPill("删")
        delete.setContentHuggingPriority(.required, for: .horizontal)
        delete.addAction(UIAction { _ in onDelete() }, for: .touchUpInside)
        let row = UIStackView(arrangedSubviews: [makeLabel(title, size: 15, color: .ykFg), delete])
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = 8
        return row
    }

    @objc private func addTapped() {
        guard canEdit else {
            statusLabel.text = "只读：这个 Key 没有术语库编辑权限"
            return
        }
        let mode = modeControl.selectedSegmentIndex
        let alert = UIAlertController(title: mode == 0 ? "加一条术语纠错" : (mode == 1 ? "加一条翻译术语" : "加识别热词"),
                                      message: mode == 0 ? "例：压住 → 压铸"
                                              : (mode == 1 ? "例：原文 进行测试 → 译文 Menjalankan ujian，目标语言 ms"
                                                          : "热词用空格或换行分隔，可一次多个；保存后识别引擎自动重启，约 10–30 秒生效"),
                                      preferredStyle: .alert)
        if mode == 0 {
            alert.addTextField { $0.placeholder = "错误写法" }
            alert.addTextField { $0.placeholder = "正确写法" }
        } else if mode == 1 {
            alert.addTextField { $0.placeholder = "原文" }
            alert.addTextField { $0.placeholder = "译文" }
            alert.addTextField { $0.placeholder = "目标语言 zh/en/ms（留空不限）" }
        } else {
            alert.addTextField { $0.placeholder = "热词，例：压铸机 披锋 模具师傅" }
        }
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        alert.addAction(UIAlertAction(title: "添加", style: .default) { [weak self] _ in
            guard let self = self else { return }
            guard let fields = alert.textFields else { return }
            if mode == 0, fields.count >= 2 {
                let wrong = fields[0].text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let right = fields[1].text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                guard !wrong.isEmpty, !right.isEmpty else {
                    self.statusLabel.text = "错误写法和正确写法都要填"
                    return
                }
                self.terms.append(["wrong": wrong, "right": right, "lang": "", "note": "", "enabled": true])
            } else if mode == 1, fields.count >= 3 {
                let source = fields[0].text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let target = fields[1].text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let lang = fields[2].text?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
                guard !source.isEmpty, !target.isEmpty else {
                    self.statusLabel.text = "原文和译文都要填"
                    return
                }
                let targetLang = ["zh", "en", "ms"].contains(lang) ? lang : ""
                self.context.append(["source": source, "target": target, "targetLang": targetLang, "note": "", "enabled": true])
            } else if mode == 2, fields.count >= 1 {
                let raw = fields[0].text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                guard !raw.isEmpty else { return }
                let fresh = raw.split(whereSeparator: { $0 == " " || $0 == "\n" || $0 == "\t" })
                    .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty && $0.count <= 40
                              && !self.hotwords.contains($0)
                              && !self.hotwordsEffective.contains($0) }
                guard !fresh.isEmpty else {
                    self.statusLabel.text = "这些词已经在生效列表里，未改动"
                    return
                }
                self.hotwords.append(contentsOf: fresh)
            }
            self.saveItems()
        })
        present(alert, animated: true)
    }

    private func saveItems() {
        let mode = modeControl.selectedSegmentIndex
        let category: String
        let items: Any
        let count: Int
        if mode == 0 {
            category = "terms"; items = terms; count = terms.count
        } else if mode == 1 {
            category = "context"; items = context; count = context.count
        } else {
            category = "hotwords"; items = hotwords; count = hotwords.count
        }
        TermsStore.shared.save(category: category, items: items) { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self else { return }
                switch result {
                case .failure(let error):
                    self.statusLabel.text = "保存失败：\(error.localizedDescription)"
                case .success:
                    if mode == 2 {
                        self.statusLabel.text = "已保存 \(count) 条热词；识别引擎正在重启，约 10–30 秒生效"
                        self.reloadWork?.cancel()
                        let work = DispatchWorkItem { [weak self] in self?.load() }
                        self.reloadWork = work
                        DispatchQueue.main.asyncAfter(deadline: .now() + 15, execute: work)
                    } else {
                        self.statusLabel.text = "已保存 \(count) 条；识别热词需后端同步重启后生效"
                    }
                }
            }
        }
    }
}

// MARK: - 关于

final class AboutController: UIViewController {
    private let backendInfoLabel = makeLabel("后端：LiveTranslatePro\n语音识别 / 翻译 / 朗读由公司后端提供。", size: 13, color: .ykMuted)

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "关于译口袋"
        view.backgroundColor = .ykBg
        let stack = makeForm(in: view)

        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"

        let card = UIView()
        card.backgroundColor = .ykCard
        card.layer.cornerRadius = 16
        card.clipsToBounds = true
        let name = makeLabel("译口袋", size: 28, color: .ykFg, weight: .bold)
        let english = makeLabel("LiveTranslate Pocket", size: 13, color: .ykMuted)
        let versionLabel = makeLabel("版本 \(version)（\(build)）", size: 14, color: .ykAccent)
        let intro = makeLabel("面向中文、英语、马来语的现场对话翻译工具。按键控制、一次一人，支持手动模式和安静环境下的自动模式。", size: 14, color: .ykFg)
        let manual = makeLabel("· 手动模式：按“我说 / 对方说”，一次只翻一个人；两栏各自滚动，可翻转给对方看。", size: 13, color: .ykMuted)
        let auto = makeLabel("· 自动模式：一直听，中文按设置的路线播报马来语或英语；英文、马来文播报中文；放音时停麦。", size: 13, color: .ykMuted)
        let content = UIStackView(arrangedSubviews: [name, english, versionLabel, intro, manual, auto, backendInfoLabel])
        content.axis = .vertical
        content.spacing = 10
        content.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(content)
        NSLayoutConstraint.activate([
            content.topAnchor.constraint(equalTo: card.topAnchor, constant: 18),
            content.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -18),
            content.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 18),
            content.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -18),
        ])
        stack.addArrangedSubview(card)

        let copyright = makeLabel("© 2026 译口袋（YiKouDai）。保留所有权利。\n本工具仅用于本人授权的现场翻译。", size: 12, color: .ykMuted)
        copyright.textAlignment = .center
        stack.addArrangedSubview(copyright)

        // 只读显示远端版本和当前翻译模型
        Backend.shared.serverInfo { [weak self] text in
            DispatchQueue.main.async {
                self?.backendInfoLabel.text = text + "\n语音识别 / 翻译 / 朗读由公司后端提供。"
            }
        }
    }
}

// MARK: - 显示（字号 / 字色，带预览）

/// 字号和字色从这里调，下面带实时预览
final class DisplayController: UIViewController {
    private let previewCard = UIView()
    private let previewTag = makeLabel("我 · 中文", size: 12, color: .ykMuted)
    private let previewMain = makeLabel("Kita akan makan di luar malam ini.", size: 26, color: .ykFg, weight: .semibold)
    private let previewSub = makeLabel("We're going out to eat tonight.", size: 15, color: .ykFg)
    private let previewOriginal = makeLabel("我：我们今天晚上去外面吃饭。", size: 13, color: .ykMuted)
    private let scaleLabel = makeLabel("", size: 14, color: .ykMuted)
    private var colorDots: [UIButton] = []

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "显示"
        view.backgroundColor = .ykBg
        let stack = makeForm(in: view)
        stack.addArrangedSubview(makeLabel("调字号和文字颜色，下面实时预览；调完自动保存。", size: 14, color: .ykMuted))

        previewCard.backgroundColor = .ykMine
        previewCard.layer.cornerRadius = 18
        previewCard.layer.borderWidth = 1.5
        previewCard.layer.borderColor = UIColor.ykAccent.withAlphaComponent(0.7).cgColor
        let previewStack = UIStackView(arrangedSubviews: [previewTag, previewMain, previewSub, previewOriginal])
        previewStack.axis = .vertical
        previewStack.spacing = 4
        previewStack.translatesAutoresizingMaskIntoConstraints = false
        previewCard.addSubview(previewStack)
        NSLayoutConstraint.activate([
            previewStack.topAnchor.constraint(equalTo: previewCard.topAnchor, constant: 16),
            previewStack.bottomAnchor.constraint(equalTo: previewCard.bottomAnchor, constant: -16),
            previewStack.leadingAnchor.constraint(equalTo: previewCard.leadingAnchor, constant: 16),
            previewStack.trailingAnchor.constraint(equalTo: previewCard.trailingAnchor, constant: -16),
        ])
        stack.addArrangedSubview(makeLabel("预览", size: 13, color: .ykMuted))
        stack.addArrangedSubview(previewCard)

        // 字号
        let smaller = makeButton("A-", size: 16, weight: .semibold, radius: 12, height: 36)
        smaller.addTarget(self, action: #selector(fontSmaller), for: .touchUpInside)
        let bigger = makeButton("A+", size: 16, weight: .semibold, radius: 12, height: 36)
        bigger.addTarget(self, action: #selector(fontLarger), for: .touchUpInside)
        let fontGap = UIView()
        fontGap.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let fontRow = UIStackView(arrangedSubviews: [makeLabel("字号", size: 16, color: .ykFg), fontGap, smaller, scaleLabel, bigger])
        fontRow.axis = .horizontal
        fontRow.alignment = .center
        fontRow.spacing = 10
        stack.addArrangedSubview(fontRow)

        // 文字颜色
        let colorGap = UIView()
        colorGap.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let colorRow = UIStackView(arrangedSubviews: [makeLabel("文字颜色", size: 16, color: .ykFg), colorGap])
        colorRow.axis = .horizontal
        colorRow.alignment = .center
        colorRow.spacing = 8
        for (index, hex) in UIColor.ykTextColors.enumerated() {
            let dot = UIButton(type: .custom)
            dot.backgroundColor = UIColor.ykHex(hex)
            dot.layer.cornerRadius = 12
            dot.layer.borderWidth = 2
            dot.layer.borderColor = UIColor.clear.cgColor
            dot.translatesAutoresizingMaskIntoConstraints = false
            dot.tag = index
            NSLayoutConstraint.activate([
                dot.widthAnchor.constraint(equalToConstant: 24),
                dot.heightAnchor.constraint(equalToConstant: 24),
            ])
            dot.addTarget(self, action: #selector(pickColor(_:)), for: .touchUpInside)
            colorDots.append(dot)
            colorRow.addArrangedSubview(dot)
        }
        stack.addArrangedSubview(colorRow)

        let reset = makeButton("恢复默认（字号 100%、默认字色）", size: 15, weight: .medium, radius: 12, height: 44)
        reset.addTarget(self, action: #selector(resetDisplay), for: .touchUpInside)
        stack.addArrangedSubview(reset)

        refreshPreview()
    }

    private func refreshPreview() {
        let model = Settings.shared.model
        let color = UIColor.ykHex(model.cardTextColor)
        let scale = CGFloat(model.cardFontScale)
        previewMain.font = .systemFont(ofSize: 26 * scale, weight: .semibold)
        previewSub.font = .systemFont(ofSize: 15 * scale)
        previewOriginal.font = .systemFont(ofSize: 13 * scale)
        previewMain.textColor = color
        previewSub.textColor = color.withAlphaComponent(0.9)
        previewOriginal.textColor = .ykMuted
        scaleLabel.text = String(format: "%.0f%%", scale * 100)
        for dot in colorDots {
            dot.layer.borderColor = UIColor.ykTextColors[dot.tag] == model.cardTextColor ? UIColor.ykFg.cgColor : UIColor.clear.cgColor
        }
    }

    @objc private func fontSmaller() { adjustFont(-0.15) }
    @objc private func fontLarger() { adjustFont(0.15) }

    private func adjustFont(_ delta: Double) {
        let value = Settings.shared.model.cardFontScale + delta
        Settings.shared.model.cardFontScale = max(0.7, min(2.2, value))
        Settings.shared.save()
        refreshPreview()
    }

    @objc private func pickColor(_ sender: UIButton) {
        guard UIColor.ykTextColors.indices.contains(sender.tag) else { return }
        Settings.shared.model.cardTextColor = UIColor.ykTextColors[sender.tag]
        Settings.shared.save()
        refreshPreview()
    }

    @objc private func resetDisplay() {
        Settings.shared.model.cardFontScale = 1.0
        Settings.shared.model.cardTextColor = "#EAF0FA"
        Settings.shared.save()
        refreshPreview()
    }
}

// MARK: - 耳机手势

/// 手指双击/三击各管哪一侧；带“手势校准”，让设置和耳机实际发的命令对得上
final class GestureController: UIViewController {
    private let actions = ["me", "them", "none"]
    private let doubleControl = UISegmentedControl(items: ["我说", "对方说", "不响应"])
    private let tripleControl = UISegmentedControl(items: ["我说", "对方说", "不响应"])
    private let mappingLabel = makeLabel("", size: 13, color: .ykMuted)
    private let calibrationLabel = makeLabel("", size: 13, color: .ykMuted)
    private var calibrationStep = 0
    private var pendingDoubleCommand = ""

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "耳机手势"
        view.backgroundColor = .ykBg
        Engine.shared.note("打开耳机手势页")
        let model = Settings.shared.model
        doubleControl.selectedSegmentIndex = max(0, actions.firstIndex(of: model.gestureDoubleAction) ?? 0)
        tripleControl.selectedSegmentIndex = max(0, actions.firstIndex(of: model.gestureTripleAction) ?? 1)
        for control in [doubleControl, tripleControl] {
            control.addTarget(self, action: #selector(changed), for: .valueChanged)
        }

        let stack = makeForm(in: view)
        stack.addArrangedSubview(makeLabel("只有一个耳机键时，用手指双击/三击区分“我说”和“对方说”。改完立即生效。", size: 14, color: .ykMuted))
        stack.addArrangedSubview(makeRow("双击耳机", doubleControl))
        stack.addArrangedSubview(makeRow("三击耳机", tripleControl))
        stack.addArrangedSubview(makeLabel("开始听以后，再按一个已启用的手势 = 结束这一句。\n单击和双击如果发的是同一个命令，会按双击处理。", size: 13, color: .ykMuted))

        stack.addArrangedSubview(makeLabel("手机识别", size: 13, color: .ykMuted))
        stack.addArrangedSubview(mappingLabel)

        stack.addArrangedSubview(makeLabel("手势校准", size: 13, color: .ykMuted))
        stack.addArrangedSubview(makeLabel("点“开始校准”，然后按提示双击、三击耳机；App 会记住耳机实际发的是哪个命令，设置页就按老爹的手指来。", size: 13, color: .ykMuted))
        let calibrate = makeButton("开始校准", size: 16, weight: .medium, radius: 14, height: 46)
        calibrate.addTarget(self, action: #selector(startCalibration), for: .touchUpInside)
        stack.addArrangedSubview(calibrate)
        stack.addArrangedSubview(calibrationLabel)

        let reset = makeButton("恢复默认（双击=我说，三击=对方说）", size: 15, weight: .medium, radius: 12, height: 44)
        reset.addTarget(self, action: #selector(resetDefaults), for: .touchUpInside)
        stack.addArrangedSubview(reset)

        updateMappingLabel()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        Engine.shared.note("耳机手势页显示")
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        Engine.shared.cancelGestureCalibration()
        calibrationStep = 0
    }

    @objc private func changed() {
        var model = Settings.shared.model
        model.gestureDoubleAction = actions[max(0, doubleControl.selectedSegmentIndex)]
        model.gestureTripleAction = actions[max(0, tripleControl.selectedSegmentIndex)]
        Settings.shared.model = model
        Settings.shared.save()
    }

    private func updateMappingLabel() {
        let model = Settings.shared.model
        mappingLabel.text = "双击 = \(Self.commandName(model.commandForDouble))；三击 = \(Self.commandName(model.commandForTriple))"
    }

    private static func commandName(_ id: String) -> String {
        switch id {
        case "next": return "手机收到“下一曲”"
        case "previous": return "手机收到“上一曲”"
        default: return "手机收到“播放/暂停”"
        }
    }

    @objc private func startCalibration() {
        if Engine.shared.isDormant {
            Engine.shared.wake()
        }
        calibrationStep = 0
        pendingDoubleCommand = ""
        calibrationLabel.text = "第 1 步：请双击耳机…"
        Engine.shared.startGestureCalibration { [weak self] command in
            self?.handleCalibration(command)
        }
    }

    private func handleCalibration(_ command: String) {
        if calibrationStep == 0 {
            pendingDoubleCommand = command
            calibrationStep = 1
            calibrationLabel.text = "第 1 步已识别双击 = \(Self.commandName(command))；第 2 步：请三击耳机…"
            return
        }
        Engine.shared.cancelGestureCalibration()
        let triple = command
        if pendingDoubleCommand == triple {
            calibrationLabel.text = "双击和三击发的是同一个命令（\(Self.commandName(triple))），没法区分；请只用一种手势，或换支持三击的耳机。"
            calibrationStep = 0
            return
        }
        var model = Settings.shared.model
        model.commandForDouble = pendingDoubleCommand
        model.commandForTriple = triple
        Settings.shared.model = model
        Settings.shared.save()
        calibrationStep = 0
        updateMappingLabel()
        calibrationLabel.text = "校准完成：双击 = \(Self.commandName(pendingDoubleCommand))；三击 = \(Self.commandName(triple))"
    }

    @objc private func resetDefaults() {
        var model = Settings.shared.model
        model.commandForDouble = "playPause"
        model.commandForTriple = "next"
        model.gestureDoubleAction = "me"
        model.gestureTripleAction = "them"
        Settings.shared.model = model
        Settings.shared.save()
        doubleControl.selectedSegmentIndex = 0
        tripleControl.selectedSegmentIndex = 1
        updateMappingLabel()
        calibrationLabel.text = "已恢复默认：双击=我说，三击=对方说。"
    }
}

// MARK: - 麦克风

final class MicController: UIViewController, AVRoutePickerViewDelegate {
    private let currentLabel = makeLabel("", size: 15, color: .ykFg)
    private let actualLabel = makeLabel("", size: 13, color: .ykMuted)
    private let rateLabel = makeLabel("", size: 13, color: .ykMuted)
    private let listStack = UIStackView()
    private let outputStack = UIStackView()
    private let warningLabel = makeLabel("", size: 13, color: .ykAmber)
    private let levelLabel = makeLabel("", size: 14, color: .ykMuted)
    private let routeLabel = makeLabel("", size: 13, color: .ykMuted)
    private let volumeLabel = makeLabel("", size: 14, color: .ykFg)
    private let outTestLabel = makeLabel("", size: 13, color: .ykMuted)
    private let boostSwitch = UISwitch()
    private let denoiseSwitch = UISwitch()
    private let btMicSwitch = UISwitch()
    private let upload8kSwitch = UISwitch()
    private var volumeObservation: NSKeyValueObservation?
    private var routeObserver: NSObjectProtocol?
    private var picked: AVAudioSessionPortDescription?
    private var testing = false
    private var testWork: DispatchWorkItem?
    private var peak: Float = 0
    private let channelInfoLabel = makeLabel("", size: 13, color: .ykMuted)
    private let channelStack = UIStackView()
    private let routePicker = AVRoutePickerView()

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "声音设备"
        view.backgroundColor = .ykBg
        listStack.axis = .vertical
        listStack.spacing = 10
        outputStack.axis = .vertical
        outputStack.spacing = 10
        let stack = makeForm(in: view)
        stack.addArrangedSubview(makeLabel("录入和播放分开选，点一下马上生效。", size: 14, color: .ykMuted))
        stack.addArrangedSubview(currentLabel)
        stack.addArrangedSubview(actualLabel)
        stack.addArrangedSubview(rateLabel)

        let btMicRow = UIStackView()
        btMicRow.axis = .horizontal
        btMicRow.alignment = .center
        btMicRow.spacing = 12
        btMicRow.addArrangedSubview(makeLabel("允许蓝牙耳机麦（HFP）", size: 15, color: .ykFg))
        btMicRow.addArrangedSubview(btMicSwitch)
        btMicSwitch.isOn = Settings.shared.model.allowBluetoothMic
        btMicSwitch.onTintColor = .ykAccent
        btMicSwitch.addAction(UIAction { [weak self] _ in
            guard let self = self else { return }
            Settings.shared.model.allowBluetoothMic = self.btMicSwitch.isOn
            Settings.shared.save()
            Engine.shared.audioSettingsChanged()
            Engine.shared.note(self.btMicSwitch.isOn ? "允许蓝牙耳机麦：开" : "允许蓝牙耳机麦：关")
            self.refresh()
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
                self?.refresh()
            }
        }, for: .valueChanged)
        stack.addArrangedSubview(btMicRow)
        stack.addArrangedSubview(makeLabel("打开后可选蓝牙耳机/眼镜麦（HFP 16k 通话通道，放音同走通话通道、RNNoise 停用）；关掉恢复高音质 A2DP 放音。", size: 13, color: .ykMuted))

        stack.addArrangedSubview(makeLabel("用哪个麦录入", size: 13, color: .ykMuted))
        stack.addArrangedSubview(listStack)
        channelInfoLabel.numberOfLines = 0
        stack.addArrangedSubview(channelInfoLabel)
        channelStack.axis = .vertical
        channelStack.spacing = 8
        stack.addArrangedSubview(channelStack)
        let refreshButton = makeButton("重新查找", size: 17, weight: .medium, radius: 14, height: 48)
        refreshButton.addTarget(self, action: #selector(refresh), for: .touchUpInside)
        stack.addArrangedSubview(refreshButton)
        let testButton = makeButton("试音 5 秒", size: 17, weight: .medium, radius: 14, height: 48)
        testButton.addTarget(self, action: #selector(startTest), for: .touchUpInside)
        stack.addArrangedSubview(testButton)
        stack.addArrangedSubview(levelLabel)
        stack.addArrangedSubview(warningLabel)

        stack.addArrangedSubview(makeLabel("从哪放声音", size: 13, color: .ykMuted))
        stack.addArrangedSubview(outputStack)
        stack.addArrangedSubview(makeLabel("选择输出设备（系统列表：蓝牙音箱 / 耳机 / 扬声器…）", size: 13, color: .ykMuted))
        let pickerRow = UIStackView()
        pickerRow.axis = .horizontal
        pickerRow.alignment = .center
        pickerRow.spacing = 12
        pickerRow.addArrangedSubview(makeLabel("系统输出选择", size: 15, color: .ykFg))
        routePicker.backgroundColor = .ykCard
        routePicker.layer.cornerRadius = 14
        routePicker.tintColor = .ykFg
        routePicker.activeTintColor = .ykAccent
        routePicker.prioritizesVideoDevices = false
        routePicker.delegate = self
        routePicker.translatesAutoresizingMaskIntoConstraints = false
        routePicker.widthAnchor.constraint(equalToConstant: 56).isActive = true
        routePicker.heightAnchor.constraint(equalToConstant: 48).isActive = true
        pickerRow.addArrangedSubview(routePicker)
        stack.addArrangedSubview(pickerRow)
        stack.addArrangedSubview(routeLabel)
        stack.addArrangedSubview(makeLabel("系统音量（上面这条外放通道）", size: 13, color: .ykMuted))
        let volumeHolder = UIView()
        volumeHolder.heightAnchor.constraint(equalToConstant: 36).isActive = true
        let volumeView = MPVolumeView()
        volumeView.showsRouteButton = false
        volumeView.translatesAutoresizingMaskIntoConstraints = false
        volumeHolder.addSubview(volumeView)
        NSLayoutConstraint.activate([
            volumeView.leadingAnchor.constraint(equalTo: volumeHolder.leadingAnchor),
            volumeView.trailingAnchor.constraint(equalTo: volumeHolder.trailingAnchor),
            volumeView.topAnchor.constraint(equalTo: volumeHolder.topAnchor),
            volumeView.bottomAnchor.constraint(equalTo: volumeHolder.bottomAnchor),
        ])
        stack.addArrangedSubview(volumeHolder)
        stack.addArrangedSubview(volumeLabel)

        let boostRow = UIStackView()
        boostRow.axis = .horizontal
        boostRow.alignment = .center
        boostRow.spacing = 12
        boostRow.addArrangedSubview(makeLabel("外放增强（车间用）", size: 15, color: .ykFg))
        boostRow.addArrangedSubview(boostSwitch)
        boostSwitch.isOn = Settings.shared.model.loudBoost
        boostSwitch.onTintColor = .ykAccent
        boostSwitch.addAction(UIAction { [weak self] _ in
            guard let self = self else { return }
            Settings.shared.model.loudBoost = self.boostSwitch.isOn
            Settings.shared.save()
            Engine.shared.note(self.boostSwitch.isOn ? "外放增强：开" : "外放增强：关")
        }, for: .valueChanged)
        stack.addArrangedSubview(boostRow)
        stack.addArrangedSubview(makeLabel("把朗读声拉到接近满刻度，可能有一点点失真；接蓝牙音箱时可以关。", size: 13, color: .ykMuted))

        let denoiseRow = UIStackView()
        denoiseRow.axis = .horizontal
        denoiseRow.alignment = .center
        denoiseRow.spacing = 12
        denoiseRow.addArrangedSubview(makeLabel("实时降噪（RNNoise，实验）", size: 15, color: .ykFg))
        denoiseRow.addArrangedSubview(denoiseSwitch)
        denoiseSwitch.isOn = Settings.shared.model.denoiseMode == "rnnoise"
        denoiseSwitch.onTintColor = .ykAccent
        denoiseSwitch.addAction(UIAction { [weak self] _ in
            guard let self = self else { return }
            Settings.shared.model.denoiseMode = self.denoiseSwitch.isOn ? "rnnoise" : "off"
            Settings.shared.save()
            Capture.shared.applyDenoiseSetting()
            Engine.shared.note(self.denoiseSwitch.isOn ? "实时降噪：RNNoise 开" : "实时降噪：关")
            self.updateInputStatus()
        }, for: .valueChanged)
        stack.addArrangedSubview(denoiseRow)
        stack.addArrangedSubview(makeLabel("只对 48k 麦克风生效；会多耗一点电、约多 0.15 秒延迟。先开这个在车间试，下一句开始生效。", size: 13, color: .ykMuted))

        let uploadRow = UIStackView()
        uploadRow.axis = .horizontal
        uploadRow.alignment = .center
        uploadRow.spacing = 12
        uploadRow.addArrangedSubview(makeLabel("上传省带宽（8 kHz）", size: 15, color: .ykFg))
        uploadRow.addArrangedSubview(upload8kSwitch)
        upload8kSwitch.isOn = Settings.shared.model.upload8k
        upload8kSwitch.onTintColor = .ykAccent
        upload8kSwitch.addAction(UIAction { [weak self] _ in
            guard let self = self else { return }
            Settings.shared.model.upload8k = self.upload8kSwitch.isOn
            Settings.shared.save()
            Engine.shared.note(self.upload8kSwitch.isOn ? "上传省带宽：开（8 kHz）" : "上传省带宽：关（16 kHz）")
        }, for: .valueChanged)
        stack.addArrangedSubview(uploadRow)
        stack.addArrangedSubview(makeLabel("服务器入口带宽小（约 25 KB/秒），16 kHz 音频传不过来会越说越堵。网络慢时打开：带宽减半、出字更快，识别会略受一点影响。下一句开始生效。", size: 13, color: .ykMuted))

        let soundButton = makeButton("放一声提示音", size: 17, weight: .medium, radius: 14, height: 48)
        soundButton.addAction(UIAction { _ in
            SoundBoard.shared.play(.startMe)
        }, for: .touchUpInside)
        stack.addArrangedSubview(soundButton)
        let speechButton = makeButton("试外放（真实朗读）", size: 17, weight: .medium, radius: 14, height: 48)
        speechButton.addAction(UIAction { [weak self] _ in
            guard let self = self else { return }
            self.outTestLabel.textColor = .ykMuted
            self.outTestLabel.text = "正在合成测试音…"
            let lang = Settings.shared.model.theirLanguage == "en" ? "en" : "ms"
            Engine.shared.previewSpeech(lang: lang) { [weak self] message in
                self?.outTestLabel.text = message
            }
        }, for: .touchUpInside)
        stack.addArrangedSubview(speechButton)
        stack.addArrangedSubview(outTestLabel)
        stack.addArrangedSubview(makeLabel("“自动”跟着系统当前输出走，可用上面的系统输出选择切换蓝牙音箱/耳机；“手机扬声器”强制用手机外放。选了蓝牙耳机麦时 iOS 会把输出锁在蓝牙通话通道，要外放请换 iPhone/USB 麦。试外放走的是真实朗读链路，和给同事播报一样。", size: 13, color: .ykMuted))

        volumeObservation = AVAudioSession.sharedInstance().observe(\.outputVolume, options: [.initial, .new]) { [weak self] _, _ in
            DispatchQueue.main.async { self?.updateVolume() }
        }
        routeObserver = NotificationCenter.default.addObserver(forName: AVAudioSession.routeChangeNotification,
                                                              object: nil, queue: .main) { [weak self] _ in
            self?.updateVolume()
            self?.updateRoute()
            self?.updateInputStatus()
        }
        refresh()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        updateVolume()
        updateRoute()
        updateInputStatus()
    }

    deinit {
        volumeObservation?.invalidate()
        if let routeObserver = routeObserver {
            NotificationCenter.default.removeObserver(routeObserver)
        }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        stopTest()
    }

    @objc private func refresh() {
        let selectedUID = Settings.shared.model.preferredInputUID
        picked = Capture.pickedInput()
        let selectedName = Capture.selectedInputName()
        currentLabel.text = "App 选用：" + selectedName
        let actual = AVAudioSession.sharedInstance().currentRoute.inputs.first
        let btMic = Engine.shared.bluetoothMicSelected || Capture.isBluetoothPort(actual)
        if Engine.shared.isDormant {
            actualLabel.text = "系统当前：已停止（点右上角『恢复』后生效）"
            actualLabel.textColor = .ykMuted
        } else if Engine.shared.isBluetoothStandby {
            actualLabel.text = "系统当前：蓝牙麦待命中（按耳机键或开始时自动切回 \(selectedName)）"
            actualLabel.textColor = .ykMuted
        } else if let actual = actual {
            let wantUID = selectedUID.isEmpty ? (picked?.uid ?? "") : selectedUID
            if !wantUID.isEmpty && actual.uid != wantUID {
                actualLabel.text = "系统当前：\(actual.portName)（和选用不一致，点一下上面的选用项重试）"
                actualLabel.textColor = .ykAmber
            } else {
                actualLabel.text = "系统当前：" + Capture.inputDescription()
                actualLabel.textColor = .ykMuted
            }
        } else {
            actualLabel.text = "系统当前：没有输入设备（点一下上面的选用项重试）"
            actualLabel.textColor = .ykAmber
        }
        updateInputStatus()

        listStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let options = Capture.inputOptions()
        // 蓝牙麦待命（或选中的设备暂时没列出）时，系统输入列表里看不到它：用记住的名字保留选中项
        var keptSelectedRow = false
        if !selectedUID.isEmpty,
           !options.contains(where: { $0.uid == selectedUID }),
           !Settings.shared.model.preferredInputName.isEmpty {
            let standby = Engine.shared.bluetoothMicSelected
            let note = standby ? "（蓝牙麦待命中，用时自动切回）" : "（当前未列出）"
            let title = "✓  " + Settings.shared.model.preferredInputName + note
            let button = makeButton(title, size: 17, weight: .medium, color: .ykBg, background: .ykAccent, radius: 14, height: 50)
            button.contentHorizontalAlignment = .leading
            button.contentEdgeInsets = UIEdgeInsets(top: 0, left: 16, bottom: 0, right: 16)
            button.addAction(UIAction { [weak self] _ in self?.refresh() }, for: .touchUpInside)
            listStack.addArrangedSubview(button)
            keptSelectedRow = true
        }
        if options.isEmpty && !keptSelectedRow {
            listStack.addArrangedSubview(makeLabel("没有找到麦克风。去 设置 → 隐私与安全性 → 麦克风 看看有没有允许译口袋。", size: 15, color: .ykMuted))
        }
        for input in options {
            let chosen = selectedUID.isEmpty ? (picked?.uid == input.uid) : (input.uid == selectedUID)
            var channels = input.channels?.count ?? 0
            if channels == 0, input.uid == picked?.uid { channels = Capture.pickedChannelCount() }
            let title = (chosen ? "✓  " : "") + input.portName + (channels > 1 ? "（\(channels) 路声音）" : "")
            let button = makeButton(title, size: 17, weight: .medium,
                                    color: chosen ? .ykBg : .ykFg,
                                    background: chosen ? .ykAccent : .ykCard, radius: 14, height: 50)
            button.contentHorizontalAlignment = .leading
            button.contentEdgeInsets = UIEdgeInsets(top: 0, left: 16, bottom: 0, right: 16)
            button.addAction(UIAction { [weak self] _ in
                Capture.selectInput(input)
                Engine.shared.audioSettingsChanged()
                self?.refresh()
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
                    self?.refresh()
                }
            }, for: .touchUpInside)
            listStack.addArrangedSubview(button)
        }
        updateChannels()
        if btMic {
            warningLabel.text = "现在选的是蓝牙耳机麦（HFP 通话通道）：iOS 会把输入和输出都锁在蓝牙通话通道，手机扬声器和蓝牙音箱不能同时用；要用外放请把麦克风换成 iPhone/USB 麦。"
            warningLabel.isHidden = false
        } else {
            warningLabel.text = ""
            warningLabel.isHidden = true
        }

        outputStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        if btMic {
            outputStack.addArrangedSubview(makeLabel("蓝牙耳机麦占用通话通道：输出只能跟蓝牙耳机走（iOS 限制），手机扬声器/蓝牙音箱选不了；切回 iPhone/USB 麦后恢复可选。", size: 14, color: .ykAmber))
        } else {
            let mode = Settings.shared.model.outputMode
            let outputs: [(String, String)] = [("自动（跟随系统输出）", "auto"), ("手机扬声器", "speaker")]
            for (title, value) in outputs {
                let chosen = mode == value
                let button = makeButton((chosen ? "✓  " : "") + title, size: 17, weight: .medium,
                                        color: chosen ? .ykBg : .ykFg,
                                        background: chosen ? .ykAccent : .ykCard, radius: 14, height: 50)
                button.contentHorizontalAlignment = .leading
                button.contentEdgeInsets = UIEdgeInsets(top: 0, left: 16, bottom: 0, right: 16)
                button.addAction(UIAction { [weak self] _ in
                    Settings.shared.model.outputMode = value
                    Settings.shared.save()
                    Engine.shared.audioSettingsChanged()
                    self?.refresh()
                }, for: .touchUpInside)
                outputStack.addArrangedSubview(button)
            }
        }
        routePicker.isUserInteractionEnabled = !btMic
        routePicker.alpha = btMic ? 0.35 : 1.0
        updateVolume()
        updateRoute()
    }

    /// 当前选用麦克风有几路声音：单声道（一拖二混成一路）双方共用这一路；多声道可分别选路
    private func updateChannels() {
        channelStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let count = Capture.pickedChannelCount()
        guard count > 1 else {
            channelInfoLabel.text = count == 1
                ? "所选麦克风只有 1 路声音（两只麦混成一路），我说和对方说共用这一路。"
                : "录音启动后可看到麦克风有几路声音。"
            return
        }
        channelInfoLabel.text = "所选麦克风有 \(count) 路声音，可分别给“我说”和“对方说”各选一路："
        let settings = Settings.shared.model
        let mine = min(max(settings.myChannel, 0), count - 1)
        let theirs = min(max(settings.theirChannel, 0), count - 1)
        func addRow(_ title: String, _ current: Int, _ save: @escaping (Int) -> Void) {
            let row = UIStackView()
            row.axis = .horizontal
            row.alignment = .center
            row.spacing = 8
            row.addArrangedSubview(makeLabel(title, size: 14, color: .ykMuted))
            for i in 0..<count {
                let chosen = i == current
                let button = makeButton(chosen ? "✓ 第\(i + 1)路" : "第\(i + 1)路", size: 14, weight: .medium,
                                        color: chosen ? .ykBg : .ykFg,
                                        background: chosen ? .ykAccent : .ykCard,
                                        radius: 10, height: 38)
                button.addAction(UIAction { [weak self] _ in
                    save(i)
                    Settings.shared.save()
                    Engine.shared.note("\(title)麦克风：第\(i + 1)路")
                    self?.refresh()
                }, for: .touchUpInside)
                row.addArrangedSubview(button)
            }
            channelStack.addArrangedSubview(row)
        }
        addRow("我说用", mine) { Settings.shared.model.myChannel = $0 }
        addRow("对方说用", theirs) { Settings.shared.model.theirChannel = $0 }
        channelStack.addArrangedSubview(makeLabel("自动模式固定用第 1 路。", size: 13, color: .ykMuted))
    }

    private func updateVolume() {
        let value = AVAudioSession.sharedInstance().outputVolume
        let percent = Int((value * 100).rounded())
        volumeLabel.text = percent >= 99 ? "当前 \(percent)%，已经最大" : "当前 \(percent)%，车间请拉到 100%"
        volumeLabel.textColor = percent >= 99 ? .ykAccent : .ykAmber
    }

    private func updateRoute() {
        if Engine.shared.isDormant {
            routeLabel.text = "当前出声：已停止（恢复后按输出设置生效）"
            return
        }
        let outputs = AVAudioSession.sharedInstance().currentRoute.outputs
        if outputs.isEmpty {
            routeLabel.text = "当前出声：没有输出"
            return
        }
        let names = outputs.map { "\($0.portName)（\(Self.portKind($0.portType))）" }.joined(separator: " + ")
        if Engine.shared.isBluetoothStandby {
            routeLabel.text = "蓝牙待命中（媒体通道）：" + names + "；使用时自动切到蓝牙通话通道"
        } else if Engine.shared.bluetoothMicSelected {
            routeLabel.text = "当前出声：" + names + "（蓝牙麦占用通话通道）"
        } else {
            let modeText = Settings.shared.model.outputMode == "speaker" ? "手机扬声器" : "自动"
            routeLabel.text = "当前出声：" + names + "；输出设置：" + modeText
        }
    }

    private func updateInputStatus() {
        let status = Capture.shared.inputStatus()
        if status.rate <= 0 {
            rateLabel.text = "当前录入：还没启动（按开始或试音后显示采样率）"
            rateLabel.textColor = .ykMuted
            return
        }
        let mode = Settings.shared.model.denoiseMode
        let denoise: String
        if mode != "rnnoise" {
            denoise = "降噪关"
        } else if status.rate > 0 && abs(status.rate - 48_000) >= 1 {
            denoise = "RNNoise 未生效（输入 \(Int(status.rate)) Hz，需要 48k）"
        } else if status.denoise {
            denoise = "RNNoise 生效"
        } else if !status.running {
            denoise = "RNNoise 待开始录音后生效"
        } else {
            denoise = "RNNoise 初始化失败（看日志）"
        }
        rateLabel.text = String(format: "当前录入 %.0f Hz；%@", status.rate, denoise)
        rateLabel.textColor = (mode == "rnnoise" && !status.denoise) ? .ykAmber : .ykMuted
    }

    private static func portKind(_ type: AVAudioSession.Port) -> String {
        switch type {
        case .builtInSpeaker: return "手机底部扬声器"
        case .builtInReceiver: return "听筒"
        case .headphones: return "有线耳机"
        case .bluetoothA2DP: return "蓝牙音频"
        case .bluetoothHFP: return "蓝牙通话"
        case .bluetoothLE: return "蓝牙音频"
        case .usbAudio: return "USB 音频"
        case .headsetMic: return "耳机麦"
        default: return type.rawValue
        }
    }

    // MARK: - AVRoutePickerViewDelegate

    func routePickerViewWillBeginPresentingRoutes(_ routePickerView: AVRoutePickerView) {
        // 用户主动用系统列表挑输出：先退出“强制手机扬声器”，选完才不会被又拉回来
        if Settings.shared.model.outputMode != "auto" {
            Settings.shared.model.outputMode = "auto"
            Settings.shared.save()
            Engine.shared.audioSettingsChanged()
            refresh()
        }
    }

    func routePickerViewDidEndPresentingRoutes(_ routePickerView: AVRoutePickerView) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            self?.refresh()
        }
    }

    @objc private func startTest() {
        guard !testing else { return }
        peak = 0
        // 蓝牙麦待命时音频会话是 .playback（A2DP），试音前先临时切回录音会话（HFP）
        Engine.shared.prepareForTest()
        do {
            try Capture.shared.start(channel: 0, onPacket: { _ in }, onLevel: { [weak self] level in
                DispatchQueue.main.async {
                    guard let self = self, self.testing else { return }
                    self.peak = max(self.peak, level)
                    self.levelLabel.text = String(format: "正在听… 音量 %.0f%%", min(100, Double(level) * 400))
                }
            })
        } catch {
            Engine.shared.finishTest()
            levelLabel.text = "录音启动失败：\(error.localizedDescription)"
            return
        }
        testing = true
        levelLabel.text = "正在听… 对着麦说一句话"
        let work = DispatchWorkItem { [weak self] in self?.stopTest() }
        testWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 5, execute: work)
    }

    private func stopTest() {
        guard testing else { return }
        testing = false
        testWork?.cancel()
        Capture.shared.stop()
        Engine.shared.finishTest()
        let percent = min(100, Double(peak) * 400)
        levelLabel.text = peak < 0.005 ? "几乎没听到声音。换个麦克风，或者离麦近一点再试。" : String(format: "听到了，最大音量 %.0f%%", percent)
    }
}

// MARK: - 连接

final class ConnectionController: UIViewController, UITextFieldDelegate {
    private let firstRun: Bool
    private let baseField = makeField("https://…")
    private let keyField = makeField("填电脑端管理页新建的 Key")
    private let nameField = makeField("")
    private let resultLabel = makeLabel("", size: 14, color: .ykMuted)
    private var autoEntering = false

    init(firstRun: Bool) {
        self.firstRun = firstRun
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        firstRun = false
        super.init(coder: coder)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "连接"
        view.backgroundColor = .ykBg
        let model = Settings.shared.model
        baseField.text = model.apiBase
        keyField.text = model.apiKey
        keyField.isSecureTextEntry = true
        nameField.text = model.clientName
        baseField.keyboardType = .URL
        for field in [baseField, keyField, nameField] { field.delegate = self }

        let testButton = makeButton("保存并测试")
        testButton.setTitleColor(.ykBg, for: .normal)
        testButton.backgroundColor = .ykAccent
        testButton.addTarget(self, action: #selector(saveAndTest), for: .touchUpInside)
        let enterButton = makeButton(firstRun ? "进入" : "完成")
        enterButton.setTitleColor(.ykBg, for: .normal)
        enterButton.backgroundColor = .ykAccent
        enterButton.addTarget(self, action: #selector(enter), for: .touchUpInside)

        let stack = makeForm(in: view)
        if firstRun {
            stack.addArrangedSubview(makeLabel("连接设置", size: 26, color: .ykFg, weight: .semibold, lines: 1))
            stack.addArrangedSubview(makeLabel("第一次用填一次。手机锁屏后按耳机键就能用。", size: 15, color: .ykMuted))
        }
        stack.addArrangedSubview(makeRow("后端地址", baseField))
        stack.addArrangedSubview(makeRow("Key", keyField))
        stack.addArrangedSubview(makeRow("设备名", nameField))
        stack.addArrangedSubview(testButton)
        stack.addArrangedSubview(resultLabel)
        stack.addArrangedSubview(enterButton)
        if firstRun {
            let offlineButton = makeButton("先用本机离线（不需要 Key）", size: 17, weight: .semibold,
                                           color: .ykBg, background: .ykAmber, radius: 14, height: 50)
            offlineButton.addTarget(self, action: #selector(enterOffline), for: .touchUpInside)
            stack.addArrangedSubview(offlineButton)
            stack.addArrangedSubview(makeLabel("后端连不上或暂时没有 Key 也能先用：识别、翻译、朗读都在手机里。模型到 设置 → 离线模型 里准备。", size: 13, color: .ykMuted))
        }
    }

    @objc private func enterOffline() {
        view.endEditing(true)
        Settings.shared.model.offlineMode = true
        collect()
        Engine.shared.note("翻译引擎：本机离线")
        (navigationController as? RootController)?.showMain()
    }

    private func collect() {
        var model = Settings.shared.model
        model.apiBase = (baseField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        model.apiKey = (keyField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        model.clientName = (nameField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if model.clientName.isEmpty { model.clientName = "yikoudai" }
        Settings.shared.model = model
        Settings.shared.save()
        Engine.shared.applySession()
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
                    guard self.firstRun, !self.autoEntering else { return }
                    // 第一次设置，连上了就自动进主页
                    self.autoEntering = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in self?.enter() }
                }
            }
        }
    }

    @objc private func enter() {
        view.endEditing(true)
        collect()
        if firstRun {
            (navigationController as? RootController)?.showMain()
        } else {
            navigationController?.popViewController(animated: true)
        }
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        view.endEditing(true)
        return true
    }
}

// MARK: - 朗读

final class SpeechController: UIViewController {
    private let languageControl = UISegmentedControl(items: ["马来语", "英语", "自动"])
    private let rateControl = UISegmentedControl(items: ["慢", "正常", "快"])
    private let autoFollowSwitch = UISwitch()
    private let termsSwitch = UISwitch()
    private let resultLabel = makeLabel("", size: 14, color: .ykMuted)
    private let voiceStack = UIStackView()
    private let voiceHint = makeLabel("", size: 13, color: .ykMuted)
    private let offlineVoiceStack = UIStackView()
    private let offlineVoiceHint = makeLabel("", size: 13, color: .ykMuted)
    private var voiceOptions: [String: [String]] = [
        "zh": ["huayan", "huayanlow", "chaowen", "xiaoya"],
        "en": ["lessac", "lessaclow", "amy", "ryan", "ryanlow", "joe", "danny"],
        "ms": ["idayu", "husein", "mms"],
    ]

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "朗读"
        view.backgroundColor = .ykBg
        let model = Settings.shared.model
        languageControl.selectedSegmentIndex = max(0, ["ms", "en", "auto"].firstIndex(of: model.theirLanguage) ?? 2)
        rateControl.selectedSegmentIndex = max(0, ["slow", "normal", "fast"].firstIndex(of: model.speechRate) ?? 1)
        autoFollowSwitch.isOn = model.autoFollow
        termsSwitch.isOn = model.termsEnabled
        languageControl.addTarget(self, action: #selector(changed), for: .valueChanged)
        rateControl.addTarget(self, action: #selector(changed), for: .valueChanged)
        autoFollowSwitch.addTarget(self, action: #selector(changed), for: .valueChanged)
        termsSwitch.addTarget(self, action: #selector(changed), for: .valueChanged)

        let stack = makeForm(in: view)
        stack.addArrangedSubview(makeLabel("我说中文，播报成哪种语言？", size: 14, color: .ykMuted))
        stack.addArrangedSubview(makeRow("我说中文，播报成", languageControl))
        stack.addArrangedSubview(makeLabel("马来语 / 英语：固定播这种；自动：跟着对方上一句，对方还没说过时用马来语。对方说外语时固定翻成中文播报。", size: 13, color: .ykMuted))
        stack.addArrangedSubview(makeRow("语速", rateControl))
        stack.addArrangedSubview(makeRow("我说完自动接着听对方", autoFollowSwitch))
        stack.addArrangedSubview(makeRow("翻译时套用术语库", termsSwitch))
        stack.addArrangedSubview(makeLabel("只影响翻译和朗读时的术语纠错；识别热词由后端统一管理。", size: 13, color: .ykMuted))

        stack.addArrangedSubview(makeLabel("离线模式系统音色（手机自带语音，可换）", size: 13, color: .ykMuted))
        offlineVoiceStack.axis = .vertical
        offlineVoiceStack.spacing = 8
        stack.addArrangedSubview(offlineVoiceStack)
        offlineVoiceHint.numberOfLines = 0
        offlineVoiceHint.text = "离线模式用手机系统语音；点一行选择已安装的音色，没有选就用系统默认。\n马来语想要更自然：到 iPhone 设置 → 辅助功能 → 朗读内容 → 声音 → 马来语 → Amira 下载“增强”版（约 91MB），下载完回到这里就能选到 Amira（增强）。"
        stack.addArrangedSubview(offlineVoiceHint)
        buildOfflineVoiceRows()

        stack.addArrangedSubview(makeLabel("在线模式音色（后端，仅远端模式使用）", size: 13, color: .ykMuted))
        voiceStack.axis = .vertical
        voiceStack.spacing = 8
        stack.addArrangedSubview(voiceStack)
        stack.addArrangedSubview(voiceHint)
        buildVoiceRows()

        stack.addArrangedSubview(makeLabel("试听：点一下就出声，顺便看后端要几秒", size: 13, color: .ykMuted))
        let row = UIStackView()
        row.axis = .horizontal
        row.distribution = .fillEqually
        row.spacing = 10
        let voices: [(String, String)] = [("中文", "zh"), ("英语", "en"), ("马来语", "ms")]
        for (title, lang) in voices {
            let button = makeButton(title, size: 16, weight: .medium, radius: 14, height: 48)
            button.addAction(UIAction { [weak self] _ in self?.preview(lang) }, for: .touchUpInside)
            row.addArrangedSubview(button)
        }
        stack.addArrangedSubview(row)
        stack.addArrangedSubview(resultLabel)
        loadVoices()
    }

    @objc private func changed() {
        var model = Settings.shared.model
        model.theirLanguage = ["ms", "en", "auto"][max(0, languageControl.selectedSegmentIndex)]
        model.speechRate = ["slow", "normal", "fast"][max(0, rateControl.selectedSegmentIndex)]
        model.autoFollow = autoFollowSwitch.isOn
        model.termsEnabled = termsSwitch.isOn
        Settings.shared.model = model
        Settings.shared.save()
    }

    private func preview(_ lang: String) {
        let offline = Settings.shared.model.offlineMode
        resultLabel.text = Engine.langName(lang) + (offline ? "：正在用系统音色朗读…" : "：正在向后端要声音，最长等 90 秒…")
        Engine.shared.previewSpeech(lang: lang) { [weak self] text in
            self?.resultLabel.text = text
        }
    }

    private func buildOfflineVoiceRows() {
        offlineVoiceStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let model = Settings.shared.model
        let rows: [(String, String, String)] = [
            ("中文音色", "zh", model.offlineVoiceZh),
            ("英语音色", "en", model.offlineVoiceEn),
            ("马来语音色", "ms", model.offlineVoiceMs),
        ]
        for (title, lang, current) in rows {
            let name: String
            if current.isEmpty {
                name = "系统默认"
            } else if let voice = AVSpeechSynthesisVoice(identifier: current) {
                name = OfflineVoiceCatalog.label(voice)
            } else {
                name = "原选择不可用（系统默认）"
            }
            let button = makeButton(name, size: 14, weight: .medium, radius: 11, height: 36)
            button.contentHorizontalAlignment = .trailing
            button.contentEdgeInsets = UIEdgeInsets(top: 0, left: 12, bottom: 0, right: 12)
            button.addAction(UIAction { [weak self] _ in self?.chooseOfflineVoice(lang) }, for: .touchUpInside)
            offlineVoiceStack.addArrangedSubview(makeRow(title, button))
        }
    }

    private func chooseOfflineVoice(_ lang: String) {
        let list = OfflineVoiceCatalog.voices(for: lang)
        let sheet = UIAlertController(title: Engine.langName(lang) + "系统音色",
                                      message: list.isEmpty ? "没有找到该语言的系统音色，将使用系统默认/回退音色" : "点一个就用它（离线模式）",
                                      preferredStyle: .actionSheet)
        sheet.addAction(UIAlertAction(title: "系统默认", style: .default) { [weak self] _ in
            OfflineVoiceCatalog.setSelectedIdentifier("", for: lang)
            self?.buildOfflineVoiceRows()
            self?.offlineVoiceHint.text = "已恢复系统默认 \(Engine.langName(lang)) 音色"
        })
        for voice in list {
            sheet.addAction(UIAlertAction(title: OfflineVoiceCatalog.label(voice), style: .default) { [weak self] _ in
                OfflineVoiceCatalog.setSelectedIdentifier(voice.identifier, for: lang)
                self?.buildOfflineVoiceRows()
                self?.offlineVoiceHint.text = "已选 \(OfflineVoiceCatalog.label(voice))，点下面“\(Engine.langName(lang))”试听"
            })
        }
        sheet.addAction(UIAlertAction(title: "取消", style: .cancel))
        if let pop = sheet.popoverPresentationController {
            pop.sourceView = offlineVoiceStack
            pop.sourceRect = offlineVoiceStack.bounds
        }
        present(sheet, animated: true)
    }

    /// 从后端 /v1/config 拿音色列表；拿不到就用内置的
    private func loadVoices() {
        if Settings.shared.model.offlineMode {
            voiceHint.text = "当前是本机离线模式，播放用的是上面的系统音色；后端音色只在远端模式生效。"
            buildVoiceRows()
            return
        }
        voiceHint.text = "正在从后端取音色…"
        Backend.shared.config { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self else { return }
                switch result {
                case .failure(let error):
                    self.voiceHint.text = "取不到后端音色，先用内置列表（\(error.localizedDescription)）"
                case .success(let voices):
                    for (lang, list) in voices where !list.isEmpty {
                        self.voiceOptions[lang] = list
                    }
                    self.voiceHint.text = "音色列表来自后端；点“试听”听效果。"
                }
                self.buildVoiceRows()
            }
        }
    }

    private func buildVoiceRows() {
        voiceStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let model = Settings.shared.model
        let rows: [(String, String, String)] = [
            ("中文音色", "zh", model.voiceZh),
            ("英语音色", "en", model.voiceEn),
            ("马来语音色", "ms", model.voiceMs),
        ]
        for (title, lang, current) in rows {
            let button = makeButton(current, size: 15, weight: .medium, radius: 11, height: 34)
            button.contentHorizontalAlignment = .trailing
            button.contentEdgeInsets = UIEdgeInsets(top: 0, left: 14, bottom: 0, right: 14)
            button.addAction(UIAction { [weak self] _ in self?.chooseVoice(lang) }, for: .touchUpInside)
            voiceStack.addArrangedSubview(makeRow(title, button))
        }
    }

    private func chooseVoice(_ lang: String) {
        let list = voiceOptions[lang] ?? []
        guard !list.isEmpty else { voiceHint.text = "还没拿到音色列表"; return }
        let sheet = UIAlertController(title: Engine.langName(lang) + "音色", message: "点一个就用它", preferredStyle: .actionSheet)
        for voice in list {
            sheet.addAction(UIAlertAction(title: voice, style: .default) { [weak self] _ in
                guard let self = self else { return }
                var model = Settings.shared.model
                switch lang {
                case "zh": model.voiceZh = voice
                case "ms": model.voiceMs = voice
                default: model.voiceEn = voice
                }
                Settings.shared.model = model
                Settings.shared.save()
                self.buildVoiceRows()
                self.voiceHint.text = "已选 \(voice)，按下面“\(Engine.langName(lang))”试听"
            })
        }
        sheet.addAction(UIAlertAction(title: "取消", style: .cancel))
        if let pop = sheet.popoverPresentationController {
            pop.sourceView = voiceStack
            pop.sourceRect = voiceStack.bounds
        }
        present(sheet, animated: true)
    }
}

// MARK: - 诊断

final class DiagnosticsController: UIViewController {
    private let text = UITextView()
    private var showingCrash = false
    private var showingFile = false

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "诊断"
        view.backgroundColor = .ykBg
        text.backgroundColor = .ykCard
        text.textColor = .ykFg
        text.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        text.isEditable = false
        text.layer.cornerRadius = 12
        text.textContainerInset = UIEdgeInsets(top: 12, left: 12, bottom: 12, right: 12)
        text.translatesAutoresizingMaskIntoConstraints = false
        let copy = makeButton("复制", size: 15, weight: .medium, radius: 12, height: 42)
        copy.addTarget(self, action: #selector(copyAll), for: .touchUpInside)
        let clear = makeButton("清空日志", size: 15, weight: .medium, radius: 12, height: 42)
        clear.addTarget(self, action: #selector(clearLogs), for: .touchUpInside)
        let local = makeButton("本地信息", size: 15, weight: .medium, radius: 12, height: 42)
        local.addTarget(self, action: #selector(showLocal), for: .touchUpInside)
        let row1 = UIStackView(arrangedSubviews: [copy, clear, local])
        row1.axis = .horizontal
        row1.distribution = .fillEqually
        row1.spacing = 10
        let listLog = makeButton("日志列表", size: 15, weight: .medium, radius: 12, height: 42)
        listLog.addTarget(self, action: #selector(loadLogList), for: .touchUpInside)
        let dogLog = makeButton("看门狗", size: 15, weight: .medium, radius: 12, height: 42)
        dogLog.addTarget(self, action: #selector(loadWatchdogLog), for: .touchUpInside)
        let hostLog = makeButton("服务宿主", size: 15, weight: .medium, radius: 12, height: 42)
        hostLog.addTarget(self, action: #selector(loadHostLog), for: .touchUpInside)
        let row2 = UIStackView(arrangedSubviews: [listLog, dogLog, hostLog])
        row2.axis = .horizontal
        row2.distribution = .fillEqually
        row2.spacing = 10
        // 一屏看不完时的两个出口：落盘的完整日志、折叠起来的闪退记录
        let fullLog = makeButton("完整日志（文件）", size: 15, weight: .medium, radius: 12, height: 42)
        fullLog.addTarget(self, action: #selector(showFileLog), for: .touchUpInside)
        let crashDetail = makeButton("闪退详情", size: 15, weight: .medium, radius: 12, height: 42)
        crashDetail.addTarget(self, action: #selector(toggleCrash), for: .touchUpInside)
        let row3 = UIStackView(arrangedSubviews: [fullLog, crashDetail])
        row3.axis = .horizontal
        row3.distribution = .fillEqually
        row3.spacing = 10
        let buttons = UIStackView(arrangedSubviews: [row1, row2, row3])
        buttons.axis = .vertical
        buttons.spacing = 8
        buttons.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(buttons)
        view.addSubview(text)
        NSLayoutConstraint.activate([
            buttons.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 12),
            buttons.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 20),
            buttons.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -20),
            text.topAnchor.constraint(equalTo: buttons.bottomAnchor, constant: 12),
            text.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -12),
            text.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 20),
            text.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -20),
        ])
        refresh()
    }

    private func refresh() {
        let info = Bundle.main.infoDictionary
        let shortVersion = info?["CFBundleShortVersionString"] as? String ?? "?"
        let buildNumber = info?["CFBundleVersion"] as? String ?? "?"
        let version = shortVersion + "（build " + buildNumber + "）"
        var lines: [String] = []
        if showingFile {
            lines.append("完整日志（文件里最后 400 行，最新在最下面）：")
            lines.append(contentsOf: Engine.shared.persistedLogs().suffix(400))
        } else {
            lines.append(contentsOf: [
                "版本：\(version)",
                "状态：\(Engine.shared.state.rawValue)",
                "后端：\(Settings.shared.baseUrl)",
                "麦克风：\(Capture.inputDescription())",
                "",
                "日志（最新在最下面）：",
            ])
            lines.append(contentsOf: Engine.shared.logs)

            // 闪退记录默认只留一行摘要，要看完整记录点“闪退详情”；别让一大段调用栈挡住操作日志
            let crash = CrashLog.read()
            if !crash.isEmpty {
                let blocks = crash.components(separatedBy: "===== ")
                let latest = blocks.last?.trimmingCharacters(in: .whitespacesAndNewlines) ?? crash
                if showingCrash {
                    lines.append("")
                    lines.append("上次闪退（完整）：")
                    lines.append(String(latest.prefix(6000)))
                } else {
                    let detail = latest.components(separatedBy: "\n")
                        .filter { $0.hasPrefix("异常：") || $0.hasPrefix("原因：") }
                        .joined(separator: "；")
                    lines.append("")
                    lines.append("上次闪退：" + String((detail.isEmpty ? String(latest.prefix(120)) : detail).prefix(160))
                                 + "（点“闪退详情”看完整记录）")
                }
            }
        }
        text.text = lines.joined(separator: "\n")
        // 新日志在最后，打开就滚到底，第一眼看到的就是刚发生的
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            let length = (self.text.text as NSString).length
            if length > 0 { self.text.scrollRangeToVisible(NSRange(location: length - 1, length: 1)) }
        }
    }

    @objc private func showFileLog() {
        showingFile = true
        showingCrash = false
        refresh()
    }

    @objc private func toggleCrash() {
        showingCrash = true
        showingFile = false
        refresh()
    }

    @objc private func copyAll() {
        UIPasteboard.general.string = text.text
    }

    @objc private func clearLogs() {
        Engine.shared.clearLogs()
        CrashLog.clear()
        refresh()
    }

    @objc private func showLocal() {
        showingFile = false
        showingCrash = false
        refresh()
    }

    @objc private func loadWatchdogLog() { loadRemoteLog("watchdog.log", title: "看门狗") }
    @objc private func loadHostLog() { loadRemoteLog("service-host.log", title: "服务宿主") }

    /// 先看后端到底有哪些日志文件，别猜文件名
    @objc private func loadLogList() {
        text.text = "正在取后端日志列表…"
        Backend.shared.logsList { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self else { return }
                switch result {
                case .failure(let error):
                    self.text.text = "取不到日志列表：\(error.localizedDescription)"
                case .success(let lines):
                    self.text.text = lines.isEmpty ? "后端没有可读的日志文件。" : lines.joined(separator: "\n")
                }
            }
        }
    }

    /// 直接看远端后端日志的尾部，判断朗读请求到底走到了哪一步
    private func loadRemoteLog(_ name: String, title: String) {
        text.text = "正在取远端日志 \(name)（最近 200 行）…"
        Backend.shared.logsTail(name: name, lines: 200) { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self else { return }
                switch result {
                case .failure(let error):
                    self.text.text = "取不到 \(name)：\(error.localizedDescription)"
                case .success(let log):
                    let body = log.trimmingCharacters(in: .whitespacesAndNewlines)
                    self.text.text = "===== \(title)（\(name)，最近 200 行，来自后端）=====\n"
                        + (body.isEmpty ? "（这个日志是空的）" : body)
                }
            }
        }
    }
}

// MARK: - 识别微调（手机直接改数字，不用重新编译）

final class TuningController: UIViewController {
    private var form: UIStackView!

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "识别微调"
        view.backgroundColor = .ykBg
        form = makeForm(in: view)
        build()
    }

    private func build() {
        form.arrangedSubviews.forEach { $0.removeFromSuperview() }
        form.addArrangedSubview(makeLabel("这里只调识别时间和离线自动 VAD；默认值就是原来的值，不改不会有任何变化。改完保存后下一句立即生效，在线和离线参数互不影响。", size: 14, color: .ykMuted))

        form.addArrangedSubview(makeLabel("在线手动（远程）", size: 15, color: .ykFg, weight: .semibold))

        addMsRow("提示音后静音尾巴", range: 0...300,
                 get: { Settings.shared.model.remoteCueTailMs },
                 set: { Settings.shared.model.remoteCueTailMs = $0 })
        form.addArrangedSubview(makeLabel("默认 10 毫秒。调大更能盖住提示音回声，调小避免提示音刚结束就开口时吞掉第一个字；只影响在线手动。", size: 13, color: .ykMuted))

        addMsRow("开头补静音", range: 0...2000,
                 get: { Settings.shared.model.remoteLeadSilenceMs },
                 set: { Settings.shared.model.remoteLeadSilenceMs = $0 })
        form.addArrangedSubview(makeLabel("默认 350 毫秒。每句开录前先送给后端的静音；还觉得开头被吞可以试着加大。", size: 13, color: .ykMuted))

        addMsRow("结尾补静音", range: 0...5000,
                 get: { Settings.shared.model.remoteTailSilenceMs },
                 set: { Settings.shared.model.remoteTailSilenceMs = $0 })
        form.addArrangedSubview(makeLabel("默认 1350 毫秒。说完按停后补的尾静音；如果最后几个字还丢，可以试着加大。", size: 13, color: .ykMuted))

        addMsRow("静音切段阈值", range: 300...5000,
                 get: { Settings.shared.model.remotePostSpeechSilenceMs },
                 set: { Settings.shared.model.remotePostSpeechSilenceMs = $0 })
        form.addArrangedSubview(makeLabel("默认 1200 毫秒。后端停顿多久算这一小段说完；长句停顿多、容易被切碎时可以加大。", size: 13, color: .ykMuted))

        addMsRow("收尾等待", range: 0...1000,
                 get: { Settings.shared.model.remoteStopSettleMs },
                 set: { Settings.shared.model.remoteStopSettleMs = $0 })
        form.addArrangedSubview(makeLabel("默认 150 毫秒。积压音频发完后等多久再发 stop；尾字还丢可加大，想更快可减小。", size: 13, color: .ykMuted))

        addMsRow("按键结束等待", range: 150...800,
                 get: { Settings.shared.model.manualKeyStopDelayMs },
                 set: { Settings.shared.model.manualKeyStopDelayMs = $0 })
        form.addArrangedSubview(makeLabel("默认 350 毫秒。听完再按一下后等多久结束（也用来区分双击取消）；嫌慢可调小，容易误取消可调大。", size: 13, color: .ykMuted))

        form.addArrangedSubview(makeLabel("离线自动（本机 VAD）", size: 15, color: .ykFg, weight: .semibold))

        addMsRow("句尾静音判定", range: 300...3000,
                 get: { Int((Settings.shared.model.offlineAutoEndSilence * 1000).rounded()) },
                 set: { Settings.shared.model.offlineAutoEndSilence = Double($0) / 1000.0 })
        form.addArrangedSubview(makeLabel("默认 900 毫秒。离线自动模式说话停顿超过这个时间才断句；太长反应慢，太短容易把一句切碎。", size: 13, color: .ykMuted))

        addDecimalRow("说话门槛", range: 0.003...0.100,
                      get: { Settings.shared.model.offlineAutoStartFloor },
                      set: { Settings.shared.model.offlineAutoStartFloor = $0 })
        form.addArrangedSubview(makeLabel("默认 0.012。VAD 判定开始说话的音量门槛；车间嘈杂容易乱断可加大，声音小可减小。", size: 13, color: .ykMuted))

        addMsRow("句尾保留静音", range: 0...1500,
                 get: { Settings.shared.model.offlineAutoKeepTailMs },
                 set: { Settings.shared.model.offlineAutoKeepTailMs = $0 })
        form.addArrangedSubview(makeLabel("默认 500 毫秒。裁尾时至少留下的静音；中文流式模型靠它把最后几个字冲出来，还有尾字丢可加大。", size: 13, color: .ykMuted))

        let reset = makeButton("恢复识别微调默认值", size: 16, weight: .medium, radius: 12, height: 44)
        reset.addAction(UIAction { [weak self] _ in self?.confirmReset() }, for: .touchUpInside)
        form.addArrangedSubview(reset)
    }

    private func addMsRow(_ title: String, range: ClosedRange<Int>,
                          get: @escaping () -> Int, set: @escaping (Int) -> Void) {
        let button = makeButton("\(get()) 毫秒", size: 15, weight: .medium, radius: 11, height: 36)
        button.contentHorizontalAlignment = .trailing
        button.addAction(UIAction { [weak self, weak button] _ in
            self?.promptInt(title: title, current: get(), range: range) { value in
                set(value)
                Settings.shared.save()
                button?.setTitle("\(value) 毫秒", for: .normal)
                Engine.shared.note("识别微调 \(title)：\(value) 毫秒")
            }
        }, for: .touchUpInside)
        form.addArrangedSubview(makeRow(title, button))
    }

    private func addDecimalRow(_ title: String, range: ClosedRange<Double>,
                               get: @escaping () -> Double, set: @escaping (Double) -> Void) {
        let button = makeButton(String(format: "%.3f", get()), size: 15, weight: .medium, radius: 11, height: 36)
        button.contentHorizontalAlignment = .trailing
        button.addAction(UIAction { [weak self, weak button] _ in
            self?.promptDouble(title: title, current: get(), range: range) { value in
                set(value)
                Settings.shared.save()
                button?.setTitle(String(format: "%.3f", value), for: .normal)
                Engine.shared.note(String(format: "识别微调 %@：%.3f", title, value))
            }
        }, for: .touchUpInside)
        form.addArrangedSubview(makeRow(title, button))
    }

    private func promptInt(title: String, current: Int, range: ClosedRange<Int>,
                           save: @escaping (Int) -> Void) {
        let alert = UIAlertController(title: title,
                                      message: "可填 \(range.lowerBound)~\(range.upperBound) 毫秒；超出范围会按上下限保存。",
                                      preferredStyle: .alert)
        alert.addTextField { field in
            field.text = "\(current)"
            field.keyboardType = .numberPad
            field.textAlignment = .right
            field.textColor = .label
        }
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        alert.addAction(UIAlertAction(title: "保存", style: .default) { [weak alert] _ in
            let text = alert?.textFields?.first?.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard let raw = Int(text) else { return }
            save(max(range.lowerBound, min(range.upperBound, raw)))
        })
        present(alert, animated: true)
    }

    private func promptDouble(title: String, current: Double, range: ClosedRange<Double>,
                              save: @escaping (Double) -> Void) {
        let alert = UIAlertController(title: title,
                                      message: String(format: "可填 %.3f~%.3f；超出范围会按上下限保存。", range.lowerBound, range.upperBound),
                                      preferredStyle: .alert)
        alert.addTextField { field in
            field.text = String(format: "%.3f", current)
            field.keyboardType = .decimalPad
            field.textAlignment = .right
            field.textColor = .label
        }
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        alert.addAction(UIAlertAction(title: "保存", style: .default) { [weak alert] _ in
            let text = (alert?.textFields?.first?.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                .replacingOccurrences(of: ",", with: ".")
            guard let raw = Double(text), raw.isFinite else { return }
            save(max(range.lowerBound, min(range.upperBound, raw)))
        })
        present(alert, animated: true)
    }

    private func confirmReset() {
        let alert = UIAlertController(title: "恢复识别微调默认值",
                                      message: "在线手动和离线自动的所有微调项都会恢复成默认值。",
                                      preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        alert.addAction(UIAlertAction(title: "恢复", style: .destructive) { [weak self] _ in
            Settings.shared.model.remoteCueTailMs = 10
            Settings.shared.model.remoteLeadSilenceMs = 350
            Settings.shared.model.remoteTailSilenceMs = 1350
            Settings.shared.model.remotePostSpeechSilenceMs = 1200
            Settings.shared.model.remoteStopSettleMs = 150
            Settings.shared.model.manualKeyStopDelayMs = 350
            Settings.shared.model.offlineAutoEndSilence = 0.9
            Settings.shared.model.offlineAutoStartFloor = 0.012
            Settings.shared.model.offlineAutoKeepTailMs = 500
            Settings.shared.save()
            Engine.shared.note("识别微调已恢复默认值")
            self?.build()
        })
        present(alert, animated: true)
    }
}
