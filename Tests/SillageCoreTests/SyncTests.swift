import XCTest
@testable import SillageCore

final class SyncTests: XCTestCase {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    func e(_ title: String, at: Date? = nil) -> Entry {
        Entry(title: title, category: "Autre", kind: .actual, start: t0, end: t0.addingTimeInterval(600), modifiedAt: at)
    }

    func testStampNewChangedAndDeleted() {
        var a = e("a", at: t0), b = e("b", at: t0)
        let prev = SyncDoc(entries: [a, b])
        a.title = "a2"
        var cur = SyncDoc(entries: [a, e("c")])
        var tombs: [Tombstone] = []
        let now = t0.addingTimeInterval(100)
        XCTAssertTrue(SyncTracker.stamp(previous: prev, current: &cur, tombstones: &tombs, now: now))
        XCTAssertEqual(cur.entries[0].modifiedAt, now)
        XCTAssertEqual(cur.entries[1].modifiedAt, now)
        XCTAssertEqual(tombs.map(\.id), [b.id])
        // Sans changement : rien ne bouge.
        let prev2 = cur
        XCTAssertFalse(SyncTracker.stamp(previous: prev2, current: &cur, tombstones: &tombs, now: now.addingTimeInterval(5)))
    }

    func testRecreatedEntryClearsTombstone() {
        let a = e("a", at: t0)
        var cur = SyncDoc(entries: [a])
        var tombs = [Tombstone(kind: .entry, id: a.id, at: t0)]
        SyncTracker.stamp(previous: SyncDoc(entries: [a]), current: &cur, tombstones: &tombs, now: t0)
        XCTAssertTrue(tombs.isEmpty)
    }

    func testLastWriterWins() {
        var doc = SyncDoc(entries: [e("local", at: t0.addingTimeInterval(10))])
        var tombs: [Tombstone] = []
        var older = doc.entries[0]; older.title = "old"
        var newer = doc.entries[0]; newer.title = "new"
        XCTAssertFalse(SyncMerge.apply([SyncRecord(kind: .entry, id: older.id, modifiedAt: t0, entry: older)], to: &doc, tombstones: &tombs))
        XCTAssertEqual(doc.entries[0].title, "local")
        XCTAssertTrue(SyncMerge.apply([SyncRecord(kind: .entry, id: newer.id, modifiedAt: t0.addingTimeInterval(20), entry: newer)], to: &doc, tombstones: &tombs))
        XCTAssertEqual(doc.entries[0].title, "new")
        XCTAssertEqual(doc.entries[0].modifiedAt, t0.addingTimeInterval(20))
    }

    func testSameSecondConflictConvergesOnBothSides() {
        let a = e("version A", at: t0)
        var b = a
        b.title = "version B"
        var docA = SyncDoc(entries: [a]), docB = SyncDoc(entries: [b])
        var ta: [Tombstone] = [], tb: [Tombstone] = []
        let fromA = SyncMerge.dirty(doc: docA, tombstones: [], known: [:]), fromB = SyncMerge.dirty(doc: docB, tombstones: [], known: [:])
        SyncMerge.apply(fromB, to: &docA, tombstones: &ta)
        SyncMerge.apply(fromA, to: &docB, tombstones: &tb)
        XCTAssertEqual(docA, docB)
    }

    func testDeletionPropagatesAndDoesNotResurrect() {
        let a = e("a", at: t0)
        var doc = SyncDoc(entries: [a])
        var tombs: [Tombstone] = []
        let del = SyncRecord(kind: .entry, id: a.id, modifiedAt: t0.addingTimeInterval(5), deleted: true)
        XCTAssertTrue(SyncMerge.apply([del], to: &doc, tombstones: &tombs))
        XCTAssertTrue(doc.entries.isEmpty)
        // Une ancienne version qui arrive après ne ressuscite pas la donnée.
        XCTAssertFalse(SyncMerge.apply([SyncRecord(kind: .entry, id: a.id, modifiedAt: t0, entry: a)], to: &doc, tombstones: &tombs))
        XCTAssertTrue(doc.entries.isEmpty)
    }

