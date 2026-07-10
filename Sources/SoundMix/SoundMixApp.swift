import SwiftUI

/// Menu-bar-only per-app volume mixer. All state lives in `MixerModel`; the
/// panel UI is `SoundPanelView`.
@main
struct SoundMixApp: App {
    @StateObject private var model = MixerModel()

    var body: some Scene {
        MenuBarExtra("SoundMix", systemImage: "slider.horizontal.3") {
            SoundPanelView()
                .environmentObject(model)
        }
        .menuBarExtraStyle(.window)
    }
}
