import SwiftUI

struct ContentView: View {
    var body: some View {
        TabView {
            RecordingView()
                .tabItem {
                    Label("Record", systemImage: "record.circle")
                }
            DoctorView()
                .tabItem {
                    Label("Doctor", systemImage: "stethoscope")
                }
        }
        .padding(.top, 4)
    }
}
