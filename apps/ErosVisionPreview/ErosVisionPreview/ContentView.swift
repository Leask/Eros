import SwiftUI

struct ContentView: View {
    @Environment(AppModel.self) private var appModel

    let renderControl: RenderControl

    var body: some View {
        @Bindable var appModel = appModel

        VStack(alignment: .leading, spacing: 24) {
            header

            VStack(alignment: .leading, spacing: 14) {
                Toggle("Adjusted", isOn: $appModel.showAdjusted)
                    .toggleStyle(.switch)

                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("Offset")
                        Spacer()
                        Text("\(appModel.offsetPx, specifier: "%.1f") px")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                    Slider(value: Binding(
                        get: { Double(appModel.offsetPx) },
                        set: { appModel.offsetPx = Float($0) }
                    ), in: appModel.offsetRange, step: 1.0)
                }

                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("Distance")
                        Spacer()
                        Text(
                            "\(appModel.planeDistanceMeters, specifier: "%.1f") m"
                        )
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                    }
                    Slider(value: Binding(
                        get: { Double(appModel.planeDistanceMeters) },
                        set: { appModel.planeDistanceMeters = Float($0) }
                    ), in: 1.2...5.0, step: 0.1)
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
        .onChange(of: appModel.planeDistanceMeters) {
            appModel.sync(to: renderControl)
        }
        .onChange(of: appModel.planeHeightMeters) {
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
                    Text("Asset").foregroundStyle(.secondary)
                    Text(appModel.asset.hasStereoFrame ? "StereoFrame.png" :
                         "synthetic fallback")
                }
                GridRow {
                    Text("Source").foregroundStyle(.secondary)
                    Text(appModel.asset.sourceName)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                GridRow {
                    Text("Frame").foregroundStyle(.secondary)
                    Text("\(appModel.asset.timeS, specifier: "%.2f") s")
                        .monospacedDigit()
                }
            }
            .font(.callout)
        }
    }
}

#Preview {
    let appModel = AppModel()
    let control = RenderControl()
    ContentView(renderControl: control)
        .environment(appModel)
}
