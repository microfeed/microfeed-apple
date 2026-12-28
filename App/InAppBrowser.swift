import SafariServices
import SwiftUI

struct InAppBrowser: UIViewControllerRepresentable {
    let url: URL
    @Environment(\.dismiss) private var dismiss

    func makeCoordinator() -> Coordinator { Coordinator(dismiss: dismiss) }
    func makeUIViewController(context: Context) -> SFSafariViewController {
        let configuration = SFSafariViewController.Configuration()
        configuration.entersReaderIfAvailable = true
        let browser = SFSafariViewController(url: url, configuration: configuration)
        browser.preferredControlTintColor = Brand.tintColor
        browser.dismissButtonStyle = .done
        browser.delegate = context.coordinator
        browser.view.accessibilityIdentifier = "inAppBrowser"
        return browser
    }
    func updateUIViewController(_ browser: SFSafariViewController, context: Context) {}

    final class Coordinator: NSObject, SFSafariViewControllerDelegate {
        let dismiss: DismissAction
        init(dismiss: DismissAction) { self.dismiss = dismiss }
        func safariViewControllerDidFinish(_ controller: SFSafariViewController) { dismiss() }
    }
}
