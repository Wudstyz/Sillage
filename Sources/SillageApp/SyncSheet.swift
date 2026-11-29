import SwiftUI
import AppKit
import CoreImage.CIFilterBuiltins
import SillageCore

/// Fenêtre « Synchronisation » : relier l'iPhone (facultatif). Les données sont chiffrées sur le Mac avant de partir ;
/// le serveur ne voit que des blocs illisibles.
struct SyncSheet: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @AppStorage("syncServer") private var serverText = "https://sillage.wudstyz.fr"
    @State private var showCode = false
    @State private var error: String?
    @State private var deleteOnServer = true
    @State private var confirmStop = false

    private var sync: SyncEngine { model.sync }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 10) {
                Image(systemName: "iphone.gen3.radiowaves.left.and.right").font(.system(size: 22)).foregroundStyle(Theme.accent)
                Text("Synchronisation avec l'iPhone").font(Theme.rounded(22, .bold)).foregroundStyle(Theme.ink)
                Spacer()
                Button("Fermer") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            introCard
            if sync.isPaired { statusCard; codeCard } else { enableCard }
            if let error {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(Theme.rounded(12, .medium)).foregroundStyle(Theme.warning).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(22)
        .frame(width: 580)
        .background(Theme.background)
        .tint(Theme.accent)
        .fontDesign(.rounded)
    }

    private var introCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Retrouver sa journée sur le téléphone").sectionLabel()
            Text("Facultatif. Tant que vous ne l'activez pas, rien ne quitte votre Mac. Une fois activée, une séance lancée sur l'iPhone apparaît ici, et inversement. Tout est **chiffré sur l'appareil** (AES‑256) avant d'être envoyé : la clé n'existe que sur vos appareils, le serveur ne peut lire ni vos titres, ni vos horaires.")
                .font(Theme.rounded(13)).foregroundStyle(Theme.ink).fixedSize(horizontal: false, vertical: true)
        }
        .card()
    }

    private var enableCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Activer").sectionLabel()
            HStack {
                Text("Serveur").font(Theme.rounded(13, .semibold))
                TextField("https://…", text: $serverText).textFieldStyle(.roundedBorder).autocorrectionDisabled()
            }
            Text("Vous pouvez héberger votre propre serveur : le code est dans le dossier « server » du dépôt.")
                .font(Theme.rounded(11)).foregroundStyle(Theme.muted)
            Button("Activer et afficher le code à scanner") { enable() }
                .buttonStyle(.borderedProminent)
        }
        .card()
    }

    private var statusCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("État").sectionLabel()
            HStack(spacing: 8) {
                switch sync.status {
                case .syncing: ProgressView().controlSize(.small); Text("Synchronisation en cours…")
                case .failed(let m): Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.warning); Text(m)
                default:
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.color(for: "Loisirs"))
                    Text(sync.lastSync.map { "À jour · dernière synchronisation à \($0.formatted(date: .omitted, time: .shortened))" } ?? "Activée")
                }
            }
            .font(Theme.rounded(13, .medium)).foregroundStyle(Theme.ink).fixedSize(horizontal: false, vertical: true)
            if let server = sync.server { Text(server.host ?? server.absoluteString).font(Theme.rounded(11)).foregroundStyle(Theme.muted) }
            HStack {
                Button("Synchroniser maintenant") { Task { await sync.syncNow() } }
                Spacer()
                Button("Arrêter la synchronisation…", role: .destructive) { confirmStop = true }
            }
        }
        .card()
        .confirmationDialog("Arrêter la synchronisation ?", isPresented: $confirmStop, titleVisibility: .visible) {
            Button("Arrêter et effacer les données du serveur", role: .destructive) { stop(deleteRemote: true) }
            Button("Arrêter seulement") { stop(deleteRemote: false) }
            Button("Annuler", role: .cancel) {}
        } message: {
            Text("Vos données restent sur ce Mac. L'iPhone gardera les siennes mais ne se mettra plus à jour.")
        }
    }

    private var codeCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Relier un iPhone").sectionLabel()
            if showCode, let code = sync.pairingCode() {
                HStack(alignment: .top, spacing: 16) {
                    if let image = Self.qr(code.urlString) {
                        Image(nsImage: image).interpolation(.none).resizable().frame(width: 190, height: 190)
                            .padding(8).background(Color.white).clipShape(RoundedRectangle(cornerRadius: 10))
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Ouvrez Sillage sur l'iPhone, puis « Relier à un Mac » et scannez ce code.").font(Theme.rounded(13)).foregroundStyle(Theme.ink)
                        Text("Ce code contient la clé de chiffrement : ne le partagez pas, ne le photographiez pas.")
                            .font(Theme.rounded(11, .medium)).foregroundStyle(Theme.warning)
                        Button("Copier le lien (sans QR)") {
                            NSPasteboard.general.clearContents(); NSPasteboard.general.setString(code.urlString, forType: .string)
                        }
                        Button("Masquer") { showCode = false }
                    }
                }
            } else {
                Button("Afficher le code à scanner") { showCode = true }
            }
        }
        .card()
    }

    private func enable() {
        error = nil
        guard let url = URL(string: serverText.trimmingCharacters(in: .whitespaces)), url.scheme == "https", url.host != nil else {
            error = "L'adresse du serveur doit commencer par https://"; return
        }
        do { try sync.pair(server: url, secret: SyncKeys.newSecret()); sync.start(); showCode = true }
        catch { self.error = "Impossible d'enregistrer la clé : \(error.localizedDescription)" }
    }

    private func stop(deleteRemote: Bool) {
        showCode = false
        Task { await sync.unpair(deleteOnServer: deleteRemote) }
    }

    static func qr(_ text: String) -> NSImage? {
        let f = CIFilter.qrCodeGenerator()
        f.message = Data(text.utf8); f.correctionLevel = "M"
        guard let out = f.outputImage?.transformed(by: CGAffineTransform(scaleX: 8, y: 8)) else { return nil }
        let rep = NSCIImageRep(ciImage: out)
        let img = NSImage(size: rep.size); img.addRepresentation(rep)
        return img
    }
}

private extension View {
    func card() -> some View {
        self.padding(14).frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Theme.card))
    }
}
