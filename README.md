# 🖥️ MacMirror (SMART Mirror Native for macOS)

[![Platform: macOS 13+ (Apple Silicon arm64)](https://img.shields.io/badge/Platform-macOS%2013%2B%20(native%20arm64)-purple.svg)](https://github.com/mrgoldsmitt/MacMirror)
[![Swift 5.9+](https://img.shields.io/badge/Swift-5.9%2B-orange.svg)](https://swift.org)
[![WebRTC M158 arm64](https://img.shields.io/badge/WebRTC-M158%20arm64-green.svg)](https://github.com/stasel/WebRTC)
[![License: CC BY-NC 4.0](https://img.shields.io/badge/License-CC%20BY--NC%204.0-blue.svg)](https://creativecommons.org/licenses/by-nc/4.0/)

**MacMirror (`SMART Mirror Native.app`)** ist eine vollständig native macOS-Neuentwicklung (`arm64` Apple Silicon, Swift, SwiftUI, AppKit, `ScreenCaptureKit`, `CryptoKit`, `Network.framework`, natives `WebRTC.framework` M158) der **SMART Mirror App** (`v2.49.1.50573`).

Das Projekt entstand durch eine systematische Reverse-Engineering-Analyse der originalen x86_64-Qt6-Binärdatei mithilfe von **REA (`reverse-engineer-anything`)** und **Ghidra 12.1.4**, um sämtliche macOS-Architekturfehler, Rosetta-2-Flaschenhälse, deaktivierte macOS-Funktionen (60 FPS, Systemaudio-Stummschaltung, macOS-System-Proxys) und Whiteboard-Darstellungsfehler auf modernen Macs zu beheben – inklusive vollständig rekonstruiertem **DisplayNote Montage XMPP/WSS/WebRTC-Protokoll**.

---

## ✨ Behobene Fehler gegenüber der originalen SMART Mirror App (v2.49.1)

| # | Fehler in der originalen `SMART Mirror App.app` (v2.49.1) | Behebung in `MacMirror` (`SMART Mirror Native.app`) |
| :- | :--- | :--- |
| **1** | **Intel-only Binary (`x86_64`) erzwingt Rosetta 2** (inkl. `libdn-analytics`, `libQXmppQt6`, `libx265`, OpenSSL) | Komplett nativ für **Apple Silicon (`arm64`)** kompiliert – keine Rosetta-Emulation, minimale CPU- und Akku-Last. |
| **2** | **`ClientSettings.dn` mit `0777` (`rwxrwxrwx`) im signierten App-Bundle** (`Contents/MacOS/ClientSettings.dn`) | Entschlüsselt `ClientSettings.dn` schreibgeschützt und speichert Einstellungen signaturkonform unter `~/Library/Application Support/SMARTMirrorNative/user_settings.json`. |
| **3** | **60 FPS High Frame Rate auf macOS deaktiviert** (`AudioVideoSettingsPanel.qml:54` versteckt hinter `Qt.platform.os === "windows"`) | Auf macOS freigeschaltet: `SCStreamConfiguration.minimumFrameInterval = CMTime(value: 1, timescale: 60)` für 720p, 1080p und 4K. |
| **4** | **Systemaudio-Stummschaltung auf macOS entfernt & alter `ACE.driver`** (`ShareScreenToolbar.qml:74` & `AudioVideoSettingsPanel.qml:86`) | Natives **`ScreenCaptureKit` Audio-Capture** (48 kHz Stereo, `excludesCurrentProcessAudio = true`) + Live-Mute-Schalter in der Floating-Toolbar ohne externe Treiber. |
| **5** | **macOS System-Proxy & PAC Auto-Config deaktiviert** (`ProxySettingsPanel.qml:31-56` nur für Windows sichtbar) | Liest macOS-Systemproxys und PAC-Skripte nativ über `SystemConfiguration` (`SCDynamicStoreCopyProxies`) aus. |
| **6** | **Whiteboard-Fenster-Flackern & 1-Pixel-Größenfehler** (`WhiteboardWindow.qml:22,85` `Screen.width - 1` + 10ms Close/Reopen-Timer) | Natives rahmenloses AppKit-`NSWindow` (`isOpaque = false`, `hasShadow = false`, `ignoresMouseEvents = true` im Maus-Modus) löscht Zeichnungen sofort ohne Flackern. |
| **7** | **`QSharedMemory`-Lock verhindert Neustart nach Absturz** (`_main` `QSharedMemory("SMART Mirror App")`) | Ersetzt durch natives macOS AppKit / `NSRunningApplication` Lifecycle-Management. |
| **8** | **Tippfehler verhindert ZIP-Download-Status in Shared Items** (`SharedItemsPanel.qml:306` `Media.Type` statt `Media.TypeZip`) | Behoben durch typsicheres `SharedMediaItem.MediaType.zip` inkl. Unit-Test. |
| **9** | **Veraltete OpenGL-Pipeline & deprecated `CGDisplayStream`** | Ersetzt durch Metal-beschleunigtes SwiftUI `Canvas` und `ScreenCaptureKit` (`SCStream`) + kontinuierlichen Live-Fallback-Timer. |
| **10** | **Veraltetes OpenSSL 1.1.1 im Bundle (`libcrypto.1.1.dylib`)** | Ersetzt durch macOS `CryptoKit`, `CommonCrypto` und `URLSessionWebSocketTask` (TLS 1.3). |

---

## 🔍 Rekonstruierte Protokoll- & Krypto-Architektur (v1.2.0)

1. **`ClientSettings.dn` (AES-256-CBC)**:
   - Schlüsselableitung: `SHA256(QSslKey::toPem(":/certificates/montagebox_key-nopass.pem"))`
   - Format: `<base64_iv> <base64_ciphertext>`
   - Entschlüsselte Endpunkte: `xmpp.displaynote.com:443` (Node `mco.2.49`), `https://montage.displaynote.com`, `https://stun-turn-rest-api.displaynote.com`, `stun:stun.l.google.com:19302`.
2. **`TEA::encrypt` / `TEA::decrypt` (32-Runden Tiny Encryption Algorithm)**:
   - `delta = 0x9e3779b9`, Key = `"Please enter here your installer code"`, Big-Endian 32-Bit-Packing mit Längenpräfix.
3. **`MeetingIDFactory` & Echtes DisplayNote Montage Signaling (`SignalingClient`)**:
   - **6–8-stellige Sitzungs-ID & Raumnamen (`XMPPClient`)**: Echter RFC 6120 XMPP-Client über `CFStream` mit **STARTTLS** (`xmpp.displaynote.com:443`), `SASL PLAIN` (`\0mco.2.49\0LL1npSzYin7scJ8R`), Resource Bind (`X/{UUID}`), `RequestReceiverJidIq` an `meetings.swoodle.service.xmpp.displaynote.com` sowie automatischem `<montage-signaling>`-Tunnel als Fallback bei getrennten VLANs.
   - **10-stellige Sitzungs-ID & lokale Empfänger (`LocalWebSocketClient`)**: Direkt-IP-Auflösung (32-Bit-IPv4 $\leftrightarrow$ 10-stellige ID) und lokaler Secure WebSocket (`wss://<ip>:<port>`) mit Binary-WebSocket-Frames (`local-subscription` $\rightarrow$ `connect` $\rightarrow$ `connected_to_montage`) inkl. Akzeptanz selbstsignierter Empfängerzertifikate.
   - **Natives WebRTC-Streaming (`WebRTCManager` + `StunTurnClient`)**: Dynamische TURN/STUN-Credentials via `stun-turn-rest-api.displaynote.com` (`x-stunturn-rnd` + HMAC-SHA1 `x-stunturn-rnd-sig`), natives `arm64` **`WebRTC.framework` (M158)** (`RTCPeerConnectionFactory`, `RTCVideoSource(forScreenCast: true)`, `RTCCVPixelBuffer`), DisplayNote Signaling (`call-up`, `accept-call`, `negotiating`, `track-uuid` – `callId` ohne `{}` entsprechend `QUuid::WithoutBraces`, H.264-SDP-Priorisierung & `b=AS:4044` bei 1080p) sowie NV12-Fallback-Frame-Streaming (`makeNV12PixelBuffer`) falls macOS-TCC-Rechte noch ausstehen.
   - **`DEMO` / `000000`-Modus & Diagnose-Logging (`FileLogger`)**: Nur `DEMO` / `000000` nutzt den lokalen Simulator (kein stilles Simulator-Fallback mehr bei echten IDs). Persistentes Rotations-Log unter `~/Library/Application Support/SMARTMirrorNative/logs/macmirror.log` plus eingebauter **Live-Verbindungstest (XMPP + STUN/TURN)** in der UI. **11 XCTests** verifizieren Krypto, Protokoll, SDP-Optimierung, NV12-Konvertierung und Live-Server-Handshakes.

---

## 🚀 Installation & Build

### Option 1: Fertiges `.dmg` Disk Image installieren
1. Lade `SMART-Mirror-Native-macOS-arm64.dmg` herunter oder öffne es im Projektordner.
2. Ziehe **SMART Mirror Native.app** in den Ordner **Applications**.

### Option 2: Aus dem Quellcode bauen
```bash
git clone https://github.com/mrgoldsmitt/MacMirror.git
cd MacMirror
swift test
./bundle_app.sh
open "SMART Mirror Native.app"
```

---

## 📜 Lizenz (CC BY-NC 4.0)

Dieses Projekt steht unter der Lizenz **Creative Commons Attribution-NonCommercial 4.0 International (CC BY-NC 4.0)**.

- **Autor:** **Sebastian Schmidt ([mrgoldsmitt](https://github.com/mrgoldsmitt))**
- **Erlaubt:** Kopieren, Weitergeben und Verändern/Anpassen des Codes für **nicht-kommerzielle** Zwecke (z. B. Bildung, Schule, Forschung, privater Einsatz).
- **Bedingung:** Namensnennung des Autors (**Sebastian Schmidt / mrgoldsmitt**) und Hinweis auf Änderungen. **Keine kommerzielle Nutzung.**

Siehe [LICENSE](LICENSE) oder [https://creativecommons.org/licenses/by-nc/4.0/](https://creativecommons.org/licenses/by-nc/4.0/).
