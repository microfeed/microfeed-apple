import SwiftUI
import WebKit
import MicrofeedCore

struct ItemBody: View {
    let item: FeedItem
    @Environment(\.colorScheme) private var scheme
    @State private var height: CGFloat = 80
    var body: some View {
        OfflineHTML(html: item.contentHTML.isEmpty ? "<p>\(item.contentText.htmlEscaped.replacingOccurrences(of: "\n", with: "<br>"))</p>" : item.contentHTML, dark: scheme == .dark, height: $height)
            .frame(height: height).accessibilityLabel(item.contentText)
    }
}

private struct OfflineHTML: UIViewRepresentable {
    let html: String
    let dark: Bool
    @Binding var height: CGFloat
    @Environment(\.openURL) private var openURL
    func makeCoordinator() -> Coordinator { Coordinator(height: $height, openURL: openURL) }
    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration(); config.websiteDataStore = .nonPersistent()
        config.defaultWebpagePreferences.allowsContentJavaScript = false
        let view = WKWebView(frame: .zero, configuration: config)
        view.isOpaque = false; view.backgroundColor = .clear; view.scrollView.isScrollEnabled = false
        view.navigationDelegate = context.coordinator; return view
    }
    func updateUIView(_ view: WKWebView, context: Context) {
        context.coordinator.openURL = openURL
        let key = "\(dark)-\(html)"
        guard context.coordinator.loaded != key else { return }; context.coordinator.loaded = key
        view.loadHTMLString("""
        <!doctype html><html><head><meta name="viewport" content="width=device-width,initial-scale=1"><meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'none'; style-src 'unsafe-inline'; img-src 'none'; media-src 'none'; frame-src 'none'; form-action 'none'; base-uri 'none'"><style>
        :root{color-scheme:\(dark ? "dark" : "light")}*{box-sizing:border-box}html,body{margin:0;padding:0;background:transparent;overflow-wrap:anywhere}body{font:17px -apple-system;color:\(dark ? "#e8edf1" : "#343a40");line-height:1.65}p:first-child{margin-top:0}p:last-child{margin-bottom:0}a{color:\(dark ? "#58c7f3" : "#087fae")}pre{white-space:pre-wrap;background:\(dark ? "#242930" : "#f1f4f7");padding:12px;border-radius:10px}blockquote{margin:12px 0;border-left:3px solid #19aee8;padding-left:16px;color:\(dark ? "#b3bdc5" : "#68717c")}img,video,audio,iframe,object,embed,form,script{display:none!important}table{max-width:100%;border-collapse:collapse}td,th{border:1px solid #8895a340;padding:6px}h1,h2,h3{line-height:1.25}code{font-size:0.9em}
        </style></head><body>\(html)</body></html>
        """, baseURL: nil)
    }
    final class Coordinator: NSObject, WKNavigationDelegate {
        var loaded = ""
        var height: Binding<CGFloat>
        var openURL: OpenURLAction
        init(height: Binding<CGFloat>, openURL: OpenURLAction) { self.height = height; self.openURL = openURL }
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            webView.evaluateJavaScript("document.body.getBoundingClientRect().height") { [weak self] result, _ in
                guard let number = result as? Double else { return }; self?.height.wrappedValue = max(30, ceil(number))
            }
        }
        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            if action.navigationType == .linkActivated {
                if let url = action.request.url, ["https", "http", "mailto"].contains(url.scheme?.lowercased()) { openURL(url) }
                decisionHandler(.cancel)
            } else if action.request.url?.scheme == "about" { decisionHandler(.allow) }
            else { decisionHandler(.cancel) }
        }
    }
}

@MainActor @Observable
final class RichEditorController {
    weak var webView: WKWebView?
    var initialHTML: String
    var changed = false
    init(html: String) { initialHTML = html }
    func command(_ name: String, value: String? = nil) {
        let argument = (try? JSONSerialization.data(withJSONObject: value.map { [$0] } ?? [], options: [] )).map { String(decoding: $0, as: UTF8.self) } ?? "[]"
        webView?.evaluateJavaScript("document.getElementById('editor').focus();document.execCommand('\(name)',false,(\(argument))[0]??null);send();")
        changed = true
    }
    func html() async throws -> String {
        guard changed, let webView else { return initialHTML }
        guard let result = try await webView.evaluateJavaScript("clean(document.getElementById('editor').innerHTML)") as? String else { throw ClientError.message("Could not read the description. Please try saving again.") }
        return result
    }
}

