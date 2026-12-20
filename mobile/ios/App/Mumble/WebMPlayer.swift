// SPDX-License-Identifier: BSD-3-Clause

import CoreTransferable
import SwiftUI
import UniformTypeIdentifiers
import WebKit

struct WebMClip: Transferable {
    let data: Data
    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .chatWebM) { $0.data }
            .suggestedFileName("Clip.webm")
    }
}

/// Created only in the user-opened viewer. The only variable content is
/// locally generated base64. Never load the sender's HTML or a remote URL.
struct WebMPlayer: UIViewRepresentable {
    @Environment(\.scenePhase) private var scenePhase
    let data: Data

    final class Coordinator: NSObject, WKNavigationDelegate {
        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
            let local = action.request.url?.absoluteString == "about:blank" && action.targetFrame?.isMainFrame == true
            return local ? .allow : .cancel
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.allowsInlineMediaPlayback = true
        configuration.allowsAirPlayForMediaPlayback = false
        configuration.allowsPictureInPictureMediaPlayback = false
        configuration.mediaTypesRequiringUserActionForPlayback = .all
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.navigationDelegate = context.coordinator
        view.scrollView.isScrollEnabled = false
        let html = """
        <!doctype html><html><head>
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; media-src data:; style-src 'unsafe-inline'; base-uri 'none'; form-action 'none'">
        <meta name="viewport" content="width=device-width,initial-scale=1">
        <style>body {margin:0;background:black}video {width:100vw;height:100vh;object-fit:contain}</style>
        </head><body><video controls muted playsinline preload="metadata" src="data:video/webm;base64,\(data.base64EncodedString())"></video></body></html>
        """
        view.loadHTMLString(html, baseURL: nil)
        return view
    }

    func updateUIView(_ view: WKWebView, context: Context) {
        if scenePhase != .active { view.pauseAllMediaPlayback() }
    }

    static func dismantleUIView(_ view: WKWebView, coordinator: Coordinator) {
        view.pauseAllMediaPlayback()
        view.stopLoading()
        view.navigationDelegate = nil
    }
}
