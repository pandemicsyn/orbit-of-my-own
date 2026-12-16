import SwiftUI

struct UpdateSettings: View {
    let updates: MacUpdates
    @AppStorage(InterfaceScale.key) private var scale = InterfaceScale.automatic

    var body: some View {
        Form {
            Section {
                Picker("Interface scale", selection: $scale) {
                    ForEach(InterfaceScale.allCases, id: \.self) { option in
                        Text(option.label).tag(option)
                    }
                }
                .accessibilityIdentifier("display.scale")
            } header: {
                Label("Display", systemImage: "display")
            } footer: {
                Text("Automatic enlarges the controls in large windows. A fixed scale adjusts down if the window gets too small.")
            }
            Section {
                LabeledContent("Installed version") {
                    Text(updates.version ?? "Development build").monospacedDigit()
                }
                if updates.version != nil {
                    Picker("Release channel", selection: Binding(get: { updates.channel }, set: updates.setChannel)) {
                        ForEach(MacUpdates.Channel.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .frame(maxWidth: .infinity)
                    .disabled(updates.sessionActive)
                    .accessibilityIdentifier("updates.channel")
                    Toggle("Automatically check for updates", isOn: Binding(
                        get: { updates.automaticallyChecks }, set: updates.setAutomaticChecks
                    ))
                    .accessibilityIdentifier("updates.automatic")
                }
            } header: {
                Label("Software updates", systemImage: "arrow.down.circle")
            } footer: {
                if updates.availableVersion != nil {
                    Text("Review or dismiss the pending update before switching channels.")
                } else if updates.version != nil {
                    Text(updates.channel == .beta
                         ? "Beta includes playtest builds and stable releases."
                         : "Stable waits for a newer public release. Switching channels keeps your installed version.")
                }
            }
            if updates.version != nil {
                Section {
                    HStack {
                        if let version = updates.availableVersion {
                            Text("\(version) available").fontWeight(.medium)
                        }
                        Spacer()
                        Button(updates.availableVersion == nil ? "Check for Updates…" : "Review Update…",
                               action: updates.check)
                            .disabled(!updates.canCheck)
                            .accessibilityIdentifier("updates.check")
                    }
                } footer: {
                    Text("When Orbit finds an update, a dot appears beside its menu bar icon. You choose when to install. Orbit saves your captain before restarting.")
                }
            } else {
                Text("Update checks are available in the signed Mac builds on GitHub.")
            }
        }
        .formStyle(.grouped)
        .frame(width: 438)
        .fixedSize(horizontal: false, vertical: true)
    }
}
