import ServiceManagement
import SwiftUI

/// Options live one level deeper than the save controls, like a Control Center
/// detail page, so the common path stays short.
struct OptionsPage: View {
    @Bindable var model: TuneBarModel
    let back: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: TuneBarStyle.spacing) {
            HStack(spacing: 10) {
                Button("Back", systemImage: "chevron.left", action: back)
                    .labelStyle(.iconOnly)
                    .buttonStyle(.glass).buttonBorderShape(.circle)
                    .keyboardShortcut("[", modifiers: .command)
                    .help("Back")
                Text("Options").font(.title3.weight(.semibold))
            }

            OptionGroup("Saving") {
                OptionToggle("Show a toast when saving finishes", isOn: Binding(
                    get: { model.showToasts }, set: { model.setShowToasts($0) }))
                OptionButton("Preview the toast", systemImage: "eye") { model.onPreviewToast?() }
            }

            OptionGroup("Playlists", footer: "The favorites playlist has to exist in Music. With the Christmas playlist on, “Christmas” with the year is a third destination from 10 November to 31 December.") {
                OptionField("Favorites playlist", text: model.favoritesName) { model.setFavoritesName($0) }
                OptionToggle("Christmas playlist in season", isOn: Binding(
                    get: { model.christmasEnabled }, set: { model.setChristmasEnabled($0) }))
            }

            OptionGroup("Monthly playlists", footer: "Checks when TuneBar and Music are running, including after your Mac wakes. Names use English months and your Mac’s time zone.") {
                OptionToggle("Create automatically", isOn: Binding(
                    get: { model.autoCreate }, set: { model.setAutoCreate($0) }))
                OptionButton("Make sure \(model.monthName) exists", systemImage: "calendar.badge.plus") {
                    model.checkMonth(force: true)
                }
                .disabled(model.busy || model.ensuringMonth || !model.connected)
            }

            OptionGroup("General") {
                OptionToggle("Launch at login", isOn: Binding(
                    get: { model.loginEnabled || model.loginNeedsApproval }, set: { model.setLaunchAtLogin($0) }))
                if model.loginNeedsApproval {
                    OptionButton("Open Login Items…", systemImage: "arrow.up.forward") {
                        SMAppService.openSystemSettingsLoginItems()
                    }
                }
            }

            OptionGroup("Troubleshooting", footer: "Saving a streaming song adds it to your Music library automatically before adding it to your playlists.") {
                OptionButton("Automation permissions…", systemImage: "arrow.up.forward") { model.openPrivacy() }
                OptionButton("Find “\(model.favoritesName)” again by name", systemImage: "arrow.triangle.2.circlepath") {
                    model.reconnectPlaylist()
                }
                .disabled(model.busy || model.refreshing)
            }

            if let message = model.message {
                StatusBanner(message: message, busy: model.busy, isError: model.isError)
            }
        }
    }
}

private struct OptionGroup<Content: View>: View {
    let title: String
    let footer: String?
    @ViewBuilder let content: Content

    init(_ title: String, footer: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.footer = footer
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                .padding(.horizontal, 10)
                .accessibilityAddTraits(.isHeader)
            Group(subviews: content) { rows in
                VStack(spacing: 0) {
                    ForEach(rows) { row in
                        if row.id != rows.first?.id {
                            Divider().padding(.horizontal, 8)
                        }
                        row
                    }
                }
            }
            .padding(TuneBarStyle.groupInset)
            .background(.fill.quaternary, in: .rect(cornerRadius: TuneBarStyle.groupRadius))
            if let footer {
                Text(footer)
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 10)
            }
        }
    }
}

private struct OptionToggle: View {
    let title: String
    @Binding var isOn: Bool

    init(_ title: String, isOn: Binding<Bool>) {
        self.title = title
        _isOn = isOn
    }

    var body: some View {
        HStack(spacing: 8) {
            Text(title).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Toggle(title, isOn: $isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.mini)
                .tint(TuneBarStyle.accent)
        }
        .frame(minHeight: 22)
        .padding(.horizontal, 8).padding(.vertical, 6)
    }
}

/// A name typed in place. It is taken on Return or when the field loses focus.
private struct OptionField: View {
    let title: String
    let commit: (String) -> Void
    @State private var text: String
    @FocusState private var focused: Bool

    init(_ title: String, text: String, commit: @escaping (String) -> Void) {
        self.title = title
        self.commit = commit
        _text = State(initialValue: text)
    }

    var body: some View {
        HStack(spacing: 8) {
            Text(title).fixedSize()
            TextField(title, text: $text)
                .labelsHidden()
                .textFieldStyle(.plain)
                .multilineTextAlignment(.trailing)
                .foregroundStyle(.secondary)
                .focused($focused)
                .onSubmit { commit(text) }
                .onChange(of: focused) { _, isFocused in if !isFocused { commit(text) } }
        }
        .frame(minHeight: 22)
        .padding(.horizontal, 8).padding(.vertical, 6)
    }
}

private struct OptionButton: View {
    let title: String
    let systemImage: String
    let action: () -> Void

    init(_ title: String, systemImage: String, action: @escaping () -> Void) {
        self.title = title
        self.systemImage = systemImage
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Text(title).frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: systemImage).foregroundStyle(.secondary).accessibilityHidden(true)
            }
            .frame(minHeight: 22)
            .contentShape(.rect)
        }
        .buttonStyle(RowButtonStyle())
    }
}
