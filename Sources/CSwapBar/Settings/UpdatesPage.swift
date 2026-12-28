import SwiftUI

struct UpdatesPage: View {
    @State private var updates = UpdateService.shared

    var body: some View {
        @Bindable var updates = updates
        Form {
            Section {
                HStack(spacing: Theme.Space.m) {
                    AppIcon(size: 44)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("CSwap \(AppVersion.number)").font(.headline)
                        if let version = updates.availableUpdateVersion {
                            StatusLabel(text: "Version \(version) is available", symbol: "arrow.down.circle.fill", tone: .good)
                        } else if let date = updates.lastCheckDate {
                            Text("Last checked \(date.formatted(date: .abbreviated, time: .shortened))")
                                .foregroundStyle(.secondary)
                        } else {
                            Text("Not checked yet").foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    if updates.isUpdateAvailable {
                        Button("Install…") { updates.checkForUpdates() }.mainActionStyle()
                    } else {
                        Button("Check Now") { updates.checkForUpdates() }
                    }
                }
                .padding(.vertical, 4)
            }
            Section {
                Toggle("Check automatically", isOn: $updates.automaticallyChecksForUpdates)
                    .toggleStyle(.switch)
                Picker(selection: $updates.channel) {
                    ForEach(UpdateService.Channel.allCases) { Text($0.displayName).tag($0) }
                } label: {
                    Text("Channel")
                    Text("Beta gets new versions first. They may still have bugs.")
                }
            }
        }
        .formStyle(.grouped)
    }
}
