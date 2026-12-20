// Copyright (C) 2026 Stephan Eichmeier, DL4STE
// SPDX-License-Identifier: BSD-3-Clause

import MumbleKit
import SwiftUI

/// Transmit bar at the bottom: mode, level, push-to-talk button, mute/deafen.
struct TransmitPanel: View {
    @Environment(AppModel.self) private var model
    @AppStorage(AppSettings.Key.transmitMode) private var transmitMode = AppSettings.Default.transmitMode
    @AppStorage(AppSettings.Key.vadThreshold) private var vadThreshold = AppSettings.Default.vadThreshold

    var body: some View {
        VStack(spacing: 12) {
            Picker("Transmit Mode", selection: $transmitMode) {
                Text("PTT").tag(TransmitMode.pushToTalk.rawValue)
                Text("Voice").tag(TransmitMode.voiceActivation.rawValue)
                Text("Continuous").tag(TransmitMode.continuous.rawValue)
            }
            .pickerStyle(.segmented)
            .onChange(of: transmitMode) { model.settingsChanged() }

            LevelMeter(level: model.inputLevel,
                       threshold: transmitMode == TransmitMode.voiceActivation.rawValue ? Float(vadThreshold) : nil,
                       active: model.isTransmitting)

            HStack(spacing: 16) {
                ToggleIconButton(isOn: model.isSelfMuted, on: "mic.slash.fill", off: "mic.fill",
                                 label: model.isSelfMuted ? String(localized: "Unmute") : String(localized: "Mute")) { model.toggleSelfMute() }
                PushToTalkButton(isPushToTalk: transmitMode == TransmitMode.pushToTalk.rawValue)
                ToggleIconButton(isOn: model.isSelfDeafened, on: "speaker.slash.fill", off: "speaker.wave.2.fill",
                                 label: model.isSelfDeafened ? String(localized: "Undeafen") : String(localized: "Deafen")) { model.toggleSelfDeaf() }
            }
            if !model.microphoneAvailable {
                Text("Microphone not available – receive only")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding()
        .background(.bar)
    }
}

/// The voice destination stays visible even in a private text conversation.
struct ChatVoiceBar: View {
    @Environment(AppModel.self) private var model
    @AppStorage(AppSettings.Key.transmitMode) private var mode = AppSettings.Default.transmitMode

    var body: some View {
        if model.connectionState == .connected, model.pendingChannel != nil {
            ChannelJoinStatus()
        } else if model.connectionState == .connected {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Voice: \(model.currentChannelTitle)")
                        .font(.subheadline.weight(.semibold)).lineLimit(1)
                    let speakers = model.server.talkingUsers.map(\.name)
                    if !speakers.isEmpty {
                        Label(speakers.joined(separator: ", "), systemImage: "waveform")
                            .foregroundStyle(.tint).lineLimit(1).font(.caption)
                    } else {
                        Text(status).font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 0)
                Button { model.toggleSelfMute() } label: {
                    Image(systemName: model.isSelfMuted ? "mic.slash.fill" : "mic.fill")
                        .frame(width: 44, height: 44)
                        .background(Color.secondary.opacity(0.10), in: Circle())
                        .foregroundStyle(model.isSelfMuted ? Color.red : .primary)
                }
                .accessibilityLabel(model.isSelfMuted ? Text("Unmute") : Text("Mute"))
                PushToTalkButton(isPushToTalk: mode == TransmitMode.pushToTalk.rawValue, compact: true)
            }
            .padding(.horizontal, 12).padding(.vertical, 6)
            .background(.bar)
        } else {
            Label("Reconnecting…", systemImage: "antenna.radiowaves.left.and.right.slash")
                .font(.subheadline).frame(maxWidth: .infinity).padding(10).background(.bar)
        }
    }

    private var status: String {
        if !model.microphoneAvailable { return String(localized: "Receive only") }
        if model.isSelfMuted { return String(localized: "Muted") }
        return switch AppSettings.transmitMode {
        case .continuous: String(localized: "Continuous")
        case .voiceActivation: String(localized: "Voice activation")
        case .pushToTalk: String(localized: "Push to Talk")
        }
    }
}

private struct PushToTalkButton: View {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase
    @State private var owner = UUID()
    @GestureState private var holding = false
    let isPushToTalk: Bool
    var compact = false

