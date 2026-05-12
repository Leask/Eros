import SwiftUI

struct ContentView: View {
    @EnvironmentObject private var appModel: AppModel

    let renderControl: RenderControl

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            header
            sourcePanel(videoURL: videoURLBinding)

            VStack(alignment: .leading, spacing: 14) {
                Toggle("Adjusted", isOn: showAdjustedBinding)
                    .toggleStyle(.switch)

                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("Offset")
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
            Text("HTTP Video")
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
}

#Preview {
    let appModel = AppModel()
    let control = RenderControl()
    ContentView(renderControl: control)
        .environmentObject(appModel)
}
