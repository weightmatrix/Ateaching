import SwiftUI

struct FileRenameSheet: View {
    @Environment(\.dismiss) private var dismiss
    @FocusState private var isNameFocused: Bool
    @State private var name: String
    @State private var errorMessage: String?

    private let message: String
    private let onSave: (String) throws -> Void

    init(currentName: String, message: String, onSave: @escaping (String) throws -> Void) {
        _name = State(initialValue: currentName)
        self.message = message
        self.onSave = onSave
    }

    private var trimmedName: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("改名").font(.headline)
            Text(message).foregroundStyle(.secondary)
            TextField("新名称", text: $name)
                .textFieldStyle(.roundedBorder)
                .focused($isNameFocused)
                .onSubmit(save)

            if let errorMessage {
                Text(errorMessage).foregroundStyle(.red)
            }

            HStack {
                Spacer()
                Button("取消", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("保存", action: save)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(trimmedName.isEmpty)
            }
        }
        .padding(24)
        #if os(macOS)
        .frame(width: 420)
        #else
        .presentationDetents([.medium, .large])
        #endif
        .onAppear { isNameFocused = true }
    }

    private func save() {
        guard !trimmedName.isEmpty else { return }
        do {
            try onSave(trimmedName)
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