    func testDirtyOnlyWhatServerDoesNotKnow() {
        let a = e("a", at: t0), b = e("b", at: t0.addingTimeInterval(9))
        let doc = SyncDoc(entries: [a, b])
        let known = [a.id.uuidString: t0, b.id.uuidString: t0]
        XCTAssertEqual(SyncMerge.dirty(doc: doc, tombstones: [], known: known).map(\.id), [b.id])
    }

    func testTwoDevicesConverge() {
        var mac = SyncDoc(entries: [e("seance", at: t0)])
        var mt: [Tombstone] = []
        var phone = SyncDoc(), pt: [Tombstone] = []
        SyncMerge.apply(SyncMerge.dirty(doc: mac, tombstones: mt, known: [:]), to: &phone, tombstones: &pt)
        phone.entries[0].title = "seance (tel)"; phone.entries[0].modifiedAt = t0.addingTimeInterval(30)
        SyncMerge.apply(SyncMerge.dirty(doc: phone, tombstones: pt, known: [:]), to: &mac, tombstones: &mt)
        XCTAssertEqual(mac, phone)
        XCTAssertEqual(mac.entries[0].title, "seance (tel)")
    }

    func testCryptoRoundTripAndTampering() throws {
        let keys = SyncKeys(secret: SyncKeys.newSecret())
        let rec = SyncRecord(kind: .entry, id: UUID(), modifiedAt: t0, entry: e("secret médical"))
        let blob = try SyncCrypto.seal([rec], device: "mac", keys: keys)
        XCTAssertFalse(blob.contains("secret"))
        let opened = try SyncCrypto.open(blob, keys: keys)
        XCTAssertEqual(opened.records, [rec])
        XCTAssertEqual(opened.device, "mac")
        // Un autre coffre ne peut pas lire.
        XCTAssertThrowsError(try SyncCrypto.open(blob, keys: SyncKeys(secret: SyncKeys.newSecret())))
        // Une altération est détectée.
        var bytes = Array(Data(base64Encoded: blob)!); bytes[bytes.count - 1] ^= 1
        XCTAssertThrowsError(try SyncCrypto.open(Data(bytes).base64EncodedString(), keys: keys))
        // Même secret → mêmes identifiants (les deux appareils tombent sur le même coffre).
        let again = SyncKeys(secret: Data(base64Encoded: "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=")!)
        XCTAssertEqual(again.vaultID, SyncKeys(secret: Data(base64Encoded: "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=")!).vaultID)
        XCTAssertNotEqual(again.vaultID, again.token)
    }

    func testPairingCodeRoundTripAndRejectsInsecure() {
        let secret = SyncKeys.newSecret()
        let code = PairingCode(server: URL(string: "https://sillage.wudstyz.fr")!, secret: secret)
        let back = PairingCode(urlString: code.urlString)
        XCTAssertEqual(back, code)
        XCTAssertNil(PairingCode(urlString: "sillage://pair?server=http://evil.example&key=\(PairingCode.base64URL(secret))"))
        XCTAssertNil(PairingCode(urlString: "https://example.com"))
    }
}

final class SyncCoordinatorTests: XCTestCase {
    func testMacAndPhoneConvergeThroughServer() async throws {
        let keys = SyncKeys(secret: SyncKeys.newSecret())
        let server = InMemoryTransport()
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        let a = Entry(title: "Séance", category: "Autre", kind: .actual, start: t0, end: nil, modifiedAt: t0)
        var mac = SyncDoc(entries: [a]), mt: [Tombstone] = [], ms = SyncState()
        var phone = SyncDoc(), pt: [Tombstone] = [], ps = SyncState()

        _ = try await SyncCoordinator.run(doc: &mac, tombstones: &mt, state: &ms, transport: server, keys: keys, device: "mac")
        let r1 = try await SyncCoordinator.run(doc: &phone, tombstones: &pt, state: &ps, transport: server, keys: keys, device: "iphone")
        XCTAssertTrue(r1.docChanged)
        XCTAssertEqual(phone.entries.count, 1)

        // Le téléphone arrête la séance ; le Mac la voit.
        phone.entries[0].end = t0.addingTimeInterval(3600); phone.entries[0].modifiedAt = t0.addingTimeInterval(3600)
        _ = try await SyncCoordinator.run(doc: &phone, tombstones: &pt, state: &ps, transport: server, keys: keys, device: "iphone")
        let r2 = try await SyncCoordinator.run(doc: &mac, tombstones: &mt, state: &ms, transport: server, keys: keys, device: "mac")
        XCTAssertTrue(r2.docChanged)
        XCTAssertEqual(mac.entries[0].end, t0.addingTimeInterval(3600))

        // Plus rien à échanger : la synchro est stable (pas d'écho).
        let r3 = try await SyncCoordinator.run(doc: &mac, tombstones: &mt, state: &ms, transport: server, keys: keys, device: "mac")
        XCTAssertEqual(r3.sent, 0)
        XCTAssertFalse(r3.docChanged)

        // Suppression sur le Mac → disparaît du téléphone.
        mac.entries.removeAll(); mt.append(Tombstone(kind: .entry, id: a.id, at: t0.addingTimeInterval(7200)))
        _ = try await SyncCoordinator.run(doc: &mac, tombstones: &mt, state: &ms, transport: server, keys: keys, device: "mac")
        _ = try await SyncCoordinator.run(doc: &phone, tombstones: &pt, state: &ps, transport: server, keys: keys, device: "iphone")
        XCTAssertTrue(phone.entries.isEmpty)
    }

