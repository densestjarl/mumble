// Copyright (C) 2026 Stephan Eichmeier, DL4STE
// SPDX-License-Identifier: BSD-3-Clause

import MumbleKit
import SwiftData
import SwiftUI

@main
struct NobleChatApp: App {
    @State private var model = AppModel.shared
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(model)
                .task { model.appLaunched() }
                .onChange(of: scenePhase) { _, phase in
                    // "Inactive" (Control Center, app switcher) does not count.
                    if phase != .inactive { model.scenePhaseChanged(isActive: phase == .active) }
                }
                .onOpenURL { url in
                    do {
                        let link = try MumbleURL(validating: url.absoluteString)
                        model.inviteRequest = AppModel.InviteRequest(link: link)
                    } catch {
                        model.linkError = error.localizedDescription
                    }
                }
                .alert("Link not usable",
                       isPresented: Binding(get: { model.linkError != nil && model.trustRequest == nil }, set: { if !$0 { model.linkError = nil } })) {
                    Button("OK", role: .cancel) { model.linkError = nil }
                } message: {
                    Text(model.linkError ?? "")
                }
        }
        .modelContainer(for: FavoriteServer.self)
    }
}

/// Server list or server view, depending on the connection state.
struct RootView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        // Keep the certificate alert on a stable presenter. Starting TLS
        // from a dismissing sheet can swallow the alert and stall login.
        ZStack {
            Group {
                if model.isSessionActive {
                    NavigationStack { ServerView() }
                } else {
                    NavigationStack { ServerListView() }
                }
            }
            .allowsHitTesting(model.inviteRequest == nil)
            .accessibilityHidden(model.inviteRequest != nil)
            if let request = model.inviteRequest, model.trustRequest == nil {
                JoinInviteView(invite: request.link).id(request.id)
            }
        }
        .alert(
            trustTitle,
            isPresented: Binding(
                get: { model.trustRequest != nil },
                // Both buttons answer the question themselves; setting this to
                // false before the button action must not overtake "Trust".
                set: { _ in }
            ),
            presenting: model.trustRequest
        ) { _ in
            Button("Trust") { model.answerTrust(true) }
            Button("Cancel", role: .cancel) { model.answerTrust(false) }
        } message: { request in
            Text(Self.trustMessage(for: request))
        }
    }

    private var trustTitle: String {
        model.trustRequest?.previousFingerprint == nil
            ? String(localized: "Unknown Server Certificate")
            : String(localized: "Server Certificate Changed")
    }

    private static func trustMessage(for request: AppModel.TrustRequest) -> String {
        let chain = request.chain
        var lines = ["\(chain.host):\(chain.port)"]
        if let reason = chain.systemTrustError {
            lines.append(reason)
        }
        lines.append("SHA-256:\n\(chain.sha256Fingerprint ?? "?")")
        lines.append("SHA-1:\n\(chain.sha1Fingerprint ?? "?")")
        if let previous = request.previousFingerprint {
            lines.append(String(localized: "Previously stored (SHA-256):\n\(previous)"))
        }
        lines.append(String(localized: "The decision is saved for this server."))
        return lines.joined(separator: "\n\n")
    }
}
