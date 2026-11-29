import SwiftUI
import SillageCore

struct EntryEditor: View {
    @EnvironmentObject var model: MobileModel
    @Environment(\.dismiss) private var dismiss
    @State var entry: Entry
    @State private var ongoing: Bool
    @State private var reminderOn: Bool
    @State private var reminder: Int
    @State private var confirmDelete = false
    private let isNew: Bool

    init(entry: Entry) {
        _entry = State(initialValue: entry)
        _ongoing = State(initialValue: entry.end == nil && entry.kind == .actual)
        _reminderOn = State(initialValue: entry.reminderMinutes != nil)
        _reminder = State(initialValue: entry.reminderMinutes ?? 10)
        isNew = entry.title.isEmpty
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Titre", text: $entry.title)
                    Picker("Catégorie", selection: $entry.category) {
                        ForEach(Categories.all, id: \.self) { c in
                            Label { Text(c) } icon: { Image(systemName: "circle.fill").foregroundStyle(Theme.color(for: c)) }.tag(c)
                        }
                    }
                }
                Section {
                    Picker("Type", selection: $entry.kind) {
                        Text("Prévu").tag(EntryKind.planned); Text("Réel").tag(EntryKind.actual)
                    }.pickerStyle(.segmented)
                    DatePicker("Début", selection: $entry.start)
                    if entry.kind == .actual { Toggle("En cours", isOn: $ongoing) }
                    if !(ongoing && entry.kind == .actual) {
                        DatePicker("Fin", selection: Binding(get: { entry.end ?? entry.start.addingTimeInterval(3600) },
                                                              set: { entry.end = $0 }), in: entry.start...)
                    }
                }
                if entry.kind == .planned {
                    Section {
                        Toggle("Rappel", isOn: $reminderOn)
                        if reminderOn {
                            Picker("Prévenir", selection: $reminder) {
                                Text("À l'heure").tag(0); Text("5 min avant").tag(5); Text("10 min avant").tag(10)
                                Text("30 min avant").tag(30); Text("1 h avant").tag(60)
                            }
                        }
                    }
                }
                Section("Note") { TextField("Ce qui a été fait, à retenir…", text: Binding(get: { entry.notes ?? "" }, set: { entry.notes = $0.isEmpty ? nil : $0 }), axis: .vertical).lineLimit(2...6) }
                if !isNew { Section { Button("Supprimer", role: .destructive) { confirmDelete = true } } }
            }
            .navigationTitle(isNew ? "Nouveau" : "Modifier")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Annuler") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Enregistrer", action: save).disabled(entry.title.trimmingCharacters(in: .whitespaces).isEmpty) }
            }
            .confirmationDialog("Supprimer cette entrée ?", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Supprimer", role: .destructive) { model.delete(entry.id); dismiss() }
            }
        }
    }

    private func save() {
        var e = entry
        e.title = e.title.trimmingCharacters(in: .whitespaces)
        if e.kind == .planned { e.end = e.end ?? e.start.addingTimeInterval(3600) }
        else if ongoing { e.end = nil }
        else { e.end = max(e.end ?? e.start, e.start) }
        e.reminderMinutes = (e.kind == .planned && reminderOn) ? reminder : nil
        model.save(e)
        dismiss()
    }
}

extension Entry: @retroactive Hashable {
    public func hash(into hasher: inout Hasher) { hasher.combine(id) }
}