    func testForeignBlocksAreIgnored() async throws {
        let server = InMemoryTransport()
        _ = try await server.push("pas du base64 chiffré")
        var doc = SyncDoc(), t: [Tombstone] = [], s = SyncState()
        let r = try await SyncCoordinator.run(doc: &doc, tombstones: &t, state: &s, transport: server,
                                              keys: SyncKeys(secret: SyncKeys.newSecret()), device: "x")
        XCTAssertEqual(r.received, 0)
        XCTAssertEqual(s.cursor, 1)
    }
}

@MainActor
final class SyncEngineTests: XCTestCase {
    final class Box { var doc = SyncDoc() }

    func makeEngine(_ dir: URL, _ box: Box, _ server: SyncTransport, secret: Data) throws -> SyncEngine {
        let engine = SyncEngine(fileURL: dir.appendingPathComponent("sync.json"),
                                secrets: FileSecretStore(url: dir.appendingPathComponent("sync.secret")),
                                getDoc: { box.doc }, setDoc: { box.doc = $0 })
        engine.transportOverride = server
        try engine.pair(server: URL(string: "https://example.test")!, secret: secret)
        return engine
    }

    func testTwoEnginesSyncThroughOneServer() async throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("sillage-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let server = InMemoryTransport(), secret = SyncKeys.newSecret()
        let macBox = Box(), phoneBox = Box()
        let mac = try makeEngine(tmp.appendingPathComponent("mac"), macBox, server, secret: secret)
        let phone = try makeEngine(tmp.appendingPathComponent("phone"), phoneBox, server, secret: secret)

        // Le Mac crée une séance ; l'iPhone la reçoit.
        macBox.doc.entries = [Entry(title: "Douche", category: "Hygiène", kind: .actual, start: Date(), end: nil)]
        if let stamped = mac.track(macBox.doc) { macBox.doc = stamped }
        await mac.syncNow()
        await phone.syncNow()
        XCTAssertEqual(phoneBox.doc.entries.map(\.title), ["Douche"])

        // L'iPhone l'arrête ; le Mac le voit, et la suppression se propage aussi.
        phoneBox.doc.entries[0].end = Date()
        if let stamped = phone.track(phoneBox.doc, now: SyncClock.now().addingTimeInterval(10)) { phoneBox.doc = stamped }
        await phone.syncNow()
        await mac.syncNow()
        XCTAssertNotNil(macBox.doc.entries.first?.end)

        macBox.doc.entries = []
        _ = mac.track(macBox.doc, now: SyncClock.now().addingTimeInterval(20))
        await mac.syncNow()
        await phone.syncNow()
        XCTAssertTrue(phoneBox.doc.entries.isEmpty)
        XCTAssertEqual(mac.status, .idle)
    }

    func testUnpairedEngineDoesNothing() async {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("sillage-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let engine = SyncEngine(fileURL: tmp.appendingPathComponent("sync.json"),
                                secrets: FileSecretStore(url: tmp.appendingPathComponent("sync.secret")),
                                getDoc: { SyncDoc() }, setDoc: { _ in })
        await engine.syncNow()
        XCTAssertEqual(engine.status, .off)
        XCTAssertFalse(engine.isPaired)
    }
}
