import SwiftUI
import SillageCore

struct TodayView: View {
    @EnvironmentObject var model: MobileModel
    @State private var customTitle = ""
    @State private var customCategory = "Travail"

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if !model.running.isEmpty { runningSection }
                    startSection
                    totalsSection
                    timelineSection
                }
                .padding(16)
            }
            .background(Theme.background.ignoresSafeArea())
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    HStack(spacing: 4) {
                        Button { shift(-1) } label: { Image(systemName: "chevron.left") }.accessibilityLabel("Jour précédent")
                        Button { model.day = Date() } label: { Text("Auj.") }
                            .disabled(Calendar.current.isDateInToday(model.day)).accessibilityLabel("Aujourd'hui")
                        Button { shift(1) } label: { Image(systemName: "chevron.right") }.accessibilityLabel("Jour suivant")
                    }
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Menu {
                        Button("Rendez-vous prévu…", systemImage: "calendar.badge.plus") { model.editor = model.newEntry(kind: .planned) }
                        Button("Activité passée…", systemImage: "clock.arrow.circlepath") { model.editor = model.newEntry(kind: .actual) }
                    } label: { Image(systemName: "plus") }.accessibilityLabel("Ajouter")
                    Button { model.showSettings = true } label: {
                        Image(systemName: model.sync.isPaired ? "arrow.triangle.2.circlepath.circle.fill" : "arrow.triangle.2.circlepath.circle")
                    }.accessibilityLabel("Synchronisation")
                }
            }
            .sheet(item: $model.editor) { EntryEditor(entry: $0) }
            .sheet(isPresented: $model.showSettings) { SyncView() }
            .alert("Enregistrement impossible", isPresented: Binding(get: { model.saveError != nil }, set: { if !$0 { model.saveError = nil } })) {
                Button("OK", role: .cancel) {}
            } message: { Text(model.saveError ?? "") }
        }
    }

    private var title: String {
        let f = DateFormatter(); f.locale = Locale(identifier: "fr_FR"); f.setLocalizedDateFormatFromTemplate("EEEEdMMM")
        return f.string(from: model.day).capitalized
    }

    private func shift(_ d: Int) { model.day = Calendar.current.date(byAdding: .day, value: d, to: model.day) ?? model.day }

    // MARK: En cours

    private var runningSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("En cours").font(.footnote.weight(.semibold)).foregroundStyle(Theme.muted)
            ForEach(model.running) { e in
                HStack(spacing: 12) {
                    Circle().fill(Theme.color(for: e.category)).frame(width: 12, height: 12)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(e.title).font(.headline).foregroundStyle(Theme.ink)
                        Text("depuis \(e.start.formatted(date: .omitted, time: .shortened)) · \(model.now.timeIntervalSince(e.start).shortDuration)")
                            .font(.subheadline).foregroundStyle(Theme.muted)
                    }
                    Spacer()
                    Button { model.stop(e.id) } label: { Label("Arrêter", systemImage: "stop.fill").font(.subheadline.weight(.semibold)) }
                        .buttonStyle(.borderedProminent)
                }
                .padding(14).background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Theme.card))
                .accessibilityElement(children: .combine)
            }
        }
    }

    // MARK: Démarrer

    private var startSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Je commence maintenant").font(.footnote.weight(.semibold)).foregroundStyle(Theme.muted)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 104), spacing: 8)], spacing: 8) {
                ForEach(Preset.defaults, id: \.title) { p in
                    chip(p.title, p.category, symbol: p.symbol)
                }
                ForEach(model.recents, id: \.title) { r in chip(r.title, r.category, symbol: "arrow.counterclockwise") }
            }
            HStack(spacing: 8) {
                TextField("Autre tâche…", text: $customTitle).textFieldStyle(.roundedBorder).submitLabel(.go)
                    .onSubmit(startCustom)
                Menu {
                    Picker("Catégorie", selection: $customCategory) { ForEach(Categories.all, id: \.self) { Text($0).tag($0) } }
                } label: {
                    Circle().fill(Theme.color(for: customCategory)).frame(width: 22, height: 22)
                        .overlay(Circle().stroke(Theme.ink.opacity(0.15)))
                }.accessibilityLabel("Catégorie : \(customCategory)")
                Button("Démarrer", action: startCustom).buttonStyle(.borderedProminent)
                    .disabled(customTitle.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
    }

    private func chip(_ title: String, _ category: String, symbol: String) -> some View {
        Button { model.start(title: title, category: category) } label: {
            HStack(spacing: 6) {
                Image(systemName: symbol).font(.footnote)
                Text(title).font(.subheadline.weight(.medium)).lineLimit(1)
            }
            .frame(maxWidth: .infinity).padding(.vertical, 10)
            .foregroundStyle(Theme.color(for: category))
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.color(for: category).opacity(0.14)))
        }
        .accessibilityLabel("Démarrer \(title)")
    }

    private func startCustom() {
        model.start(title: customTitle, category: customCategory)
        customTitle = ""
    }

    // MARK: Totaux

    @ViewBuilder private var totalsSection: some View {
        let totals = model.totals
        if !totals.isEmpty {
            let sum = max(totals.reduce(0) { $0 + $1.duration }, 1)
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Temps suivi").font(.footnote.weight(.semibold)).foregroundStyle(Theme.muted)
                    Spacer()
                    Text(sum.shortDuration).font(.footnote.weight(.semibold)).foregroundStyle(Theme.ink)
                }
                GeometryReader { geo in
                    HStack(spacing: 2) {
                        ForEach(totals, id: \.category) { t in
                            Theme.color(for: t.category).frame(width: max(2, geo.size.width * t.duration / sum))
                        }
                    }.clipShape(Capsule())
                }.frame(height: 10)
                ForEach(totals, id: \.category) { t in
                    HStack {
                        Circle().fill(Theme.color(for: t.category)).frame(width: 9, height: 9)
                        Text(t.category).font(.subheadline).foregroundStyle(Theme.ink)
                        Spacer()
                        Text(t.duration.shortDuration).font(.subheadline).foregroundStyle(Theme.muted)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            .padding(14).background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Theme.card))
        }
    }

    // MARK: Journée

    private var timelineSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Journée").font(.footnote.weight(.semibold)).foregroundStyle(Theme.muted)
            let list = model.dayEntries
            if list.isEmpty {
                Text("Rien pour ce jour. Démarrez une tâche ou ajoutez un rendez-vous avec « + ».")
                    .font(.subheadline).foregroundStyle(Theme.muted).padding(.vertical, 8)
            }
            ForEach(list) { e in
                Button { model.editor = e } label: { row(e) }.buttonStyle(.plain)
            }
        }
    }

    private func row(_ e: Entry) -> some View {
        let planned = e.kind == .planned
        return HStack(alignment: .top, spacing: 12) {
            RoundedRectangle(cornerRadius: 3).fill(Theme.color(for: e.category).opacity(planned ? 0.45 : 1)).frame(width: 5)
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text(e.title).font(.body.weight(.semibold)).foregroundStyle(Theme.ink)
                    if planned { Text("prévu").font(.caption2.weight(.bold)).padding(.horizontal, 6).padding(.vertical, 2)
                        .background(Capsule().fill(Theme.color(for: e.category).opacity(0.18))).foregroundStyle(Theme.color(for: e.category)) }
                }
                Text(timeText(e)).font(.subheadline).foregroundStyle(Theme.muted)
                if let note = e.trimmedNotes { Text(note).font(.footnote).foregroundStyle(Theme.muted).lineLimit(2) }
            }
            Spacer(minLength: 0)
            if planned && !Actions.isArrived(e, in: model.entries) && Calendar.current.isDateInToday(e.start) {
                Button("J'y suis") { model.arrive(at: e) }.buttonStyle(.bordered).font(.footnote.weight(.semibold))
            } else if e.isRunning {
                Image(systemName: "record.circle").foregroundStyle(Theme.accent).accessibilityLabel("En cours")
            }
        }
        .padding(12).background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Theme.card))
        .accessibilityElement(children: .combine)
    }

    private func timeText(_ e: Entry) -> String {
        let s = e.start.formatted(date: .omitted, time: .shortened)
        guard let end = e.end else { return "\(s) → en cours" }
        return "\(s) – \(end.formatted(date: .omitted, time: .shortened)) · \(end.timeIntervalSince(e.start).shortDuration)"
    }
}
