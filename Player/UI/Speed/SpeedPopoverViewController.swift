import UIKit

final class SpeedPopoverViewController: UIViewController {
    private final class ReadoutButton: UIButton {
        override var isHighlighted: Bool {
            didSet {
                guard isHighlighted != oldValue else { return }
                let scale: CGFloat = isHighlighted ? 0.95 : 1.0
                let targetAlpha: CGFloat = isHighlighted ? 0.55 : 1.0
                UIView.animate(
                    withDuration: 0.12,
                    delay: 0,
                    options: [.beginFromCurrentState, .allowUserInteraction]
                ) {
                    self.transform = CGAffineTransform(scaleX: scale, y: scale)
                    self.alpha = targetAlpha
                }
            }
        }
    }

    static let presets: [(value: Double, label: String)] = [
        (0.8, "0.8"),
        (1.0, "1×"),
        (1.3, "1.3"),
        (1.5, "1.5"),
        (1.8, "1.8"),
        (2.0, "2")
    ]

    static func nextStepSpeed(after currentSpeed: Double) -> Double? {
        guard currentSpeed.isFinite else { return presets.first?.value }
        return presets.first(where: { $0.value > currentSpeed + 0.01 })?.value
    }

    static func previousStepSpeed(before currentSpeed: Double) -> Double? {
        guard currentSpeed.isFinite else { return presets.last?.value }
        return presets.last(where: { $0.value < currentSpeed - 0.01 })?.value
    }

    static func nextPresetSpeed(after currentSpeed: Double) -> Double {
        nextStepSpeed(after: currentSpeed) ?? presets[0].value
    }

    private let playbackController: PlaybackController
    internal let decrementButton = UIButton(type: .system)
    internal let readoutButton: UIButton = ReadoutButton(type: .custom)
    internal let incrementButton = UIButton(type: .system)
    private var presetButtons: [(value: Double, button: UIButton)] = []

    var onDismiss: (() -> Void)?

    init(playbackController: PlaybackController) {
        self.playbackController = playbackController
        super.init(nibName: nil, bundle: nil)
        preferredContentSize = CGSize(width: 332, height: 126)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        setupViews()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if isBeingDismissed || presentingViewController == nil {
            onDismiss?()
        }
    }

    override func updateProperties() {
        super.updateProperties()
        updateUI(for: playbackController.rate)
    }

    private func setupViews() {
        configureStepButton(decrementButton, symbol: "minus", accessibilityLabel: "Decrease speed") { [weak self] in
            guard let self, let previous = Self.previousStepSpeed(before: self.playbackController.rate) else { return }
            self.playbackController.setSpeed(previous)
        }

        configureStepButton(incrementButton, symbol: "plus", accessibilityLabel: "Increase speed") { [weak self] in
            guard let self, let next = Self.nextStepSpeed(after: self.playbackController.rate) else { return }
            self.playbackController.setSpeed(next)
        }

        readoutButton.accessibilityIdentifier = "speedReadoutButton"
        readoutButton.accessibilityHint = "Cycles through speed presets"
        readoutButton.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            let nextSpeed = Self.nextPresetSpeed(after: self.playbackController.rate)
            self.playbackController.setSpeed(nextSpeed)
        }, for: .touchUpInside)
        NSLayoutConstraint.activate([
            readoutButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
            readoutButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 88)
        ])

        let topRow = UIStackView(arrangedSubviews: [decrementButton, readoutButton, incrementButton])
        topRow.axis = .horizontal
        topRow.alignment = .center
        topRow.distribution = .equalSpacing

        let presetRow = UIStackView()
        presetRow.axis = .horizontal
        presetRow.alignment = .fill
        presetRow.distribution = .fillEqually
        presetRow.spacing = 6

        for preset in Self.presets {
            let button = UIButton(type: .system)
            button.layer.cornerRadius = 18
            button.layer.cornerCurve = .continuous
            button.clipsToBounds = true
            button.titleLabel?.font = .monospacedDigitSystemFont(ofSize: 14, weight: .semibold)
            button.setTitle(preset.label, for: .normal)
            button.heightAnchor.constraint(equalToConstant: 36).isActive = true
            button.addAction(UIAction { [weak self] _ in
                self?.playbackController.setSpeed(preset.value)
            }, for: .touchUpInside)
            presetButtons.append((preset.value, button))
            presetRow.addArrangedSubview(button)
        }

        let mainStack = UIStackView(arrangedSubviews: [topRow, presetRow])
        mainStack.axis = .vertical
        mainStack.spacing = 14
        mainStack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(mainStack)

        NSLayoutConstraint.activate([
            mainStack.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 16),
            mainStack.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -16),
            mainStack.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 16),
            mainStack.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -16)
        ])
    }

    private func configureStepButton(
        _ button: UIButton,
        symbol: String,
        accessibilityLabel: String,
        action: @escaping () -> Void
    ) {
        var config = UIButton.Configuration.filled()
        config.cornerStyle = .capsule
        config.baseBackgroundColor = UIColor.tertiarySystemFill
        config.baseForegroundColor = ThemeColors.primaryInk
        config.image = UIImage(
            systemName: symbol,
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 17, weight: .medium)
        )
        button.configuration = config
        button.accessibilityLabel = accessibilityLabel
        button.addAction(UIAction { _ in action() }, for: .touchUpInside)
        NSLayoutConstraint.activate([
            button.widthAnchor.constraint(equalToConstant: 44),
            button.heightAnchor.constraint(equalToConstant: 44)
        ])
    }

    private func updateUI(for speed: Double) {
        let formatted = DurationFormatter.formatSpeed(speed)
        readoutButton.setAttributedTitle(
            NSAttributedString(
                string: formatted,
                attributes: [
                    .font: UIFont.monospacedDigitSystemFont(ofSize: 36, weight: .semibold),
                    .foregroundColor: ThemeColors.primaryInk,
                    .kern: -1.2
                ]
            ),
            for: .normal
        )
        readoutButton.accessibilityLabel = "Playback speed, \(formatted)"
        decrementButton.isEnabled = Self.previousStepSpeed(before: speed) != nil
        incrementButton.isEnabled = Self.nextStepSpeed(after: speed) != nil

        for (value, button) in presetButtons {
            let isSelected = abs(speed - value) < 0.01
            button.backgroundColor = isSelected ? ThemeColors.invertedBackground : UIColor.tertiarySystemFill
            button.setTitleColor(isSelected ? ThemeColors.invertedInk : ThemeColors.primaryInk, for: .normal)
            button.titleLabel?.font = .monospacedDigitSystemFont(
                ofSize: 14,
                weight: isSelected ? .bold : .semibold
            )
        }
    }
}
