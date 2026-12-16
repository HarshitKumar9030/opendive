import SwiftUI

/// A synthetic example. Never accesses the desktop, model, input driver or task history.
struct OfflineExample {
    static let items = ["Pack headphones", "Charge laptop", "Check in online"]
    private(set) var completed = 0
    private(set) var stopped = false
    var running: Bool { !stopped && completed < Self.items.count }

    mutating func advance() {
        guard running else { return }
        completed += 1
    }

    mutating func stop() {
        if running { stopped = true }
    }
}

struct OfflineDemo: View {
    @State private var example = OfflineExample()
    @State private var replay = 0
    @Environment(\.accessibilityReduceMotion) private var reducedMotion

    var body: some View {
        VStack(spacing: 16) {
            Text("Offline demo").font(.system(size: 26, weight: .semibold))
            Text("This example stays in this window. No screen access, microphone or network needed.")
                .foregroundStyle(.secondary).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 10) {
                Label("“Check off my travel list.”", systemImage: "text.bubble").font(.headline)
                Divider()
                ForEach(OfflineExample.items.indices, id: \.self) { index in
                    let done = index < example.completed
                    HStack {
                        Image(systemName: done ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(done ? Color.accentColor : Color.secondary)
                        Text(OfflineExample.items[index]).strikethrough(done)
                        Spacer()
                        if example.running && example.completed == index {
                            Image(systemName: "cursorarrow").foregroundStyle(.blue).accessibilityHidden(true)
                        }
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityValue(done ? "Completed" : "Pending")
                }
            }
            .padding(18)
            .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 16))
            .animation(reducedMotion ? nil : .easeInOut(duration: 0.22), value: example.completed)
            HStack {
                Text(example.running ? "Working…" : example.stopped ? "Stopped" : "All three items checked")
                    .foregroundStyle(.secondary)
                Spacer()
                if example.running {
                    Button("Stop Demo", systemImage: "stop.circle.fill") { example.stop() }
                } else {
                    Button("Replay", systemImage: "arrow.counterclockwise") {
                        example = OfflineExample()
                        replay += 1
                    }
                }
            }
        }
        .task(id: replay) {
            while example.running {
                do { try await Task.sleep(for: .seconds(1.6)) } catch { return }
                guard !Task.isCancelled else { return }
                example.advance()
            }
        }
    }
}
