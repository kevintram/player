import UIKit

final class ToastView: UIView {
    @MainActor private static weak var activeToast: ToastView?

    private let glassView: UIVisualEffectView
    private let badgeView = UIView()
    private let iconView = UIImageView()
    private let label = UILabel()
    private var dismissTask: Task<Void, Never>?

    init(message: String) {
        self.glassView = GlassFactory.makeGlassView(style: .regular)
        super.init(frame: .zero)
        setup(message: message)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setup(message: String) {
        isUserInteractionEnabled = false

        glassView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(glassView)

        badgeView.backgroundColor = ThemeColors.invertedBackground
        badgeView.layer.cornerRadius = 10
        badgeView.translatesAutoresizingMaskIntoConstraints = false

        let checkConfig = UIImage.SymbolConfiguration(pointSize: 10, weight: .bold)
        iconView.image = UIImage(systemName: "checkmark", withConfiguration: checkConfig)
        iconView.tintColor = ThemeColors.invertedInk
        iconView.translatesAutoresizingMaskIntoConstraints = false
        badgeView.addSubview(iconView)

        label.text = message
        label.font = UIFontMetrics(forTextStyle: .subheadline).scaledFont(
            for: .systemFont(ofSize: 15, weight: .semibold)
        )
        label.adjustsFontForContentSizeCategory = true
        label.textColor = ThemeColors.primaryInk
        label.numberOfLines = 1
        label.translatesAutoresizingMaskIntoConstraints = false

        let stack = UIStackView(arrangedSubviews: [badgeView, label])
        stack.axis = .horizontal
        stack.alignment = .center
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        glassView.contentView.addSubview(stack)

        NSLayoutConstraint.activate([
            glassView.topAnchor.constraint(equalTo: topAnchor),
            glassView.leadingAnchor.constraint(equalTo: leadingAnchor),
            glassView.trailingAnchor.constraint(equalTo: trailingAnchor),
            glassView.bottomAnchor.constraint(equalTo: bottomAnchor),
            glassView.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),

            badgeView.widthAnchor.constraint(equalToConstant: 20),
            badgeView.heightAnchor.constraint(equalToConstant: 20),
            iconView.centerXAnchor.constraint(equalTo: badgeView.centerXAnchor),
            iconView.centerYAnchor.constraint(equalTo: badgeView.centerYAnchor),

            stack.leadingAnchor.constraint(equalTo: glassView.contentView.leadingAnchor, constant: 14),
            stack.trailingAnchor.constraint(equalTo: glassView.contentView.trailingAnchor, constant: -16),
            stack.topAnchor.constraint(equalTo: glassView.contentView.topAnchor, constant: 10),
            stack.bottomAnchor.constraint(equalTo: glassView.contentView.bottomAnchor, constant: -10)
        ])
    }

    @MainActor
    static func show(
        message: String,
        in container: UIView,
        above anchor: NSLayoutYAxisAnchor? = nil,
        bottomOffset: CGFloat = 14
    ) {
        if let existing = activeToast {
            existing.dismissTask?.cancel()
            existing.removeFromSuperview()
            activeToast = nil
        }

        let toast = ToastView(message: message)
        activeToast = toast
        toast.translatesAutoresizingMaskIntoConstraints = false
        toast.alpha = 0
        toast.transform = CGAffineTransform(translationX: 0, y: 12)
        container.addSubview(toast)

        let targetAnchor = anchor ?? container.safeAreaLayoutGuide.bottomAnchor
        NSLayoutConstraint.activate([
            toast.centerXAnchor.constraint(equalTo: container.centerXAnchor),
            toast.leadingAnchor.constraint(greaterThanOrEqualTo: container.leadingAnchor, constant: 20),
            toast.trailingAnchor.constraint(lessThanOrEqualTo: container.trailingAnchor, constant: -20),
            toast.bottomAnchor.constraint(equalTo: targetAnchor, constant: -bottomOffset)
        ])

        UIAccessibility.post(notification: .announcement, argument: message)

        UIView.animate(withDuration: 0.28, delay: 0, usingSpringWithDamping: 0.85, initialSpringVelocity: 0.4) {
            toast.alpha = 1
            toast.transform = .identity
        }

        toast.dismissTask = Task { @MainActor [weak toast] in
            try? await Task.sleep(for: .seconds(2.2))
            guard !Task.isCancelled, let toast else { return }
            UIView.animate(withDuration: 0.25, animations: {
                toast.alpha = 0
                toast.transform = CGAffineTransform(translationX: 0, y: 8)
            }, completion: { _ in
                toast.removeFromSuperview()
                if activeToast === toast {
                    activeToast = nil
                }
            })
        }
    }
}
