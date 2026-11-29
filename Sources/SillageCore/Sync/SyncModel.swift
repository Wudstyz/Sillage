import Foundation

// Synchronisation entre appareils : chaque donnée porte la date de sa dernière modification (`modifiedAt`, à la seconde).
// Quand deux appareils ont modifié la même donnée, la plus récente l'emporte. Une suppression est une « pierre tombale »
// datée, pour qu'elle se propage et qu'une donnée supprimée ne revienne pas.

public enum RecordKind: String, Codable, Sendable { case entry, series, goal }

public struct Tombstone: Codable, Equatable, Sendable {
    public var kind: RecordKind
    public var id: UUID
    public var at: Date
    public init(kind: RecordKind, id: UUID, at: Date) { self.kind = kind; self.id = id; self.at = at }
}

/// Les données synchronisées : rendez-vous et séances, séries, objectifs.
public struct SyncDoc: Equatable, Sendable {
    public var entries: [Entry]
    public var series: [Series]
    public var goals: [Goal]
    public init(entries: [Entry] = [], series: [Series] = [], goals: [Goal] = []) {
        self.entries = entries; self.series = series; self.goals = goals
    }
}

/// Un changement échangé avec les autres appareils : une donnée (créée ou modifiée) ou sa suppression.
public struct SyncRecord: Codable, Equatable, Sendable {
    public var kind: RecordKind
    public var id: UUID
    public var modifiedAt: Date
    public var deleted: Bool
    public var entry: Entry?
    public var series: Series?
    public var goal: Goal?

    public init(kind: RecordKind, id: UUID, modifiedAt: Date, deleted: Bool = false,
                entry: Entry? = nil, series: Series? = nil, goal: Goal? = nil) {
        self.kind = kind; self.id = id; self.modifiedAt = modifiedAt; self.deleted = deleted
        self.entry = entry; self.series = series; self.goal = goal
    }
}

public enum SyncClock {
    /// L'instant présent arrondi à la seconde (la précision conservée dans les fichiers et les échanges).
    public static func now() -> Date { Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970)) }
}

protocol Stampable: Equatable, Codable {
    var id: UUID { get }
    var modifiedAt: Date? { get set }
    /// Le même contenu, sans la date de modification (pour savoir si une donnée a vraiment changé).
    var withoutStamp: Self { get }
}

extension Entry: Stampable {
    var withoutStamp: Entry { var c = self; c.modifiedAt = nil; return c }
}
extension Series: Stampable {
    /// `generatedThrough` n'est pas une modification de l'utilisateur : chaque appareil génère les occurrences de son côté.
    var withoutStamp: Series { var c = self; c.modifiedAt = nil; c.template.modifiedAt = nil; c.generatedThrough = .distantPast; return c }
}
extension Goal: Stampable {
    var withoutStamp: Goal { var c = self; c.modifiedAt = nil; return c }
}

public enum SyncTracker {
    /// Compare le document courant à sa version précédente : ce qui a changé ou vient d'être créé reçoit `now`,
    /// ce qui a disparu devient une pierre tombale, ce qui est inchangé garde sa date. Renvoie vrai si quelque chose a changé.
    @discardableResult
    public static func stamp(previous: SyncDoc, current: inout SyncDoc, tombstones: inout [Tombstone], now: Date) -> Bool {
        var changed = false
        changed = stampArray(previous.entries, &current.entries, .entry, &tombstones, now) || changed
        changed = stampArray(previous.series, &current.series, .series, &tombstones, now) || changed
        changed = stampArray(previous.goals, &current.goals, .goal, &tombstones, now) || changed
        return changed
    }

