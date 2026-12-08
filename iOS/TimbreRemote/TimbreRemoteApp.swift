import SwiftUI
import TimbreDesign

@main
struct TimbreRemoteApp: App {
    @State private var client = RemoteClient()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            ContentView(client: client)
                .preferredColorScheme(.light)
                .onAppear { client.start() }
                .onChange(of: scenePhase) { _, phase in if phase == .active { client.resume() } }
        }
    }
}

/// Pairing and connecting until there's a Mac to show; then the remote itself.
struct ContentView: View {
    var client: RemoteClient

    var body: some View {
        ZStack {
            Palette.canvas.ignoresSafeArea()
            if client.phase == .connected, let state = client.state {
                MainView(client: client, state: state).transition(.opacity)
            } else {
                ConnectView(client: client).transition(.opacity)
            }
        }
        .foregroundStyle(Palette.ink)
        // Text follows Dynamic Type up to the second accessibility size; the remote's fixed
        // layout (four tabs, ten faders) can't hold bigger text.
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
        .animation(.easeInOut(duration: 0.35), value: client.phase == .connected && client.state != nil)
    }
}
