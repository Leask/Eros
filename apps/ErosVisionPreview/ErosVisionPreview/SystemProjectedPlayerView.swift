import AVFoundation
import AVKit
import SwiftUI

struct SystemProjectedPlayerView: UIViewControllerRepresentable {
    let url: URL

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIViewController(
        context: Context
    ) -> AVPlayerViewController {
        let controller = AVPlayerViewController()
        controller.showsPlaybackControls = true
        context.coordinator.configure(controller: controller, url: url)
        return controller
    }

    func updateUIViewController(
        _ controller: AVPlayerViewController,
        context: Context
    ) {
        context.coordinator.configure(controller: controller, url: url)
    }

    static func dismantleUIViewController(
        _ controller: AVPlayerViewController,
        coordinator: Coordinator
    ) {
        coordinator.stop()
        controller.player = nil
    }

    @MainActor
    final class Coordinator: NSObject, AVExperienceController.Delegate {
        private var player: AVPlayer?
        private var activeURL: URL?
        private var requestedExpanded = false

        func configure(
            controller: AVPlayerViewController,
            url: URL
        ) {
            guard activeURL != url else {
                return
            }

            activeURL = url
            requestedExpanded = false
            let player = AVPlayer(url: url)
            self.player = player
            controller.player = player

            let experienceController = controller.experienceController
            experienceController.delegate = self
            experienceController.allowedExperiences = .recommended(
                including: [.expanded, .immersive]
            )

            var configuration = experienceController.configuration
            configuration.expanded.automaticTransitionToImmersive = .default
            experienceController.configuration = configuration

            print("ErosDebug: AVKit player open \(url.absoluteString)")
            player.play()

            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(700))
                await requestExpandedIfAvailable(experienceController)
            }
        }

        func stop() {
            player?.pause()
            player = nil
            activeURL = nil
            requestedExpanded = false
        }

        func experienceController(
            _ controller: AVExperienceController,
            didChangeTransitionContext context: AVExperienceController
                .TransitionContext
        ) {
            print("ErosDebug: AVKit transition context \(context)")
        }

        func experienceController(
            _ controller: AVExperienceController,
            prepareForTransitionUsing context: AVExperienceController
                .TransitionContext
        ) async {
            print("ErosDebug: AVKit prepare transition \(context)")
        }

        func experienceController(
            _ controller: AVExperienceController,
            didChangeAvailableExperiences availableExperiences:
                AVExperienceController.Experiences
        ) {
            let names = availableExperiences.map { "\($0)" }.joined(
                separator: ", "
            )
            print("ErosDebug: AVKit available experiences [\(names)]")

            Task { @MainActor in
                await requestExpandedIfAvailable(controller)
            }
        }

        private func requestExpandedIfAvailable(
            _ controller: AVExperienceController
        ) async {
            guard !requestedExpanded else {
                return
            }
            guard controller.availableExperiences.contains(.expanded) else {
                print("ErosDebug: AVKit expanded unavailable")
                return
            }

            requestedExpanded = true
            let result = await controller.transition(to: .expanded)
            print("ErosDebug: AVKit expanded transition \(result)")
        }
    }
}
