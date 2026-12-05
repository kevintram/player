import UIKit

enum ImportErrorAlert {
    struct Content: Equatable, Sendable {
        let title: String
        let message: String
    }

    private static let maxRetryAttempts = 10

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
        present(content: content, from: presenter, attempt: 0)
    }

    @MainActor
    private static func present(content: Content, from presenter: UIViewController, attempt: Int) {
        guard attempt < maxRetryAttempts, presenter.viewIfLoaded?.window != nil else { return }
        let target = topMostController(from: presenter)

        // If a picker/sheet is currently dismissing or presenting, wait for its transition to finish so the alert is never dropped.
        let transitioningController: UIViewController?
        if let presented = target.presentedViewController, presented.isBeingDismissed {
            transitioningController = presented
        } else if target.isBeingPresented || target.isBeingDismissed {
            transitioningController = target
        } else {
            transitioningController = nil
        }

        if let transitioningController {
            if let coordinator = transitioningController.transitionCoordinator {
                coordinator.animate(alongsideTransition: nil) { [weak presenter] _ in
                    guard let presenter else { return }
                    present(content: content, from: presenter, attempt: attempt + 1)
                }
            } else {
                Task { @MainActor [weak presenter] in
                    try? await Task.sleep(for: .milliseconds(200))
                    guard let presenter else { return }
                    present(content: content, from: presenter, attempt: attempt + 1)
                }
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
