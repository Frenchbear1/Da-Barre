import CarPlay
import PulseKit

/// CarPlay entry point (declared in Info.plist under CPTemplateApplicationSceneSessionRoleApplication).
/// CarPlay audio apps can only use Apple's templates - no custom drawing and no video - which keeps
/// them glanceable and safe; Pulse is audio-only there.
final class CarPlaySceneDelegate: UIResponder, CPTemplateApplicationSceneDelegate {
    func templateApplicationScene(_ templateApplicationScene: CPTemplateApplicationScene,
                                  didConnect interfaceController: CPInterfaceController) {
        CarPlayCoordinator.shared.connect(interfaceController)
        // Settings > CarPlay > "Play when CarPlay connects": pick up where you left off
        // (or shuffle your library if nothing was playing).
        guard UserDefaults.standard.object(forKey: "carplay.autoplay") as? Bool ?? true else { return }
        Task { @MainActor in
            let services = AppServices.shared
            await services.start()
            try? await Task.sleep(for: .milliseconds(800))   // let the car's audio route settle
            if !services.player.isPlaying { services.player.play() }
        }
    }

    func templateApplicationScene(_ templateApplicationScene: CPTemplateApplicationScene,
                                  didDisconnectInterfaceController interfaceController: CPInterfaceController) {
        CarPlayCoordinator.shared.disconnect()
    }
}
