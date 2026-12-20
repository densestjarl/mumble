// SPDX-License-Identifier: BSD-3-Clause

import AVFoundation
import MumbleKit
import SwiftUI

/// A subscription lives only as long as this presentation. Closing the
/// viewer or locking the phone always requires another explicit Watch.
struct ShareViewer: View {
    let share: VideoShare
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var open = true
    @State private var attempt = 0

    private var available: Bool {
        open && phase != .background && model.videoClient(for: share) != nil
    }

    var body: some View {
        NavigationStack {
            ZStack {
                Color.black.ignoresSafeArea()
                if available, let client = model.videoClient(for: share) {
                    LiveShare(client: client, share: share) { attempt += 1 }
                        .id(attempt)
                }
            }
            .navigationTitle(share.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { EncryptedFilesButton() }
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { close() }
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) { ChatVoiceBar() }
        }
        .preferredColorScheme(.dark)
        .onChange(of: available, initial: true) {
            if !available { close() }
        }
    }

    private func close() {
        guard open else { return }
        open = false
        dismiss()
    }
}

private struct LiveShare: View {
    let client: MumbleClient
    let share: VideoShare
    let retry: () -> Void
    @State private var surface: VideoSurface?
    @State private var waiting = true
    @State private var failed = false

    var body: some View {
        ZStack {
            if let surface {
                ZoomableContent { VideoCanvas(surface: surface) }
                    .accessibilityLabel("Live video")
                    .accessibilityHint("Pinch to zoom. Double-tap to zoom in or reset.")
            }
            if failed {
                ContentUnavailableView {
                    Label("Video unavailable", systemImage: "video.slash")
                } description: {
                    Text("No playable frames arrived. Video reception has stopped.")
                } actions: {
                    Button("Try again", action: retry).buttonStyle(.bordered)
                }
            } else if waiting {
                ProgressView("Waiting for video…")
                    .padding().background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16))
            }
        }
        .task { await play() }
    }

    private func play() async {
        do {
            let subscription = try await client.watch(share)
            await render(subscription)
            await client.stopWatching(subscription.token)
        } catch is CancellationError {
            return
        } catch {
            // A stopped share or a failed control connection can race presentation.
        }
        if !Task.isCancelled { failed = true }
    }

    private func render(_ subscription: VideoSubscription) async {
        let view = VideoSurface()
        surface = view
        let stream = H264Stream()
        var samples = VideoSamples()
        let renderer = view.display.sampleBufferRenderer
        // A dropped subscription request or undecodable stream should
        // never leave an unattended phone downloading indefinitely.
        let watchdog = Task {
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(400)) } catch { return }
                switch view.monitor.update(displaying: view.isDisplaying) {
                case .displaying: waiting = false
                case .waiting: waiting = true
                case .timedOut:
                    await client.stopWatching(subscription.token)
                    return
                }
            }
        }
        defer {
            watchdog.cancel()
            view.clear()
            surface = nil
        }

        for await frame in subscription.frames {
            guard !Task.isCancelled else { break }
            if renderer.status == .failed || renderer.requiresFlushToResumeDecoding {
                view.clear()
                await stream.reset()
                samples = VideoSamples()
                waiting = true
            }
            guard let sample = await stream.convert(frame), !Task.isCancelled else {
                view.monitor.rejected()
                continue
            }
            guard renderer.isReadyForMoreMediaData, let buffer = samples.make(sample) else {
                view.monitor.rejected()
                // Do not decode a predicted frame against a lost reference.
                await stream.reset()
                continue
            }
            view.enqueue(buffer)
            if waiting && view.isDisplaying { waiting = false }
        }
    }
}

private final class VideoSurface: UIView {
    override class var layerClass: AnyClass { AVSampleBufferDisplayLayer.self }
    var display: AVSampleBufferDisplayLayer { layer as! AVSampleBufferDisplayLayer }

    var monitor = VideoDisplayMonitor()
    private var hasSample = false

    var isDisplaying: Bool {
        let renderer = display.sampleBufferRenderer
        guard hasSample, renderer.status != .failed, !renderer.requiresFlushToResumeDecoding else { return false }
        if #available(iOS 17.4, *) { return display.isReadyForDisplay }
        return renderer.status == .rendering
    }

    func enqueue(_ buffer: CMSampleBuffer) {
        display.sampleBufferRenderer.enqueue(buffer)
        hasSample = true
        monitor.enqueued()
    }

    func clear() {
        hasSample = false
        display.sampleBufferRenderer.flush(removingDisplayedImage: true, completionHandler: nil)
    }
}

private struct VideoCanvas: UIViewRepresentable {
    let surface: VideoSurface

    func makeUIView(context: Context) -> VideoSurface {
        surface.display.videoGravity = .resizeAspect
        return surface
    }

    func updateUIView(_ view: VideoSurface, context: Context) {}

    static func dismantleUIView(_ view: VideoSurface, coordinator: ()) {
        view.clear()
    }
}
