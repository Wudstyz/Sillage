// swift-tools-version: 5.9
import PackageDescription

// Le cœur de Sillage (modèle, calculs, synchronisation) partagé avec l'app Mac : « Sources/SillageCore » est lié ici
// (lien symbolique) pour que l'app iPhone ne dépende que de ce qui s'exécute sur iOS.
let package = Package(
    name: "SillageCore",
    platforms: [.iOS(.v16), .macOS(.v13)],
    products: [.library(name: "SillageCore", targets: ["SillageCore"])],
    targets: [.target(name: "SillageCore")]
)
