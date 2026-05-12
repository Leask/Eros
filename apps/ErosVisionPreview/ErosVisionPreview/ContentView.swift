import SwiftUI

struct ContentView: View {
    @EnvironmentObject private var appModel: AppModel
    @State private var activeProjectedVideoURL: URL?
    @State private var isScrubbing = false
    @State private var scrubTimeS = 0.0

    let renderControl: RenderControl

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            header
            sourcePanel(videoURL: videoURLBinding)
            depthTrackPanel(videoURL: depthTrackURLBinding)
            playbackPanel
            projectedPlayerPanel(videoURL: projectedVideoURLBinding)
            if let activeProjectedVideoURL {
                embeddedProjectedPlayer(url: activeProjectedVideoURL)
            }

            VStack(alignment: .leading, spacing: 14) {
                Toggle("Adjusted", isOn: showAdjustedBinding)
                    .toggleStyle(.switch)
                Toggle("Dynamic Depth", isOn: dynamicDepthEnabledBinding)
                    .toggleStyle(.switch)

                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("Manual Trim")
                        Spacer()
                        Text("\(appModel.offsetPx, specifier: "%.1f") px")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                    Slider(value: offsetBinding,
                           in: appModel.offsetRange,
                           step: 1.0)
                }

                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("Depth Scale")
                        Spacer()
                        Text(
                            "\(appModel.dynamicDepthScalePx, specifier: "%.1f") px"
                        )
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                    }
                    Slider(
                        value: dynamicDepthScaleBinding,
                        in: -256.0...256.0,
                        step: 1.0
                    )
                }

                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("Auto Gain")
                        Spacer()
                        Text(
                            "\(appModel.dynamicDepthGain, specifier: "%.2f")x"
                        )
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                    }
                    Slider(
                        value: dynamicDepthGainBinding,
                        in: 0.0...3.0,
                        step: 0.05
                    )
                }

                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("Neutral")
                        Spacer()
                        Text(
                            "\(appModel.dynamicDepthNeutral, specifier: "%.2f")"
                        )
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                    }
                    Slider(
                        value: dynamicDepthNeutralBinding,
                        in: 0.0...1.0,
                        step: 0.01
                    )
                }

                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("Radius")
                        Spacer()
                        Text(
                            "\(appModel.projectionRadiusMeters, specifier: "%.1f") m"
                        )
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                    }
                    Slider(value: radiusBinding, in: 4.0...24.0, step: 0.5)
                }
            }

            ToggleImmersiveSpaceButton()

            Spacer(minLength: 0)
        }
        .padding(28)
        .frame(minWidth: 420, idealWidth: 500, minHeight: 460)
        .onAppear {
            appModel.sync(to: renderControl)
        }
        .onChange(of: appModel.offsetPx) {
            appModel.sync(to: renderControl)
        }
        .onChange(of: appModel.showAdjusted) {
            appModel.sync(to: renderControl)
        }
        .onChange(of: appModel.projectionRadiusMeters) {
            appModel.sync(to: renderControl)
        }
        .onChange(of: appModel.videoRevision) {
            appModel.sync(to: renderControl)
        }
        .onChange(of: appModel.depthTrackRevision) {
            appModel.sync(to: renderControl)
        }
        .onChange(of: appModel.dynamicDepthEnabled) {
            appModel.sync(to: renderControl)
        }
        .onChange(of: appModel.dynamicDepthScalePx) {
            appModel.sync(to: renderControl)
        }
        .onChange(of: appModel.dynamicDepthGain) {
            appModel.sync(to: renderControl)
        }
        .onChange(of: appModel.dynamicDepthNeutral) {
            appModel.sync(to: renderControl)
        }
        .onChange(of: appModel.playbackPaused) {
            appModel.sync(to: renderControl)
        }
        .onChange(of: appModel.seekRevision) {
            appModel.sync(to: renderControl)
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Eros Stereo Preview")
                .font(.title2)
                .fontWeight(.semibold)

            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 6) {
                GridRow {
                    Text("Projection").foregroundStyle(.secondary)
                    Text("SBS 180")
                }
                GridRow {
                    Text("Source").foregroundStyle(.secondary)
                    Text(appModel.activeVideoURLString)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                GridRow {
                    Text("Eye").foregroundStyle(.secondary)
                    Text(
                        "\(Int(appModel.eyeWidthPx)) x " +
                        "\(Int(appModel.eyeHeightPx))"
                    )
                        .monospacedDigit()
                }
            }
            .font(.callout)
        }
    }

    private func sourcePanel(videoURL: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("SBS 180 Renderer")
                .font(.headline)

            HStack(spacing: 10) {
                TextField("Video URL", text: videoURL)
                    .textFieldStyle(.roundedBorder)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)

                Button {
                    appModel.applyVideoURL()
                    appModel.sync(to: renderControl)
                } label: {
                    Label("Load", systemImage: "arrow.clockwise")
                }
                .help("Reload remote video")
            }
        }
    }

    private func depthTrackPanel(videoURL: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Depth Track")
                .font(.headline)

            HStack(spacing: 10) {
                TextField("Depth JSONL URL", text: videoURL)
                    .textFieldStyle(.roundedBorder)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)

                Button {
                    Task {
                        await appModel.loadDepthTrack()
                        appModel.sync(to: renderControl)
                    }
                } label: {
                    Label("Load", systemImage: "waveform.path.ecg")
                }
                .disabled(appModel.isLoadingDepthTrack)
                .help("Load remote depth track")
            }

            Text(appModel.depthTrackStatus)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var playbackPanel: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Playback")
                    .font(.headline)
                Button {
                    appModel.togglePlaybackPaused()
                    appModel.sync(to: renderControl)
                } label: {
                    Label(
                        appModel.playbackPaused ? "Play" : "Pause",
                        systemImage: appModel.playbackPaused ?
                            "play.fill" : "pause.fill"
                    )
                }
                .help(appModel.playbackPaused ? "Resume video" : "Pause video")
                Spacer()
                Text(playbackRangeText)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }

            Slider(
                value: playbackSliderBinding,
                in: 0.0...max(1.0, appModel.playbackDurationS),
                onEditingChanged: handlePlaybackEditing
            )
            .disabled(appModel.playbackDurationS <= 0.0)
        }
    }

    private func projectedPlayerPanel(videoURL: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("AVKit Projected Player")
                .font(.headline)

            HStack(spacing: 10) {
                TextField("APMP video URL", text: videoURL)
                    .textFieldStyle(.roundedBorder)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)

                Button {
                    print("ErosDebug: AVKit play tapped")
                    appModel.saveProjectedVideoURL()
                    activeProjectedVideoURL = appModel.projectedVideoURL
                } label: {
                    Label("Play", systemImage: "play.rectangle")
                }
                .help("Open with AVKit system player")
            }
        }
    }

    private func embeddedProjectedPlayer(url: URL) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("System Player")
                    .font(.headline)
                Spacer()
                Button {
                    activeProjectedVideoURL = nil
                } label: {
                    Label("Close", systemImage: "xmark.circle")
                }
                .help("Close AVKit player")
            }

            SystemProjectedPlayerView(url: url)
                .frame(height: 280)
                .clipShape(RoundedRectangle(cornerRadius: 8))
        }
    }

    private var showAdjustedBinding: Binding<Bool> {
        Binding(
            get: { appModel.showAdjusted },
            set: { appModel.showAdjusted = $0 }
        )
    }

    private var offsetBinding: Binding<Double> {
        Binding(
            get: { Double(appModel.offsetPx) },
            set: { appModel.offsetPx = Float($0) }
        )
    }

    private var dynamicDepthEnabledBinding: Binding<Bool> {
        Binding(
            get: { appModel.dynamicDepthEnabled },
            set: { appModel.dynamicDepthEnabled = $0 }
        )
    }

    private var dynamicDepthScaleBinding: Binding<Double> {
        Binding(
            get: { Double(appModel.dynamicDepthScalePx) },
            set: { appModel.dynamicDepthScalePx = Float($0) }
        )
    }

    private var dynamicDepthGainBinding: Binding<Double> {
        Binding(
            get: { Double(appModel.dynamicDepthGain) },
            set: { appModel.dynamicDepthGain = Float($0) }
        )
    }

    private var dynamicDepthNeutralBinding: Binding<Double> {
        Binding(
            get: { Double(appModel.dynamicDepthNeutral) },
            set: { appModel.dynamicDepthNeutral = Float($0) }
        )
    }

    private var playbackSliderBinding: Binding<Double> {
        Binding(
            get: {
                isScrubbing ? scrubTimeS : appModel.playbackTimeS
            },
            set: { value in
                scrubTimeS = value
            }
        )
    }

    private var playbackRangeText: String {
        let current = isScrubbing ? scrubTimeS : appModel.playbackTimeS
        return "\(Self.formatTime(current)) / " +
            "\(Self.formatTime(appModel.playbackDurationS))"
    }

    private func handlePlaybackEditing(_ editing: Bool) {
        if editing {
            if !isScrubbing {
                scrubTimeS = appModel.playbackTimeS
            }
            isScrubbing = true
            return
        }

        isScrubbing = false
        appModel.requestSeek(to: scrubTimeS)
        appModel.sync(to: renderControl)
    }

    private static func formatTime(_ timeS: Double) -> String {
        guard timeS.isFinite, timeS > 0.0 else {
            return "00:00"
        }
        let totalSeconds = Int(timeS.rounded())
        let minutes = totalSeconds / 60
        let seconds = totalSeconds % 60
        return String(format: "%02d:%02d", minutes, seconds)
    }

    private var radiusBinding: Binding<Double> {
        Binding(
            get: { Double(appModel.projectionRadiusMeters) },
            set: { appModel.projectionRadiusMeters = Float($0) }
        )
    }

    private var videoURLBinding: Binding<String> {
        Binding(
            get: { appModel.videoURLText },
            set: { appModel.videoURLText = $0 }
        )
    }

    private var depthTrackURLBinding: Binding<String> {
        Binding(
            get: { appModel.depthTrackURLText },
            set: { appModel.depthTrackURLText = $0 }
        )
    }

    private var projectedVideoURLBinding: Binding<String> {
        Binding(
            get: { appModel.projectedVideoURLText },
            set: { appModel.projectedVideoURLText = $0 }
        )
    }
}

#Preview {
    let appModel = AppModel()
    let control = RenderControl()
    ContentView(renderControl: control)
        .environmentObject(appModel)
}
