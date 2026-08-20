import SwiftUI

struct PermissionOnboardingView: View {
    var onDone: () -> Void
    @State private var tick = Date()

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("J.A.R.V.I.S")
                .font(.largeTitle.weight(.semibold))
                .foregroundStyle(JarvisTheme.gold)
            Text("Grant these once. A stable “Jarvis Dev” signing identity keeps them across rebuilds.")
                .foregroundStyle(.secondary)
            ForEach(PermissionKind.allCases) { kind in
                HStack(alignment: .top) {
                    Image(systemName: PermissionMonitor.isGranted(kind) ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(PermissionMonitor.isGranted(kind) ? JarvisTheme.cyan : .secondary)
                        .font(.title3)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(kind.title).font(.headline)
                        Text(kind.detail).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Allow") {
                        Task { await PermissionMonitor.request(kind) }
                    }
                    Button("Settings") {
                        PermissionMonitor.openSettings(kind)
                    }
                }
                .padding(10)
                .background(.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 10))
            }
            HStack {
                Spacer()
                Button("Continue") { onDone() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 560)
        .onReceive(Timer.publish(every: 1, on: .main, in: .common).autoconnect()) { date in
            tick = date
        }
        .background(.ultraThinMaterial)
    }
}
