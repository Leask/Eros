import SwiftUI

struct ContentView: View {
    @EnvironmentObject private var appModel: AppModel
    @State private var activeProjectedVideoURL: URL?
    @State private var isScrubbing = false
    @State private var scrubTimeS = 0.0

    let renderControl: RenderControl

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            header
            sourcePanel(videoURL: videoURLBinding)
            depthTrackPanel(videoURL: depthTrackURLBinding)
            playbackPanel
            projectedPlayerPanel(videoURL: projectedVideoURLBinding)
            if let activeProjectedVideoURL {
                embeddedProjectedPlayer(url: activeProjectedVideoURL)
            }

            controlPanel

            ToggleImmersiveSpaceButton()
        }
        .padding(24)
        .frame(width: 760, alignment: .topLeading)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear {
            appModel.sync(to: renderControl)
        }
    }

    private var controlPanel: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Stereo Controls")
                .font(.headline)

            HStack(spacing: 18) {
                Toggle("Adjusted", isOn: showAdjustedBinding)
                    .toggleStyle(.switch)
                Toggle("Crosshair", isOn: showCrosshairBinding)
                    .toggleStyle(.switch)
                Toggle("Dynamic Depth", isOn: dynamicDepthEnabledBinding)
                    .toggleStyle(.switch)
            }

            HStack(spacing: 18) {
                Toggle("Feature Align", isOn: featureAlignEnabledBinding)
                    .toggleStyle(.switch)
                Toggle("Disparity Ctrl", isOn: depthFocusEnabledBinding)
                    .toggleStyle(.switch)
                Toggle("Near Pullback", isOn: nearPullbackEnabledBinding)
                    .toggleStyle(.switch)
            }

            LazyVGrid(
                columns: controlColumns,
                alignment: .leading,
                spacing: 12
            ) {
                labeledSlider(
                    title: "Manual Trim",
                    valueText: Self.formatFloat(appModel.offsetPx, "%.1f px"),
                    value: offsetBinding,
                    range: appModel.offsetRange,
                    step: 1.0
                )
                labeledSlider(
                    title: "Correction Gain",
                    valueText: Self.formatFloat(
                        appModel.depthFocusStrength,
                        "%.2fx"
                    ),
                    value: depthFocusStrengthBinding,
                    range: 0.0...1.0,
                    step: 0.05
                )
                labeledSlider(
                    title: "Stereo Retention",
                    valueText: Self.formatFloat(
                        appModel.disparityRetention,
                        "%.2f"
                    ),
                    value: disparityRetentionBinding,
                    range: 0.0...1.0,
                    step: 0.05
                )
                labeledSlider(
                    title: "Comfort Limit",
                    valueText: Self.formatFloat(
                        appModel.disparityComfortDeg,
                        "%.2f deg"
                    ),
                    value: disparityComfortBinding,
                    range: 0.25...2.5,
                    step: 0.05
                )
                labeledSlider(
                    title: "Depth Blend",
                    valueText: Self.formatFloat(
                        appModel.disparityDepthBlend,
                        "%.2f"
                    ),
                    value: disparityDepthBlendBinding,
                    range: 0.0...1.0,
                    step: 0.05
                )
                labeledSlider(
                    title: "Near Percentile",
                    valueText: Self.formatFloat(
                        appModel.disparityNearPercentile,
                        "%.2f"
                    ),
                    value: disparityNearPercentileBinding,
                    range: 0.50...0.98,
                    step: 0.01
                )
                labeledSlider(
                    title: "Feature Gain",
                    valueText: Self.formatFloat(
                        appModel.featureAlignGain,
                        "%.2fx"
                    ),
                    value: featureAlignGainBinding,
                    range: 0.0...2.0,
                    step: 0.05
                )
                labeledSlider(
                    title: "Feature Search",
                    valueText: Self.formatFloat(
                        appModel.featureAlignSearchPx,
                        "%.0f px"
                    ),
                    value: featureAlignSearchBinding,
                    range: 16.0...192.0,
                    step: 4.0
                )
                labeledSlider(
                    title: "Pullback Start",
                    valueText: Self.formatFloat(
                        appModel.nearPullbackStart,
                        "%.2f"
                    ),
                    value: nearPullbackStartBinding,
                    range: 0.5...0.98,
                    step: 0.01
                )
                labeledSlider(
                    title: "Pullback Max",
                    valueText: Self.formatFloat(
                        appModel.nearPullbackMaxMeters,
                        "%.1f m"
                    ),
                    value: nearPullbackMaxBinding,
                    range: 0.0...12.0,
                    step: 0.5
                )
                labeledSlider(
                    title: "Depth Scale",
                    valueText: Self.formatFloat(
                        appModel.dynamicDepthScalePx,
                        "%.1f px"
                    ),
                    value: dynamicDepthScaleBinding,
                    range: -256.0...256.0,
                    step: 1.0
                )
                labeledSlider(
                    title: "Auto Gain",
                    valueText: Self.formatFloat(
                        appModel.dynamicDepthGain,
                        "%.2fx"
                    ),
                    value: dynamicDepthGainBinding,
                    range: 0.0...3.0,
                    step: 0.05
                )
                labeledSlider(
                    title: "Neutral",
                    valueText: Self.formatFloat(
                        appModel.dynamicDepthNeutral,
                        "%.2f"
                    ),
                    value: dynamicDepthNeutralBinding,
                    range: 0.0...1.0,
                    step: 0.01
                )
                labeledSlider(
                    title: "Radius",
                    valueText: Self.formatFloat(
                        appModel.projectionRadiusMeters,
                        "%.1f m"
                    ),
                    value: radiusBinding,
                    range: 4.0...24.0,
                    step: 0.5
                )
            }
        }
    }

    private var controlColumns: [GridItem] {
        [
            GridItem(.flexible(minimum: 300), spacing: 18),
            GridItem(.flexible(minimum: 300), spacing: 18),
        ]
    }

    private func labeledSlider(
        title: String,
        valueText: String,
        value: Binding<Double>,
        range: ClosedRange<Double>,
        step: Double
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(title)
                Spacer()
                Text(valueText)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            Slider(value: value, in: range, step: step)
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
            set: { value in
                appModel.showAdjusted = value
                appModel.sync(to: renderControl)
            }
        )
    }

    private var offsetBinding: Binding<Double> {
        Binding(
            get: { Double(appModel.offsetPx) },
            set: { value in
                appModel.offsetPx = Float(value)
                appModel.sync(to: renderControl)
            }
        )
    }

    private var showCrosshairBinding: Binding<Bool> {
        Binding(
            get: { appModel.showCrosshair },
            set: { value in
                appModel.showCrosshair = value
                appModel.sync(to: renderControl)
            }
        )
    }

    private var dynamicDepthEnabledBinding: Binding<Bool> {
        Binding(
            get: { appModel.dynamicDepthEnabled },
            set: { value in
                appModel.dynamicDepthEnabled = value
                appModel.sync(to: renderControl)
            }
        )
    }

    private var dynamicDepthScaleBinding: Binding<Double> {
        Binding(
            get: { Double(appModel.dynamicDepthScalePx) },
            set: { value in
                appModel.dynamicDepthScalePx = Float(value)
                appModel.sync(to: renderControl)
            }
        )
    }

    private var dynamicDepthGainBinding: Binding<Double> {
        Binding(
            get: { Double(appModel.dynamicDepthGain) },
            set: { value in
                appModel.dynamicDepthGain = Float(value)
                appModel.sync(to: renderControl)
            }
        )
    }

    private var dynamicDepthNeutralBinding: Binding<Double> {
        Binding(
            get: { Double(appModel.dynamicDepthNeutral) },
            set: { value in
                appModel.dynamicDepthNeutral = Float(value)
                appModel.sync(to: renderControl)
            }
        )
    }

    private var depthFocusEnabledBinding: Binding<Bool> {
        Binding(
            get: { appModel.depthFocusEnabled },
            set: { value in
                appModel.depthFocusEnabled = value
                appModel.sync(to: renderControl)
            }
        )
    }

    private var depthFocusStrengthBinding: Binding<Double> {
        Binding(
            get: { Double(appModel.depthFocusStrength) },
            set: { value in
                appModel.depthFocusStrength = Float(value)
                appModel.sync(to: renderControl)
            }
        )
    }

    private var disparityRetentionBinding: Binding<Double> {
        Binding(
            get: { Double(appModel.disparityRetention) },
            set: { value in
                appModel.disparityRetention = Float(value)
                appModel.sync(to: renderControl)
            }
        )
    }

    private var disparityComfortBinding: Binding<Double> {
        Binding(
            get: { Double(appModel.disparityComfortDeg) },
            set: { value in
                appModel.disparityComfortDeg = Float(value)
                appModel.sync(to: renderControl)
            }
        )
    }

    private var disparityDepthBlendBinding: Binding<Double> {
        Binding(
            get: { Double(appModel.disparityDepthBlend) },
            set: { value in
                appModel.disparityDepthBlend = Float(value)
                appModel.sync(to: renderControl)
            }
        )
    }

    private var disparityNearPercentileBinding: Binding<Double> {
        Binding(
            get: { Double(appModel.disparityNearPercentile) },
            set: { value in
                appModel.disparityNearPercentile = Float(value)
                appModel.sync(to: renderControl)
            }
        )
    }

    private var featureAlignEnabledBinding: Binding<Bool> {
        Binding(
            get: { appModel.featureAlignEnabled },
            set: { value in
                appModel.featureAlignEnabled = value
                appModel.sync(to: renderControl)
            }
        )
    }

    private var featureAlignGainBinding: Binding<Double> {
        Binding(
            get: { Double(appModel.featureAlignGain) },
            set: { value in
                appModel.featureAlignGain = Float(value)
                appModel.sync(to: renderControl)
            }
        )
    }

    private var featureAlignSearchBinding: Binding<Double> {
        Binding(
            get: { Double(appModel.featureAlignSearchPx) },
            set: { value in
                appModel.featureAlignSearchPx = Float(value)
                appModel.sync(to: renderControl)
            }
        )
    }

    private var nearPullbackEnabledBinding: Binding<Bool> {
        Binding(
            get: { appModel.nearPullbackEnabled },
            set: { value in
                appModel.nearPullbackEnabled = value
                appModel.sync(to: renderControl)
            }
        )
    }

    private var nearPullbackStartBinding: Binding<Double> {
        Binding(
            get: { Double(appModel.nearPullbackStart) },
            set: { value in
                appModel.nearPullbackStart = Float(value)
                appModel.sync(to: renderControl)
            }
        )
    }

    private var nearPullbackMaxBinding: Binding<Double> {
        Binding(
            get: { Double(appModel.nearPullbackMaxMeters) },
            set: { value in
                appModel.nearPullbackMaxMeters = Float(value)
                appModel.sync(to: renderControl)
            }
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

    private static func formatFloat(
        _ value: Float,
        _ format: String
    ) -> String {
        String(format: format, Double(value))
    }

    private var radiusBinding: Binding<Double> {
        Binding(
            get: { Double(appModel.projectionRadiusMeters) },
            set: { value in
                appModel.projectionRadiusMeters = Float(value)
                appModel.sync(to: renderControl)
            }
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
