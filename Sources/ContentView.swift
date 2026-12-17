import SwiftUI

struct ContentView: View {
    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                Image(systemName: "sparkles.tv.fill")
                    .font(.system(size: 56))
                    .foregroundStyle(.cyan)
                Text("Novedia")
                    .font(.title.bold())
                Text("Tahap 1: Fondasi Build .ipa Siap")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .padding()
            .navigationTitle("Novedia")
        }
    }
}
