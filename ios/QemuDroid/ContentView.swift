import SwiftUI

struct ContentView: View {
    var body: some View {
        TabView {
            VMHomeView()
                .tabItem { Label("虚拟机", systemImage: "cpu") }
            ConsoleView()
                .tabItem { Label("控制台", systemImage: "terminal") }
            EngineView()
                .tabItem { Label("引擎", systemImage: "gearshape.2") }
        }
    }
}

#Preview {
    ContentView().environmentObject(AppState())
}