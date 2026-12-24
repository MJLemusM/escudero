# AGENTS.md

Instructions for AI coding agents (Claude Code, Codex, Cursor, Gemini CLI, GitHub Copilot and others) that install, change or test Escudero. People should start with the [README](README.md).

## The project in short

Escudero turns an old iPhone into a Touch Bar–style panel for a Mac. It has two parts:

- **A native macOS app** in Swift (AppKit, Network, Security): about 7,000 lines in `Fuentes/`. [`construir.sh`](construir.sh) builds it with `swiftc`. There is no Xcode project and there are no dependencies.
- **A web panel**, the single file [`Recursos/panel.html`](Recursos/panel.html), which the app serves on the local network. The iPhone opens it in Safari and adds it to the Home Screen. No app is installed on the iPhone, only a certificate profile.

The interface is in Spanish and English. The code, its comments and the log are in Spanish: see the [glossary](#glossary).

Escudero was first called Botonera. The app bundle (`Botonera.app`), the bundle id (`local.botonera`), the data folder, the log and the signing keychain keep that name on purpose: macOS permissions, the login item, the certificate and the paired iPhones depend on them. Don't rename them.

## Installing Escudero for someone

Building from source needs Apple's Command Line Tools. If the person prefers not to install them, they can [download the app](README.md#download-the-app) instead. Then only the steps that the person does remain.

**You can do these steps:**

1. Check the requirements: macOS 14 or later (`sw_vers`) and `swiftc` (`xcode-select -p`). If the Command Line Tools are missing, run `xcode-select --install`: it opens an Apple dialog that the person accepts.
2. Get the code and build it:
   ```bash
   git clone https://github.com/MJLemusM/escudero.git
   cd escudero
   ./construir.sh certificado   # only once: a self-signed code-signing certificate in a keychain of its own
   ./construir.sh               # builds, signs and installs ~/Applications/Botonera.app
   ```
   `certificado` doesn't touch the login keychain and asks for no password. It lets macOS keep Escudero's permissions after each rebuild.
3. Open it with `open ~/Applications/Botonera.app`. It lives in the menu bar as a leaf, and its window has the same options.
4. Watch the log: `tail -f ~/Library/Logs/Botonera.log`.

**Only the person can do these steps.** Explain them and wait. Don't click, script or work around them:

- If they downloaded the app: open it the first time through System Settings › Privacy & Security › Open Anyway, with their password.
- Turn Escudero on in System Settings › Privacy & Security › Accessibility, and answer the macOS prompts for Automation and the firewall.
- Pair the iPhone: choose “Pair an iPhone…” («Emparejar un iPhone…») in Escudero's menu, scan the QR code, install and trust the «Botonera» certificate profile, and add the panel to the Home Screen. The README explains it in [Pair your iPhone](README.md#pair-your-iphone).
- Turn on Face ID unlock, if they want it. They type their Mac password in Escudero's own dialog.

## Rules

- **Never ask for, type, read or store the person's Mac password.** Face ID unlock keeps it in the login keychain, and only the person types it, in Escudero's dialog.
- **Don't approve macOS permission prompts or change privacy settings** for the person, and don't reset them with `tccutil` unless they ask.
- **Don't touch the person's real Escudero while you test.** Use a test copy (below), with its own data folder and ports. Never pair a test device, script or simulator with the real one.
- **Don't print, log or commit secrets:** pairing keys (the `x-botonera` header), pairing codes, private keys, or the signing keychain's password in `~/Library/Application Support/Botonera/firma.clave`.
- **Don't read the `.key` files** in `~/.claude/sessions`. Escudero reads only the `.json` files there.

## Building and testing changes

| Command | What it does |
|---|---|
| `./construir.sh sin-instalar` | Builds and signs without installing, into `~/Library/Caches/local.botonera/Botonera.app`. |
| `./construir.sh` | Builds, signs and installs. Restart the running app afterwards. |
| `./construir.sh descargable` | Builds the downloadable version: one app for Apple silicon and Intel, signed with the local certificate, in `lanzamiento/Escudero-<version>.zip` with its SHA-256. `lanzamiento/` isn't in git. Publishing a release is up to the maintainer. |
| `./construir.sh recursos` | Copies only `panel.html` and `botones.json`. The running app reloads them, and the iPhone reloads the panel by itself. |

There are no unit tests. Check changes with a test copy in **test mode**:

```bash
./construir.sh sin-instalar
mkdir -p /tmp/escudero-prueba
~/Library/Caches/local.botonera/Botonera.app/Contents/MacOS/Botonera --prueba --simular safari \
  --puerto 8091 --puerto-cifrado 8444 --anfitrion-prueba localhost --datos /tmp/escudero-prueba
```

- `--prueba` shows no menu or windows, listens only on 127.0.0.1 and never runs an action: it sends no keystrokes and no Apple Events, and only logs what it would do.
- `--datos` is a separate data folder, so the person's pairings, certificates and settings stay untouched. The ports differ from the real ones (8090 and 8443), so both can run at once.
- `--idioma es` or `--idioma en` sets the language for that run. Without it, the copy uses the language saved in its data folder, or the Mac's.
- The pairing code and the QR link are printed in the log. Pair with `POST /api/emparejar` and `{"codigo":"…","nombre":"…"}`. The answer's `token` is the key for the `x-botonera` header.
- With that key, `POST /api/simular` changes the simulation while the copy runs: `{"app":"finder"}`, `{"bloqueado":true}`, `{"enUso":false}`, `{"desbloqueo":"activar"}` (also `"alta"` and `"apagar"`), or `{"idioma":"en"}` (also `"es"` and `"automatico"`). The apps you can simulate are `safari`, `chrome`, `finder`, `musica`, `word`, `garageband`, `claude`, `whatsapp`, `vistaprevia`, `powerpoint`, `teams`, `zoom`, `vscode` and `excel`.
- `--captura-opciones <folder>` and `--captura-emparejar <folder>` draw the Mac's windows as PNG files without showing them. Add `--idioma` to check both languages: the texts have different lengths.
- `CFFIXED_USER_HOME=<folder>` makes it read Claude Code sessions from `<folder>/.claude` instead of the person's.
- The iOS Simulator reaches the test copy through `localhost`. In the simulator's Safari, open `http://localhost:8091/cifrado`: it walks you through the certificate as on a real iPhone. Install that certificate only in simulators, never in the Mac's or a browser's trust store. Face ID works in the simulator through Features › Face ID.

## Map of the code

| File | What it does |
|---|---|
| `Fuentes/main.swift` | Start-up, and the options that run and exit (`--iniciar-sesion`, `--revisar-guiones`, `--revisar-red`). |
| `Fuentes/Base.swift` | Command-line options (`Opciones`), the log (`Registro`), and the state sent to the panel (`EstadoPanel`, `Almacen`). |
| `Fuentes/Idioma.swift` | The language: `Idioma`, the `T("español", "English")` helper and the texts used in several files (`Textos`). |
| `Fuentes/Delegado.swift` | The menu bar app: starts the servers, watches the front app, sound, brightness and Claude sessions, and holds the menu and the pairing window. |
| `Fuentes/VentanaOpciones.swift` | The options window, with the same options as the menu. |
| `Fuentes/Servidor.swift` | A minimal HTTP and HTTPS server. IPv4 only, and only the Mac itself and the local network (`RedLocal`). |
| `Fuentes/Mando.swift` | `Mando` (the front app and its buttons), `Recursos` (panel files) and `Puente` (every HTTP route, in `manejar`). |
| `Fuentes/Contexto.swift` | What Escudero knows about the front app: its window title (Accessibility), live info through AppleScript, and the test simulations. |
| `Fuentes/Teclado.swift` | Keyboard shortcuts such as `cmd+shift+z`, and their key codes. |
| `Fuentes/Sistema.swift` | Volume, mute, sound output, brightness, locking the screen and media keys. |
| `Fuentes/Dock.swift` | The open apps in Dock order, and their badges. |
| `Fuentes/Atajos.swift` | Shortcuts from the «Escudero» folder of the Shortcuts app, run with `shortcuts`. |
| `Fuentes/Ventanas.swift` | Arranges the front window through Accessibility. |
| `Fuentes/Medidas.swift` | Battery, processor, memory, network, disk and temperature. |
| `Fuentes/EnUso.swift` | Whether the person is using the Mac, to keep the iPhone's screen on. |
| `Fuentes/Claude.swift` | The state of Claude Code sessions, from `~/.claude/sessions/*.json`. |
| `Fuentes/Conversacion.swift` | A session's latest messages, from its transcript in `~/.claude/projects`. |
| `Fuentes/Emparejamiento.swift` | Pairing codes and device keys. The Mac keeps only each key's SHA-256. |
| `Fuentes/Cifrado.swift` | The HTTPS certificate for `<Mac name>.local`, signed by a root whose private key is deleted once it is used. |
| `Fuentes/CodigoQR.swift` | The QR code of the pairing window. |
| `Fuentes/LlavesFaceID.swift` | The WebAuthn passkeys for Face ID unlock. |
| `Fuentes/Desbloqueo.swift` | Unlocking the Mac: the password in the login keychain, typed only after Face ID passes. |
| `Fuentes/InicioSesion.swift` | Open at login (`SMAppService`). |
| `Recursos/panel.html` | The whole iPhone panel: HTML, CSS and JavaScript in one file. |
| `Recursos/botones.json` | The buttons of each app, by bundle id. Each has an `id`, a label in Spanish (`etiqueta`) and in English (`etiqueta_en`), an icon (`icono`) and a shortcut (`atajo`). |
| `Recursos/cifrado.html` | The page that guides the iPhone through the certificate. |
| `Recursos/es.lproj` and `en.lproj` (`InfoPlist.strings`) | The name people see (Escudero) and the reasons shown in the macOS permission prompts. |
| `Icono/icono.swift` | Draws the Mac and iPhone icons (`./construir.sh icono`). |
| `traer-clawd.sh` | Optional: downloads the Clawd animations (AGPL-3.0) into the data folder, outside the repository. |

## Keep these properties

- **The phone never sends text or commands.** It sends only the id of an action, and the Mac decides what that id does.
- **Everything stays on the local network.** The server listens on IPv4 only, answers only the Mac and the local network, and checks the `Host` header. There are no cloud services and no third-party dependencies.
- **Every `/api/` route needs a paired key**, except `/api/emparejar`, `/api/error` and `/api/cifrado`. Once a device pairs over HTTPS, the plain panel turns off and the keys handed out over plain HTTP are forgotten.
- **Face ID unlock and the Claude conversation need HTTPS and an iPhone that paired over HTTPS.**
- **The panel must keep running in Safari on iOS 12** (iPhone 6). Write JavaScript like the rest of the file, with `var`, `function` and `XMLHttpRequest`. Don't use arrow functions, `let`, `const`, classes, `fetch`, promises, `?.` or `??`.
- **Every visible text has both languages, side by side:** `T("español", "English")` in Swift and in the pages' JavaScript, `data-en="…"` on the fixed HTML, and `etiqueta_en` in `botones.json`. The Mac serves the pages with `lang="es"` or `lang="en"`. Don't translate the log, the `/api/simular` answers, or the values the code compares (`trabajando`, `sonando`, `si`, action ids…). Texts in `static let` don't change with the language: use computed properties.
- **Keep the style:** names, comments and the log in Spanish, like the rest of the code. Keep the README in English with its Spanish summary, and update it when behavior changes.

## Glossary

| Spanish | English |
|---|---|
| Fuentes · Recursos | sources · resources |
| construir · sin instalar | build · without installing |
| prueba · simular | test · simulate |
| datos · registro | data · log |
| emparejar · equipo | pair · device |
| cifrado, cifrada | encrypted (the HTTPS connection) |
| llave · huella | key · fingerprint (hash) |
| desbloqueo · bloqueado | unlock · locked |
| botón · etiqueta · icono · atajo | button · label · icon · keyboard shortcut |
| Atajos | the Shortcuts app |
| pestaña · ajustes, opciones | tab · settings, options |
| Mando · Puente | controller · bridge (the HTTP API) |
| anfitrión | host name |
| firma · llavero | code signature · keychain |
| chispa | the Claude spark shown in the panel |
| en uso | in use (someone is at the Mac) |
