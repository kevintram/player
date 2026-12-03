import UIKit

enum ImportErrorAlert {
    struct Content: Equatable, Sendable {
        let title: String
        let message: String
    }

    static func content(for failures: [ImportFailure]) -> Content? {
        guard !failures.isEmpty else { return nil }
        if failures.count == 1, let first = failures.first {
            return Content(
                title: "Can’t Import “\(first.filename)”",
                message: first.reason.userMessage
            )
        }

        let maxListed = 8
        var lines = failures.prefix(maxListed).map(\.filename)
        let remaining = failures.count - maxListed
        if remaining > 0 {
            lines.append("and \(remaining) more.")
        }
        return Content(
            title: "Couldn’t Import \(failures.count) Files",
            message: lines.joined(separator: "\n")
        )
    }

    @MainActor
    static func present(for failures: [ImportFailure], from presenter: UIViewController) {
        guard let content = content(for: failures) else { return }
        present(content: content, from: presenter)
    }

    @MainActor
    private static func present(content: Content, from presenter: UIViewController) {
        let target = topMostController(from: presenter)

        // If a picker/sheet is currently dismissing or presenting, wait for its transition to finish so the alert is never dropped.
        if let presented = target.presentedViewController, presented.isBeingDismissed {
            if let coordinator = presented.transitionCoordinator {
                coordinator.animate(alongsideTransition: nil) { _ in
                    present(content: content, from: presenter)
                }
            } else {
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(200))
                    present(content: content, from: presenter)
                }
            }
            return
        }

        if target.isBeingPresented || target.isBeingDismissed {
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(200))
                present(content: content, from: presenter)
            }
            return
        }

        let alert = UIAlertController(title: content.title, message: content.message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        target.present(alert, animated: true)
    }

    @MainActor
    private static func topMostController(from root: UIViewController) -> UIViewController {
        var current = root
        while let presented = current.presentedViewController, !presented.isBeingDismissed {
            current = presented
        }
        return current
    }
}