    var body: some View {
        let enabled = model.microphoneAvailable && !model.isSelfMuted && !model.isAudioSuspended
        let active = isPushToTalk && enabled
        let tint = model.isTransmitting ? Color.red : (active ? .accentColor : Color.secondary)
        let layout = compact ? AnyLayout(HStackLayout(spacing: 5)) : AnyLayout(VStackLayout(spacing: 4))
        layout {
            Image(systemName: model.isTransmitting ? "waveform" : "mic.fill")
                .font(.system(size: compact ? 17 : 34, weight: .semibold))
                .symbolEffect(.variableColor.iterative, isActive: model.isTransmitting)
            Text(caption(isPTT: isPushToTalk))
                .font(.caption.weight(.semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .foregroundStyle(tint)
        .frame(width: compact ? 108 : 120, height: compact ? 44 : 120)
        .background(tint.opacity(0.17), in: Capsule())
        .overlay(Capsule().stroke(tint.opacity(0.45)))
        .scaleEffect(model.isPushToTalkPressed ? 0.94 : 1)
        .animation(.easeOut(duration: 0.1), value: model.isPushToTalkPressed)
        .contentShape(Capsule())
        // GestureState resets even on cancellation, when onEnded is skipped.
        .gesture(DragGesture(minimumDistance: 0).updating($holding) { _, held, _ in held = true })
        .onChange(of: holding) { _, down in
            if !down || (active && scenePhase == .active) { model.setScreenPressed(down, owner: owner) }
        }
        .onChange(of: active) { if !active { model.setScreenPressed(false, owner: owner) } }
        .onChange(of: scenePhase) { if scenePhase != .active { model.setScreenPressed(false, owner: owner) } }
        .onDisappear { model.setScreenPressed(false, owner: owner) }
        .sensoryFeedback(.impact, trigger: model.isPushToTalkPressed)
        .accessibilityElement()
        .accessibilityLabel("Push to Talk")
        .accessibilityValue(model.isTransmitting ? Text("transmitting") : Text("off"))
        .accessibilityHint(isPushToTalk ? Text("Double-tap and hold to talk") : Text("Shows whether transmitting"))
        .accessibilityAddTraits(.isButton)
    }

    private func caption(isPTT: Bool) -> String {
        if model.isSelfMuted { return String(localized: "Muted") }
        if model.isTransmitting { return String(localized: "Transmitting") }
        return isPTT ? String(localized: "Hold") : String(localized: "Ready")
    }
}

private struct ToggleIconButton: View {
    let isOn: Bool
    let on: String
    let off: String
    let label: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: isOn ? on : off)
                    .font(.title2)
                    .frame(width: 56, height: 56)
                    .background(Circle().fill(isOn ? Color.red.opacity(0.2) : Color.secondary.opacity(0.15)))
                    .foregroundStyle(isOn ? .red : .primary)
                Text(label).font(.caption2)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}

/// Level meter from -60 to 0 dBFS, optionally with the voice activation
/// threshold.
struct LevelMeter: View {
    let level: Float
    let threshold: Float?
    let active: Bool

    private static let range: ClosedRange<Float> = -60...0

    private static func fraction(_ value: Float) -> CGFloat {
        CGFloat((min(range.upperBound, max(range.lowerBound, value)) - range.lowerBound)
                / (range.upperBound - range.lowerBound))
    }

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.secondary.opacity(0.2))
                Capsule()
                    .fill(active ? Color.red : Color.green)
                    .frame(width: geometry.size.width * Self.fraction(level))
                    .animation(.linear(duration: 0.05), value: level)
                if let threshold {
                    Rectangle()
                        .fill(Color.primary)
                        .frame(width: 2)
                        .offset(x: geometry.size.width * Self.fraction(threshold) - 1)
                }
            }
        }
        .frame(height: 10)
        .accessibilityElement()
        .accessibilityLabel("Microphone Level")
        .accessibilityValue(Text(verbatim: String(format: "%.0f dB", level)))
    }
}
