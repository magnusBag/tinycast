import SwiftUI

struct T3SettingsView: View {
    @Environment(T3ChatSettings.self) private var settings
    @State private var session = T3SettingsSession()

    var body: some View {
        @Bindable var settings = settings
        Form {
            Section {
                Toggle(isOn: $settings.isEnabled) {
                    SettingsFeatureToggleLabel(
                        anchor: .t3CodeT3Code, title: "Enable T3 Code",
                        subtitle: "Chat with an agent on your own T3 Code server.")
                }
            }
            .settingsAnchor(.t3CodeT3Code)

            if settings.isEnabled {
                T3ServerSection(session: session)
                if let connection = settings.connection {
                    T3ThreadSection(session: session, connection: connection)
                }
                FeatureCommandsSection(owner: .t3Code, anchor: .t3CodeCommands)
            }
        }
        .formStyle(.grouped)
        .settingsScrollTarget(.t3Code)
    }
}

private struct T3ServerSection: View {
    @Environment(T3ChatSettings.self) private var settings
    let session: T3SettingsSession
    @State private var link = ""
    @State private var address = ""
    @State private var pairing: Task<Void, Never>?
    @State private var confirmsDisconnect = false

    /// A bare code does not say which server it belongs to.
    private var needsAddress: Bool {
        T3PairingInput(link).map { $0.address == nil } ?? false
    }

    var body: some View {
        Section {
            if let connection = settings.connection {
                LabeledContent {
                    Button("Disconnect…") { confirmsDisconnect = true }
                } label: {
                    Text(connection.displayName)
                    Text(connection.address)
                }
            }
            HStack(spacing: Theme.Spacing.lg) {
                // Hidden like a password: until it is used, the link gives access to the server.
                SecureField(text: $link, prompt: Text("Link or code")) {
                    SettingsRowTitle(.t3CodeServer, "Pairing link")
                }
                .onSubmit(pair)
                if session.isPairing {
                    ProgressView().controlSize(.small)
                } else {
                    Button(settings.connection == nil ? "Connect" : "Pair Again", action: pair)
                        .disabled(link.isEmpty)
                }
            }
            if needsAddress {
                TextField(text: $address, prompt: Text(verbatim: "https://")) { Text("Server address") }
                    .onSubmit(pair)
            }
            if let problem = session.problem {
                Label(problem, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            }
        } header: {
            SettingsSectionHeader(.t3CodeServer)
        } footer: {
            Text(
                """
                In T3 Code, open Settings, create a pairing link, and paste it here. Tinycast gets \
                permission to read threads and send messages, and keeps it in your Keychain.
                """
            )
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .confirmationDialog(
            "Disconnect from T3 Code?", isPresented: $confirmsDisconnect, titleVisibility: .visible
        ) {
            Button("Disconnect", role: .destructive) { session.disconnect(settings) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(
                """
                This deletes the access from this Mac. To end it on the server too, remove this Mac \
                in T3 Code’s settings.
                """)
        }
        .onDisappear { pairing?.cancel() }
    }

    private func pair() {
        guard !link.isEmpty, !session.isPairing else { return }
        pairing = Task {
            let name = "\(Bundle.main.appDisplayName) – \(Host.current().localizedName ?? "Mac")"
            await session.pair(link, address: address, clientName: name, settings: settings)
            if session.problem == nil {
                link = ""
                address = ""
            }
        }
    }
}

private struct T3ThreadSection: View {
    @Environment(T3ChatSettings.self) private var settings
    let session: T3SettingsSession
    let connection: T3ChatConnection
    @State private var query = ""
    @State private var attempt = 0

    /// More than this is searched, not scrolled.
    private static let rowLimit = 40

    private struct Load: Equatable {
        let pairingID: String
        let attempt: Int
    }

    var body: some View {
        Section {
            LabeledContent {
                Button("Refresh") { attempt += 1 }
            } label: {
                SettingsRowTitle(.t3CodeThread, "Chat thread")
                Text(connection.threadTitle ?? String(localized: "None chosen"))
            }
            switch session.threads {
            case .loading:
                ProgressView().controlSize(.small).frame(maxWidth: .infinity)
            case .failed(let failure):
                Label(failure.message, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
            case .loaded(let list):
                SettingsFilterField(prompt: "Search threads…", query: $query)
                let matches = list.matching(query)
                ForEach(matches.prefix(Self.rowLimit)) { thread in
                    T3ThreadRow(
                        thread: thread, project: list.project(of: thread),
                        isChosen: thread.id == connection.threadID
                    ) { choose(thread) }
                }
                if matches.isEmpty {
                    Text("No threads found.").foregroundStyle(.secondary)
                } else if matches.count > Self.rowLimit {
                    Text("Search to see more threads.").foregroundStyle(.secondary)
                }
            }
        } header: {
            SettingsSectionHeader(.t3CodeThread)
        }
        .task(id: Load(pairingID: connection.pairingID, attempt: attempt)) {
            await session.loadThreads(of: connection)
        }
    }

    private func choose(_ thread: T3ThreadSummary) {
        // The pairing may have changed since this list was drawn.
        guard settings.connection?.pairingID == connection.pairingID else { return }
        settings.connection?.threadID = thread.id
        settings.connection?.threadTitle = thread.title
    }
}

private struct T3ThreadRow: View {
    let thread: T3ThreadSummary
    let project: String?
    let isChosen: Bool
    let onChoose: () -> Void

    var body: some View {
        Button(action: onChoose) {
            HStack(spacing: Theme.Spacing.lg) {
                VStack(alignment: .leading, spacing: Theme.Spacing.xxs) {
                    Text(thread.title).lineLimit(1)
                    HStack(spacing: Theme.Spacing.sm) {
                        if let project { Text(project) }
                        Text(thread.updatedAt, format: .relative(presentation: .named))
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
                Spacer(minLength: Theme.Spacing.lg)
                if isChosen { Image(systemName: "checkmark").fontWeight(.semibold) }
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isChosen ? .isSelected : [])
    }
}
