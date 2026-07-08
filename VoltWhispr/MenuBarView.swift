import SwiftUI

struct MenuBarView: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Volt Whispr").font(.headline)
            Text("Idle").foregroundStyle(.secondary)
        }
        .padding()
        .frame(width: 280)
    }
}
