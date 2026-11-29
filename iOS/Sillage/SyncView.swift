import SwiftUI
import AVFoundation
import SillageCore

/// Réglages : relier cet iPhone au Mac (facultatif).
struct SyncView: View {
    @EnvironmentObject var model: MobileModel
    @Environment(\.dismiss) private var dismiss
    @State private var scanning = false
    @State private var pasted = ""
    @State private var confirmStop = false

    private var sync: SyncEngine { model.sync }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text("Facultatif. Sans synchronisation, Sillage fonctionne entièrement sur cet iPhone et rien n'est envoyé. Une fois relié à votre Mac, les deux se tiennent à jour. Les données sont chiffrées sur l'appareil avant l'envoi : le serveur ne peut pas les lire.")
                        .font(.footnote)
                }
                if sync.isPaired { pairedSection } else { unpairedSection }
                if let e = model.pairingError { Section { Label(e, systemImage: "exclamationmark.triangle.fill").foregroundStyle(Theme.warning) } }
                Section("À propos") {
                    Text("Sillage ne collecte aucune donnée, n'utilise aucun suivi et n'a pas de compte. Version \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")")
                        .font(.footnote).foregroundStyle(Theme.muted)
                }
            }
            .navigationTitle("Synchronisation")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Fermer") { dismiss() } } }
            .fullScreenCover(isPresented: $scanning) {
                ScannerScreen { code in scanning = false; if let code { model.requestPairing(code) } }
            }
            .alert("Relier à ce serveur ?", isPresented: Binding(get: { model.pendingPairing != nil }, set: { if !$0 { model.pendingPairing = nil } })) {
                Button("Relier") { model.confirmPairing() }
                Button("Annuler", role: .cancel) { model.pendingPairing = nil }
            } message: {
                Text("Vos données, chiffrées, seront échangées avec \(model.pendingPairing?.server.host ?? ""). Ne continuez que si ce code vient de votre propre Sillage sur Mac.")
            }
        }
    }

    private var unpairedSection: some View {
        Section("Relier à un Mac") {
            Button { scanning = true } label: { Label("Scanner le code QR du Mac", systemImage: "qrcode.viewfinder") }
            Text("Sur le Mac : Sillage → menu Sauvegarde → « Synchronisation avec l'iPhone… ».").font(.footnote).foregroundStyle(Theme.muted)
            DisclosureGroup("Coller un lien à la place") {
                TextField("sillage://pair?…", text: $pasted).textInputAutocapitalization(.never).autocorrectionDisabled()
                Button("Relier") { model.requestPairing(pasted); pasted = "" }.disabled(pasted.isEmpty)
            }
        }
    }

    private var pairedSection: some View {
        Group {
            Section("État") {
                HStack(spacing: 8) {
                    switch sync.status {
                    case .syncing: ProgressView(); Text("Synchronisation en cours…")
                    case .failed(let m): Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.warning); Text(m).font(.footnote)
                    default:
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(Color(hex: 0x2FAE78))
                        Text(sync.lastSync.map { "À jour · \($0.formatted(date: .omitted, time: .shortened))" } ?? "Relié")
                    }
                }
                if let host = sync.server?.host { LabeledContent("Serveur", value: host) }
                Button("Synchroniser maintenant") { Task { await sync.syncNow() } }
            }
            Section {
                Button("Arrêter la synchronisation…", role: .destructive) { confirmStop = true }
            } footer: { Text("Vos données restent sur cet iPhone.") }
            .confirmationDialog("Arrêter la synchronisation ?", isPresented: $confirmStop, titleVisibility: .visible) {
                Button("Arrêter et effacer les données du serveur", role: .destructive) { Task { await sync.unpair(deleteOnServer: true) } }
                Button("Arrêter seulement") { Task { await sync.unpair(deleteOnServer: false) } }
            }
        }
    }
}

// MARK: Lecteur de QR code

private struct ScannerScreen: View {
    let done: (String?) -> Void
    var body: some View {
        ZStack(alignment: .top) {
            ScannerView(onCode: { done($0) }).ignoresSafeArea()
            HStack {
                Text("Placez le code QR du Mac dans le cadre").font(.subheadline.weight(.semibold))
                    .padding(10).background(.ultraThinMaterial, in: Capsule())
                Spacer()
                Button("Annuler") { done(nil) }.padding(10).background(.ultraThinMaterial, in: Capsule())
            }.padding()
        }
    }
}

private struct ScannerView: UIViewControllerRepresentable {
    let onCode: (String) -> Void
    func makeUIViewController(context: Context) -> ScannerController { let c = ScannerController(); c.onCode = onCode; return c }
    func updateUIViewController(_ vc: ScannerController, context: Context) {}
}

private final class ScannerController: UIViewController, AVCaptureMetadataOutputObjectsDelegate {
    var onCode: ((String) -> Void)?
    private let session = AVCaptureSession()
    private var found = false

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: setup()
        case .notDetermined: AVCaptureDevice.requestAccess(for: .video) { ok in DispatchQueue.main.async { if ok { self.setup() } else { self.denied() } } }
        default: denied()
        }
    }

    private func denied() {
        let l = UILabel(); l.text = "L'accès à la caméra est refusé.\nAutorisez-le dans Réglages → Sillage, ou collez le lien à la place."
        l.numberOfLines = 0; l.textAlignment = .center; l.textColor = .white; l.frame = view.bounds.insetBy(dx: 24, dy: 0)
        l.autoresizingMask = [.flexibleWidth, .flexibleHeight]; view.addSubview(l)
    }

    private func setup() {
        guard let device = AVCaptureDevice.default(for: .video), let input = try? AVCaptureDeviceInput(device: device),
              session.canAddInput(input) else { return denied() }
        session.addInput(input)
        let output = AVCaptureMetadataOutput()
        guard session.canAddOutput(output) else { return denied() }
        session.addOutput(output)
        output.setMetadataObjectsDelegate(self, queue: .main)
        output.metadataObjectTypes = [.qr]
        let layer = AVCaptureVideoPreviewLayer(session: session)
        layer.frame = view.bounds; layer.videoGravity = .resizeAspectFill
        view.layer.addSublayer(layer)
        DispatchQueue.global(qos: .userInitiated).async { self.session.startRunning() }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        view.layer.sublayers?.first { $0 is AVCaptureVideoPreviewLayer }?.frame = view.bounds
    }

    override func viewWillDisappear(_ animated: Bool) { super.viewWillDisappear(animated); session.stopRunning() }

    func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput objects: [AVMetadataObject], from connection: AVCaptureConnection) {
        guard !found, let text = (objects.first as? AVMetadataMachineReadableCodeObject)?.stringValue,
              text.hasPrefix("sillage://") else { return }
        found = true
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        onCode?(text)
    }
}
