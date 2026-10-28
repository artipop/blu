import SwiftUI

@main
struct VoiceBlobsApp: App {
    @State private var model = AppModel.live()

    var body: some Scene {
        WindowGroup("Voice Blobs") {
            SpaceView()
                .environment(model)
                .environment(\.locale, Locale(identifier: "ru_RU"))
                .frame(minWidth: 900, minHeight: 640)
        }
        .windowToolbarStyle(.unified)
    }
}
