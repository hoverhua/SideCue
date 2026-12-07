import SwiftUI
import WebKit

struct MobilePrivacyPolicy: View {
    var body: some View {
        Group {
            if let file = Bundle.main.url(forResource: "PrivacyPolicy", withExtension: "html") {
                PolicyDocument(file: file)
            } else {
                ContentUnavailableView("无法读取随附的隐私政策", systemImage: "doc.text")
            }
        }
        .navigationTitle("隐私政策")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct PolicyDocument: UIViewRepresentable {
    let file: URL
    @Environment(\.openURL) private var openURL

    init(file: URL) { self.file = file }

    final class Coordinator: NSObject, WKNavigationDelegate {
        let openURL: OpenURLAction

        init(openURL: OpenURLAction) { self.openURL = openURL }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            if action.navigationType == .linkActivated, let url = action.request.url, url.scheme == "mailto" {
                decisionHandler(.cancel)
                openURL(url)
            } else {
                decisionHandler(action.request.url?.isFileURL == true ? .allow : .cancel)
            }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(openURL: openURL) }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.navigationDelegate = context.coordinator
        view.loadFileURL(file, allowingReadAccessTo: file)
        return view
    }

    func updateUIView(_ view: WKWebView, context: Context) {}
}
