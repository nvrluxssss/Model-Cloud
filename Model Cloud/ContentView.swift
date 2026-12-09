import SwiftUI

struct ContentView: View {
    @Environment(AppState.self) private var state

    var body: some View {
        @Bindable var st = state
        TabView(selection: $st.selectedTab) {
            DiscoverView()
                .tabItem { Label("Discover", systemImage: "compass.drawing") }
                .tag(AppTab.discover)
            MyModelsView()
                .tabItem { Label("My Models", systemImage: "cube.box.fill") }
                .tag(AppTab.myModels)
            ActivityView()
                .tabItem { Label("Activity", systemImage: "waveform.path.ecg") }
                .tag(AppTab.activity)
            SettingsView()
                .tabItem { Label("Settings", systemImage: "gearshape.fill") }
                .tag(AppTab.settings)
        }
        // iOS 26: native Liquid Glass tab bar / floating chrome comes from the system components.
    }
}

#Preview {
    ContentView()
        .environment(AppState())
}