struct RichEditor: UIViewRepresentable {
    let controller: RichEditorController
    func makeCoordinator() -> Coordinator { Coordinator(controller: controller) }
    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration(); config.websiteDataStore = .nonPersistent()
        config.userContentController.add(context.coordinator, name: "edited")
        let view = WKWebView(frame: .zero, configuration: config); view.isOpaque = false; view.backgroundColor = .clear
        controller.webView = view; view.navigationDelegate = context.coordinator
        let encoded = Data(controller.initialHTML.utf8).base64EncodedString()
        view.loadHTMLString("""
        <!doctype html><html><head><meta name="viewport" content="width=device-width,initial-scale=1,maximum-scale=1"><meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'; script-src 'nonce-mf-editor'; img-src 'none'; form-action 'none'; base-uri 'none'"><style>
        :root{color-scheme:light dark}body{margin:0;font:17px -apple-system;line-height:1.55;background:transparent}#editor{min-height:220px;outline:none;padding:10px 2px;overflow-wrap:anywhere}#editor:empty:before{content:'Write a description…';color:#8b939c;pointer-events:none}a{color:#087fae}img{display:none}blockquote{border-left:3px solid #19aee8;padding-left:12px;margin-left:0}p:first-child{margin-top:0}table{max-width:100%}
        </style></head><body><div id="editor" contenteditable="true" role="textbox" aria-label="Description"></div><script nonce="mf-editor">
        function clean(html){const t=document.createElement('template');t.innerHTML=html;const allowed=new Set('p br b strong i em u ul ol li a blockquote h1 h2 h3 h4 pre code div span sup sub hr img figure figcaption table thead tbody tr td th s del'.split(' '));for(const el of [...t.content.querySelectorAll('*')]){if(!allowed.has(el.localName)){if(['script','style','link','meta','base','form','input','iframe','object','embed','video','audio','source'].includes(el.localName))el.remove();else el.replaceWith(...el.childNodes);continue}for(const attr of [...el.attributes]){const keep=(el.localName==='a'&&attr.name==='href')||(el.localName==='img'&&['src','alt'].includes(attr.name));if(!keep)el.removeAttribute(attr.name)}for(const attr of ['href','src']){if(el.hasAttribute(attr)){try{const u=new URL(el.getAttribute(attr));if(!['https:','http:','mailto:'].includes(u.protocol))el.removeAttribute(attr)}catch{el.removeAttribute(attr)}}}}return t.innerHTML}
        const editor=document.getElementById('editor');editor.innerHTML=clean(new TextDecoder().decode(Uint8Array.from(atob('\(encoded)'),c=>c.charCodeAt(0))));
        function send(){window.webkit.messageHandlers.edited.postMessage(true)}
        editor.addEventListener('input',send);
        document.addEventListener('click',e=>{if(e.target.closest('a'))e.preventDefault()});
        editor.addEventListener('paste', event => {
          event.preventDefault();
          const text = event.clipboardData?.getData('text/plain').replace(/\\r\\n?/g, '\\n');
          if (text && document.execCommand('insertText', false, text)) send();
        });
        </script></body></html>
        """, baseURL: nil)
        return view
    }
    func updateUIView(_ view: WKWebView, context: Context) {}
    static func dismantleUIView(_ view: WKWebView, coordinator: Coordinator) { view.configuration.userContentController.removeScriptMessageHandler(forName: "edited"); view.navigationDelegate = nil }
    final class Coordinator: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
        let controller: RichEditorController
        init(controller: RichEditorController) { self.controller = controller }
        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) { controller.changed = true }
        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            decisionHandler(action.request.url?.scheme == "about" ? .allow : .cancel)
        }
    }
}
