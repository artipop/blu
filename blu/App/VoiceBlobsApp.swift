import SwiftUI

@main
struct VoiceBlobsApp: App {
    @State private var model: AppModel
    @State private var floating: FloatingBlobsController

    init() {
        let model = AppModel.live()
        _model = State(initialValue: model)
        _floating = State(initialValue: FloatingBlobsController(model: model))
    }

    var body: some Scene {
        WindowGroup("Voice Blobs", id: "main") {
            SpaceView()
                .environment(model)
                .environment(floating)
                .environment(\.locale, Locale(identifier: "ru_RU"))
                .frame(minWidth: 900, minHeight: 640)
        }
        .windowToolbarStyle(.unified)
        // With floating blobs the main window stays closed at launch: the blobs are the interface.
        .defaultLaunchBehavior(FloatingBlobsController.mainWindowAtLaunch() ? .presented : .suppressed)

        MenuBarExtra("Voice Blobs", systemImage: "circle.hexagongrid.fill") {
            FloatingMenu()
                .environment(model)
                .environment(floating)
        }
    }
}
