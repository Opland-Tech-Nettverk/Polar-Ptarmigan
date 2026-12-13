import FridgeBLE
import SwiftUI

/// The sheet in which a cooler is given a name: when it is added, and when it is renamed in
/// Settings. A name another cooler already shows cannot be saved: the field stays as it is, a
/// short note says why, and Save is off until the name is changed.
struct CoolerNameSheet: View {
    let title: Text
    let message: Text
    /// "Hopp over" when adding, "Avbryt" when renaming.
    let cancelLabel: Text
    let isTaken: (String) -> Bool
    let onSave: (String) -> Void

    @State private var draft: String
    @FocusState private var isFocused: Bool
    @Environment(\.dismiss) private var dismiss

    init(
        title: Text, message: Text, cancelLabel: Text, initial: String,
        isTaken: @escaping (String) -> Bool, onSave: @escaping (String) -> Void
    ) {
        self.title = title
        self.message = message
        self.cancelLabel = cancelLabel
        self.isTaken = isTaken
        self.onSave = onSave
        _draft = State(initialValue: initial)
    }

    private var nameIsTaken: Bool { isTaken(draft) }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField(text: $draft) {
                        Text("Navn", tableName: "Coolers")
                    }
                    .focused($isFocused)
                    .submitLabel(.done)
                    .onSubmit(save)
                    .onChange(of: draft) { _, new in
                        if new.count > SavedFridge.maxNicknameLength {
                            draft = String(new.prefix(SavedFridge.maxNicknameLength))
                        }
                    }
                } footer: {
                    if nameIsTaken {
                        Label {
                            Text("En annen kjøleboks har allerede dette navnet.", tableName: "Coolers")
                        } icon: {
                            Image(systemName: "exclamationmark.circle")
                        }
                        .foregroundStyle(PtTheme.warning)
                    } else {
                        message
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background { PtBackdrop() }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button { dismiss() } label: { cancelLabel }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(action: save) { Text("Lagre", tableName: "Coolers") }
                        .disabled(nameIsTaken)
                }
            }
        }
        .presentationDetents([.medium])
        .preferredColorScheme(.dark)
        .onAppear { isFocused = true }
    }

    private func save() {
        guard !nameIsTaken else { return }
        onSave(draft)
        dismiss()
    }
}
