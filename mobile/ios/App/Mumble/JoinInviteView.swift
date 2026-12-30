// SPDX-License-Identifier: BSD-3-Clause

import MumbleKit
import SwiftData
import SwiftUI

struct JoinInviteView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.modelContext) private var context
    @Query private var favorites: [FavoriteServer]
    let invite: MumbleURL
    @State private var username: String
    @State private var password = ""
    @State private var useInvitePassword = true
    @State private var save = false
    @State private var useSaved = false
    @State private var saveError: String?

    init(invite: MumbleURL) {
        self.invite = invite
        _username = State(initialValue: invite.username ?? "")
    }

    private var matchingServer: FavoriteServer? {
        favorites.first {
            $0.address == invite.address && $0.username == username.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    private var favorite: ServerFavorite {
        var favorite = ServerFavorite(url: invite)
        favorite.username = username
        // An explicitly confirmed root invite differs from a manually
        // added server with no preferred channel.
        favorite.channelPath = invite.channelPath
        if useSaved, let existing = matchingServer {
            favorite.certificateHash = existing.certificateHash
            favorite.accessTokens = existing.value.accessTokens
        }
        return favorite.normalized()
    }

    private var reuseConnection: Bool {
        model.connectionState == .connected && model.connectedAddress == invite.address
            && model.currentUserName == favorite.username
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if let title = invite.title { Text(verbatim: title).font(.title3.bold()) }
                    Label {
                        Text(verbatim: invite.address.description).textSelection(.enabled)
                    } icon: { Image(systemName: "server.rack") }
                    if invite.channelPath.isEmpty {
                        Label("Root channel", systemImage: "number")
                    } else {
                        Label(invite.channelPath.joined(separator: " › "), systemImage: "number")
                    }
                } header: {
                    Text("Check the server address")
                }

                Section {
                    TextField("User Name", text: $username)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    if !reuseConnection {
                        if matchingServer != nil {
                            Toggle("Use saved sign-in", isOn: $useSaved)
                        }
                        if !useSaved {
                            if invite.password != nil {
                                Toggle("Use invite password for this session", isOn: $useInvitePassword)
                            }
                            if invite.password == nil || !useInvitePassword {
                                SecureField("Password (Optional)", text: $password)
                            }
                        }
                    }
                    if let existing = matchingServer {
                        if existing.channelPath != invite.channelPath {
                            Toggle("Update saved channel", isOn: $save)
                        }
                    } else {
                        Toggle("Save server and channel", isOn: $save)
                    }
                } footer: {
                    if model.isSessionActive && !reuseConnection {
                        Text("Joining will disconnect you from the current server.")
                    } else if reuseConnection {
                        Text("You’ll stay signed in to this server.")
                    } else {
                        Text("An invite password is used for this session only.")
                    }
                }

                if let error = saveError ?? (username.isEmpty ? nil : favorite.validationError) {
                    Text(verbatim: error).foregroundStyle(.red)
                }
                Section {
                    Button(action: join) {
                        if model.isSessionActive && !reuseConnection {
                            Text("Switch server and join")
                        } else {
                            Text("Join")
                        }
                    }
                    .disabled(!favorite.isValid || favorite.address != invite.address)
                }
            }
            .navigationTitle("Channel invite")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { model.inviteRequest = nil } }
            }
            .onChange(of: username) {
                useSaved = false
                save = false
            }
            .onAppear {
                guard username.isEmpty else { return }
                if model.connectedAddress == invite.address {
                    username = model.currentUserName ?? ""
                } else {
                    username = favorites.first { $0.address == invite.address }?.username ?? ""
                }
            }
        }
    }

    private func join() {
        let server = favorite
        guard server.isValid, server.address == invite.address else { return }
        let secret: String?
        if useSaved, let existing = matchingServer {
            secret = existing.loadPassword()
        } else if useInvitePassword, let provided = invite.password {
            secret = provided
        } else {
            secret = password
        }
        if save {
            let existing = matchingServer
            let oldPath = existing?.channelPath
            let entry = existing ?? FavoriteServer(server)
            entry.channelPath = server.channelPath
            if existing == nil { context.insert(entry) }
            do {
                try context.save()
            } catch {
                if existing == nil { context.delete(entry) } else { entry.channelPath = oldPath }
                saveError = error.localizedDescription
                return
            }
        }
        model.inviteRequest = nil
        model.acceptInvite(server, password: secret)
    }
}

struct ChannelJoinStatus: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        VStack(spacing: 8) {
            if let error = model.channelJoinError {
                Label(error, systemImage: "mic.slash.fill").font(.subheadline)
                HStack {
                    Button("Retry") { model.retryChannelJoin() }.buttonStyle(.borderedProminent)
                        .tint(Color("ActionFill"))
                    Button("Disconnect", role: .destructive) { model.disconnect() }.buttonStyle(.bordered)
                }
            } else {
                ProgressView("Joining channel…")
            }
            let title = model.pendingChannel?.joined(separator: " › ") ?? ""
            Text(verbatim: title.isEmpty ? String(localized: "Root channel") : title)
                .font(.caption).lineLimit(2)
        }
        .frame(maxWidth: .infinity).padding(12).background(.bar)
    }
}
