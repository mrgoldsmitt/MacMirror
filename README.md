# 🖥️ MacMirror (SMART Mirror Native for macOS)

[![Platform: macOS 13+ (Apple Silicon arm64)](https://img.shields.io/badge/Platform-macOS%2013%2B%20(native%20arm64)-purple.svg)](https://github.com/mrgoldsmitt/MacMirror)
[![Swift 5.9+](https://img.shields.io/badge/Swift-5.9%2B-orange.svg)](https://swift.org)
[![License: CC BY-NC 4.0](https://img.shields.io/badge/License-CC%20BY--NC%204.0-blue.svg)](https://creativecommons.org/licenses/by-nc/4.0/)

**MacMirror (`SMART Mirror Native.app`)** ist eine vollständig native macOS-Neuentwicklung (`arm64` Apple Silicon, Swift, SwiftUI, AppKit, `ScreenCaptureKit`, `CryptoKit`, `Network.framework`) der **SMART Mirror App** (`v2.49.1.50573`).

Das Projekt entstand durch eine systematische Reverse-Engineering-Analyse der originalen x86_64-Qt6-Binärdatei mithilfe von **REA (`reverse-engineer-anything`)** und **Ghidra 12.1.4**, um sämtliche macOS-Architekturfehler, Rosetta-2-Flaschenhälse, deaktivierte macOS-Funktionen (60 FPS, Systemaudio-Stummschaltung, macOS-System-Proxys) und Whiteboard-Darstellungsfehler auf modernen Macs zu beheben.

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

## 🔍 Rekonstruierte Protokoll- & Krypto-Architektur

1. **`ClientSettings.dn` (AES-256-CBC)**:
   - Schlüsselableitung: `SHA256(QSslKey::toPem(":/certificates/montagebox_key-nopass.pem"))`
   - Format: `<base64_iv> <base64_ciphertext>`
   - Entschlüsselte Endpunkte: `xmpp.displaynote.com:443` (Node `mco.2.49`), `https://montage.displaynote.com`, `https://stun-turn-rest-api.displaynote.com`, `stun:stun.l.google.com:19302`.
2. **`TEA::encrypt` / `TEA::decrypt` (32-Runden Tiny Encryption Algorithm)**:
   - `delta = 0x9e3779b9`, Key = `"Please enter here your installer code"`, Big-Endian 32-Bit-Packing mit Längenpräfix.
3. **`MeetingIDFactory`**:
   - **10-stellige Sitzungs-ID**: Kodiert eine 32-Bit-IPv4-Adresse (z. B. `3232235826` $\leftrightarrow$ `192.168.1.50`) für direkte lokale Secure-WebSocket-Verbindungen (`wss://<ip>:8443`).
   - **6–8-stellige Sitzungs-ID & Raumnamen**: Bonjour mDNS (`_montage._tcp.local.`) + DisplayNote Cloud/XMPP-Signaling.
   - **`DEMO`-Modus**: Integrierter lokaler Loopback-Empfänger mit automatischem Live-Screen-Capture zum sofortigen Testen auf dem Mac ohne physisches SMART Board.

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