    private static func stampArray<T: Stampable>(_ previous: [T], _ current: inout [T], _ kind: RecordKind,
                                                 _ tombstones: inout [Tombstone], _ now: Date) -> Bool {
        var changed = false
        let old = Dictionary(previous.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for i in current.indices {
            if let p = old[current[i].id] {
                if current[i].withoutStamp == p.withoutStamp {
                    if current[i].modifiedAt != p.modifiedAt { current[i].modifiedAt = p.modifiedAt; changed = true }
                } else {
                    current[i].modifiedAt = now; changed = true
                }
            } else {
                current[i].modifiedAt = now; changed = true
            }
        }
        let present = Set(current.map(\.id))
        for p in previous where !present.contains(p.id) {
            tombstones.removeAll { $0.kind == kind && $0.id == p.id }
            tombstones.append(Tombstone(kind: kind, id: p.id, at: now))
            changed = true
        }
        // Une donnée recréée (annulation, restauration) n'est plus « supprimée ».
        let before = tombstones.count
        tombstones.removeAll { $0.kind == kind && present.contains($0.id) }
        return changed || tombstones.count != before
    }

    /// À l'activation de la synchronisation : les données qui n'ont pas encore de date en reçoivent une.
    @discardableResult
    public static func stampMissing(_ doc: inout SyncDoc, now: Date) -> Bool {
        var changed = false
        for i in doc.entries.indices where doc.entries[i].modifiedAt == nil { doc.entries[i].modifiedAt = now; changed = true }
        for i in doc.series.indices where doc.series[i].modifiedAt == nil { doc.series[i].modifiedAt = now; changed = true }
        for i in doc.goals.indices where doc.goals[i].modifiedAt == nil { doc.goals[i].modifiedAt = now; changed = true }
        return changed
    }

    /// Les pierres tombales trop anciennes ne servent plus (un appareil resté éteint des mois n'est pas pris en compte).
    public static func prune(_ tombstones: inout [Tombstone], olderThan limit: Date) {
        tombstones.removeAll { $0.at < limit }
    }
}

public enum SyncMerge {
    /// Applique des changements venus d'un autre appareil : pour chaque donnée, la modification la plus récente l'emporte.
    /// À date égale, la version locale est gardée. Renvoie vrai si le document local a changé.
    @discardableResult
    public static func apply(_ records: [SyncRecord], to doc: inout SyncDoc, tombstones: inout [Tombstone]) -> Bool {
        var changed = false
        for r in records.sorted(by: { $0.modifiedAt < $1.modifiedAt }) {
            switch r.kind {
            case .entry: changed = mergeOne(r, r.entry, &doc.entries, &tombstones) || changed
            case .series:
                let before = doc.series.first { $0.id == r.id }?.generatedThrough
                changed = mergeOne(r, r.series, &doc.series, &tombstones) || changed
                if let before, let i = doc.series.firstIndex(where: { $0.id == r.id }), doc.series[i].generatedThrough < before {
                    doc.series[i].generatedThrough = before   // on ne « perd » jamais des occurrences déjà générées
                }
            case .goal: changed = mergeOne(r, r.goal, &doc.goals, &tombstones) || changed
            }
        }
        return changed
    }

    private static func canonical<T: Encodable>(_ value: T) -> String {
        let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601; e.outputFormatting = [.sortedKeys]
        return (try? e.encode(value)).flatMap { String(data: $0, encoding: .utf8) } ?? ""
    }

    private static func mergeOne<T: Stampable>(_ r: SyncRecord, _ payload: T?, _ array: inout [T],
                                               _ tombstones: inout [Tombstone]) -> Bool {
        let index = array.firstIndex { $0.id == r.id }
        let tombstone = tombstones.first { $0.kind == r.kind && $0.id == r.id }
        let localStamp: Date? = index.map { array[$0].modifiedAt ?? .distantPast } ?? tombstone?.at
        if let localStamp {
            if r.modifiedAt < localStamp { return false }
            if r.modifiedAt == localStamp {
                // Égalité à la seconde : tous les appareils doivent départager de la même façon, sinon ils divergent.
                // Une suppression l'emporte ; sinon, le contenu au tri le plus grand.
                if index == nil { return false }              // déjà supprimé ici, ou rien à comparer
                guard r.deleted || (payload.map { Self.canonical($0) > Self.canonical(array[index!]) } ?? false) else { return false }
            }
        }

        tombstones.removeAll { $0.kind == r.kind && $0.id == r.id }
        if r.deleted {
            if let index { array.remove(at: index) }
            tombstones.append(Tombstone(kind: r.kind, id: r.id, at: r.modifiedAt))
            return true
        }
        guard var item = payload else { return false }
        item.modifiedAt = r.modifiedAt
        if let index { array[index] = item } else { array.append(item) }
        return true
    }

    /// Ce qu'il reste à envoyer : les données et suppressions dont la version n'est pas celle que le serveur connaît.
    /// `known` : pour chaque identifiant, la date de la version connue du serveur.
    public static func dirty(doc: SyncDoc, tombstones: [Tombstone], known: [String: Date]) -> [SyncRecord] {
        var out: [SyncRecord] = []
        for e in doc.entries { if let at = e.modifiedAt, known[e.id.uuidString] != at { out.append(SyncRecord(kind: .entry, id: e.id, modifiedAt: at, entry: e)) } }
        for s in doc.series { if let at = s.modifiedAt, known[s.id.uuidString] != at { out.append(SyncRecord(kind: .series, id: s.id, modifiedAt: at, series: s)) } }
        for g in doc.goals { if let at = g.modifiedAt, known[g.id.uuidString] != at { out.append(SyncRecord(kind: .goal, id: g.id, modifiedAt: at, goal: g)) } }
        for t in tombstones where known[t.id.uuidString] != t.at { out.append(SyncRecord(kind: t.kind, id: t.id, modifiedAt: t.at, deleted: true)) }
        return out.sorted { $0.modifiedAt < $1.modifiedAt }
    }
}
