# Synchronisation Mac ⇄ iPhone / Mac ⇄ iPhone sync

*(Français d'abord, English below.)*

## En bref

La synchronisation est **facultative**. Sans elle, Sillage (Mac comme iPhone) fonctionne entièrement en local et n'envoie rien. Une fois activée sur le Mac (**⇧⌘Y**, ou le bouton « Synchroniser avec l'iPhone » de la barre latérale), un **code QR** apparaît : on le scanne avec l'app iPhone et les deux se tiennent à jour (séances lancées ou arrêtées, rendez-vous, objectifs, séries). Environ 15 secondes de délai tant que les deux apps sont ouvertes ; au retour au premier plan, l'iPhone rattrape tout de suite.

## Ce que voit le serveur : rien

- Les données sont **chiffrées sur l'appareil** (AES‑256‑GCM) avant l'envoi. La clé (256 bits, tirée au hasard sur le Mac) voyage uniquement dans le QR code ; elle n'est jamais envoyée au serveur.
- Du secret, chaque appareil dérive par HKDF‑SHA256 : la clé de chiffrement, un **identifiant de coffre** et un **jeton d'accès**. Le serveur ne connaît que l'identifiant et l'empreinte (SHA‑256) du jeton : impossible d'en tirer la clé.
- Le serveur range des blocs opaques dans l'ordre d'arrivée. Il ne connaît ni titres, ni horaires, ni catégories, ni notes. Il voit seulement qu'un coffre existe, la taille des blocs et l'heure des échanges.
- Le secret est dans le Trousseau de l'iPhone (jamais sauvegardé sur iCloud) et dans un fichier privé (`sync.secret`, droits 0600) sur le Mac.
- « Arrêter la synchronisation » peut **effacer le coffre sur le serveur**.
- Un lien/QR d'appairage est toujours **confirmé** sur l'iPhone (« Relier à ce serveur ? »), car il désigne le serveur qui recevra les données.

## Comment les deux appareils se mettent d'accord

Chaque donnée porte sa date de dernière modification (à la seconde) ; en cas de modification des deux côtés, la plus récente l'emporte (à égalité exacte, tous les appareils départagent de la même façon). Une suppression est une « pierre tombale » datée, pour qu'une donnée supprimée ne revienne pas. Les occurrences d'une série ont un identifiant stable : deux appareils qui les génèrent chacun de leur côté ne créent pas de doublons.

## Serveur

`server/` : un petit serveur Node.js **sans dépendance** (~130 lignes), avec tests (`node --test`) et un `Dockerfile`. Il suffit d'un nom de domaine en HTTPS devant (nginx + certbot) : on peut héberger le sien et saisir son adresse dans la fenêtre de synchronisation du Mac. Limites : 10 coffres par serveur, 64 Mo par coffre, blocs de 1 Mo maximum.

```bash
cd server && node --test                      # tests
docker build -t sillage-sync . && docker run -d -p 127.0.0.1:7080:7080 -v sillage:/data sillage-sync
```

API : `GET|POST /v1/vaults/<id>/log` (en-tête `Authorization: Bearer <jeton>`), `DELETE /v1/vaults/<id>/`, `GET /health`.

## L'app iPhone

Projet dans `iOS/` (généré avec [XcodeGen](https://github.com/yonaskolb/XcodeGen) : `cd iOS && xcodegen generate`), SwiftUI, iOS 16+, partage le cœur `SillageCore` avec l'app Mac. Pour l'App Store :

- aucune donnée collectée, aucun suivi, aucun compte (`PrivacyInfo.xcprivacy` fourni) ; HTTPS uniquement ;
- la caméra sert uniquement à scanner le QR code (texte d'usage fourni) ;
- à renseigner au moment de l'envoi : l'équipe de développement (compte Apple Developer), la **politique de confidentialité** (URL), l'identifiant de l'app, et le questionnaire de **conformité export / chiffrement** d'App Store Connect (l'app chiffre des données avec AES‑256 : réponse « oui, chiffrement standard » puis exemption pour le grand public ; à vérifier selon votre situation).

---

## In short (English)

Sync is **optional**. Without it, Sillage runs entirely on-device and sends nothing. Enable it on the Mac (**⇧⌘Y**), scan the **QR code** with the iPhone app, and both stay in sync (~15 s while both apps are open). Data is **end-to-end encrypted** (AES‑256‑GCM, key derived with HKDF from a 256-bit secret that only travels in the QR code); the server only stores opaque blobs. Conflicts resolve per record, last writer wins; deletions propagate as dated tombstones. The server (`server/`) is a dependency-free Node.js relay you can self-host behind HTTPS. The iPhone app lives in `iOS/` (XcodeGen + SwiftUI, shares `SillageCore`).
