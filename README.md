# Escudero

**Turn an old iPhone into a Touch Bar–style control panel for your Mac.**

Escudero is a small native macOS app. It serves a touch panel over your home Wi‑Fi, and you add that panel to the iPhone's home screen. The panel follows the app you are using on the Mac and shows the right buttons for it. It also has your Dock, system controls, your Shortcuts and the status of your Claude Code sessions. It can even unlock the Mac with Face ID.

No App Store, no Xcode project, no dependencies: about 7,000 lines of Swift and one HTML file, built with a single script.

![Demo: the panel changes its buttons for Safari, Finder, Music and VS Code, shows the Claude Code sessions and the system controls, and unlocks the Mac with Face ID](docs/demo.gif)

<sub>Recorded in the iOS Simulator with sample data.</sub>

> The interface is in English and Spanish. · **[Resumen en español ↓](#resumen-en-español)**

## What it does

| Tab | What you get |
|---|---|
| **App** | Buttons for the app in front of you, plus a general set for every other app. 18 apps are included: Safari, Chrome, Brave, Finder, Music, Mail, Notes, Reminders, Preview, Logic Pro, GarageBand, VS Code, Word, PowerPoint, Teams, Zoom, WhatsApp and Claude. Some also show live info: the browser's tabs, the Finder selection, or the song playing in Music. |
| **Dock** | The apps you have open, in the order of your Dock and with their red badges. Tap one to bring it to the front. |
| **Shortcuts** | The shortcuts you put in a folder named “Escudero” in the Shortcuts app. |
| **System** | Play/pause, mute, volume, brightness, keyboard light, screenshot, lock, and which speakers the Mac plays through. |
| **Mac** | Battery, processor, memory, network, disk and temperature at a glance, plus buttons to arrange the front window (halves, quarters, fill, center, other display, full screen, undo). |
| **Claude** | Your Claude Code sessions: which one is working, which one needs you, what it is doing right now and its latest messages. One tap opens a session in the Claude app. |

There's more:

- **Face ID unlock** (optional). When the Mac is locked, the panel shows “Unlock the Mac”. Your face on the iPhone unlocks it.
- **Your iPhone's screen stays on** while you use the Mac, and goes to sleep when you step away.
- **It runs on old iPhones.** It was built for an iPhone 6 with iOS 12 and also works on current models.
- **English and Spanish.** Escudero follows your Mac's language, or the one you choose, and the iPhone follows Escudero.
- **It stays on your network.** The Mac only answers devices on your local network, and the connection is encrypted with a certificate your own Mac makes. Nothing goes through the internet.

| Claude | System |
|---|---|
| ![The Claude tab: one session needs you, one is working and one is idle, with the latest messages of the first one](docs/claude.png) | ![The System tab: media keys, brightness, keyboard light, lock, volume and sound output](docs/sistema.png) |

## Requirements

- A Mac with **macOS 14 Sonoma or later**, with Apple silicon or Intel. It was developed on Apple silicon. The Intel version has only been tried through Rosetta.
- Only to build it from source: the **Command Line Tools** for Xcode, which provide `swiftc`. Install them with `xcode-select --install`. You don't need the full Xcode.
- An **iPhone with iOS 12 or later**, on the same Wi‑Fi as the Mac. Face ID unlock needs iOS 14 or later and an iPhone with Face ID.
- Optional: [Claude Code](https://claude.com/claude-code) for the Claude tab, and the Claude desktop app to open sessions from the iPhone.

## Install

Download the app, or build it from source. You get the same app either way.

### Download the app

1. Download the Escudero zip file from the [latest release](https://github.com/MJLemusM/escudero/releases/latest). If your browser doesn't unzip it, double-click it.
2. Drag **Escudero** to your **Applications** folder.
3. Open it. The first time, macOS won't open it, because Escudero isn't notarized by Apple: that needs a paid developer account. Close the message without moving the app to the Trash. Then go to **System Settings › Privacy & Security**, and under **Security** click **Open Anyway** and enter your password. You only do this once. [Apple's guide](https://support.apple.com/guide/mac-help/mh40616/mac) shows the steps for each version of macOS.

Each release is signed with the same certificate, so macOS keeps Escudero's permissions when you install a newer version over it. The release page lists the SHA-256 checksum of the zip file.

### Build it from source

```bash
git clone https://github.com/MJLemusM/escudero.git
cd escudero
./construir.sh certificado
./construir.sh
```

- `./construir.sh certificado` runs only once. It creates a code-signing certificate on your Mac, in a keychain of its own, so macOS recognizes the app as the same one after every rebuild and doesn't ask for its permissions again. This doesn't touch your login keychain or ask for your password.
- `./construir.sh` builds the app and installs it in `~/Applications/Botonera.app`. In the Finder and in Spotlight it shows up as **Escudero**. Run it again after every update (`git pull`).

### Install it with an AI agent

If you use an AI coding agent such as Claude Code, Codex, Cursor or Gemini CLI, you can ask it:

> Install Escudero from https://github.com/MJLemusM/escudero, following its AGENTS.md.

[`AGENTS.md`](AGENTS.md) tells the agent what it can do for you (build and install) and what only you can do: the macOS permissions, pairing your iPhone and your password. It also explains how to change and test the code safely.

### Open it

Open **Escudero** from Spotlight or your Applications folder. It lives in the menu bar as a small leaf. If you can't see the leaf (the notch can hide it), open Escudero again: its window has the same options.

### Permissions on the Mac

1. **Accessibility.** Escudero needs it to press shortcuts, read the Dock badges, arrange windows and, if you use Face ID unlock, type your password on the lock screen. Click **Allow Accessibility…** in Escudero's window, then turn Escudero on in System Settings › Privacy & Security › Accessibility.
2. **Automation.** The first time Escudero reads Safari's or Chrome's tabs, the Finder selection or the song in Music, macOS asks you to allow it for that app.
3. **Firewall.** If the macOS firewall is on, allow Escudero to accept incoming connections.
4. **Open at login** (optional). Tick **Open Escudero when you log in to the Mac** in its window.

### Pair your iPhone

1. In Escudero's menu choose **Pair an iPhone…**. A window shows a QR code and a 6-digit code.
2. Scan the QR code with the iPhone's Camera and open the link in **Safari**.
3. The page walks you through installing Escudero's certificate. You do this only once:
   - Download it: tap **Allow**, then **Close**.
   - In **Settings**, tap **Profile Downloaded** › **Install**. The profile is called “Botonera”, Escudero's old name.
   - Go to **Settings › General › About › Certificate Trust Settings** and turn on “Botonera”.
4. Go back to Safari. The page notices that the iPhone trusts the certificate and opens the panel. Tap **Share › Add to Home Screen**, then open Escudero from its new icon. It pairs by itself.

No camera? In Safari, open the address shown in the window and type the 6-digit code. Codes last 15 minutes. **New Code** makes a new one.

**Why a certificate?** It lets the panel use HTTPS, so your iPhone's key and the Face ID unlock request travel encrypted over the Wi‑Fi. Escudero creates a root certificate on your Mac and uses it once to sign your Mac's own certificate. Then it deletes the root's private key, so nobody can use that root to impersonate any other site. To remove it, go to Settings › General › VPN & Device Management.

## Using it

- **Settings:** tap the Claude spark (or Clawd) at the top left. You can choose 8 or 12 buttons per screen, the animation, whether to keep the screen on, and Face ID unlock. You can also reload the panel or forget this iPhone. Before iOS 18.4, keeping the screen on needs a silent hidden video, so the Lock Screen may show Escudero as if it were playing something.
- **Language:** in Escudero's window or menu, under **Idioma · Language**, choose Automatic, Español or English. Automatic uses your Mac's language: Spanish if it comes before English in your list of languages, and English otherwise. The panel on the iPhone switches by itself.
- **Your own buttons:** every button is a keyboard shortcut. They live in [`Recursos/botones.json`](Recursos/botones.json), grouped by each app's bundle id, and each one has an `id`, a label in Spanish (`etiqueta`) and in English (`etiqueta_en`; without it, `etiqueta` is used in both languages), an icon (`icono`) and a shortcut (`atajo`, for example `cmd+shift+z`). The first 8 are the ones shown in 8-button mode. Icon names are the keys of `var I={…}` in [`Recursos/panel.html`](Recursos/panel.html). After editing the file, run `./construir.sh recursos`. Escudero reloads it by itself, without restarting.
  - To find an app's bundle id, run `osascript -e 'id of app "Safari"'`.
  - You can also edit the copy in `~/Library/Application Support/Botonera/botones.json`, but the next `./construir.sh` overwrites it.
- **Shortcuts:** in the Shortcuts app on the Mac, create a folder named **Escudero** and put shortcuts in it. They appear in the Shortcuts tab.
- **Claude:** Escudero reads the state of your Claude Code sessions from `~/.claude/sessions` and the end of each session's transcript in `~/.claude/projects`. It reads only on your Mac and sends only to your paired iPhone. It reads the conversation only while you're looking at the Claude tab, and sends it only over the encrypted connection. If a session belongs to the Claude desktop app, **Open on the Mac** opens it there. When the session needs you, the button says **Reply on the Mac**.
- **Clawd** (optional): `./traer-clawd.sh` downloads the animated Clawd from [clawd-touchbar](https://github.com/b-barri/clawd-touchbar) into Escudero's data folder. Then, in the panel's settings, tap **Reload** and choose **Clawd** as the animation. These animations aren't part of this repository and keep their own license (AGPL‑3.0).

## Face ID unlock (optional)

**How it works.** Escudero keeps your Mac login password in your login keychain, as the item “Escudero: unlock the Mac” (“Escudero: desbloquear el Mac” if you turned it on in Spanish). When the Mac is locked, the panel shows “Unlock the Mac”. The iPhone asks for Face ID, using a passkey (WebAuthn) made for your Mac. Only after Face ID passes does Escudero type the password on the lock screen. The password never leaves the Mac.

**Turn it on**

1. Make sure the iPhone already uses the encrypted connection and that Escudero has Accessibility permission.
2. In Escudero's window, under **Unlock the Mac**, click **Turn On…** and type your password. The Mac checks it before saving it.
3. Within 5 minutes, on the iPhone, tap **Turn on Face ID unlock**.
4. To try it, lock the Mac with Control‑Command‑Q.

**Good to know**

- After 3 failed attempts it pauses until you save the password again.
- Save it again whenever you rebuild Escudero or change your password.
- **Turn Off…** turns it off and deletes the password from the keychain.
- It is a convenience. It is as safe as your iPhone, its Face ID and your Wi‑Fi. If that isn't enough for you, leave it off.

## Command-line options

These are mostly for development. Run them from the installed app:
`~/Applications/Botonera.app/Contents/MacOS/Botonera`, or `/Applications/Botonera.app/Contents/MacOS/Botonera` if you downloaded it.

| Option | What it does |
|---|---|
| `--prueba` | Test mode: no menu or windows, listens only on this Mac, and never runs a button (it only logs what it would do). |
| `--simular <app>` | With `--prueba`: pretend an app is in front (`safari`, `chrome`, `finder`, `musica`, `word`, `garageband`, `claude`…). |
| `--puerto <n>` | Port of the plain panel. The default is 8090. |
| `--puerto-cifrado <n>` | Port of the encrypted panel. The default is 8443. |
| `--anfitrion-prueba <name>` | With `--prueba`: host name for the certificate, for example `localhost` for the iOS Simulator. |
| `--datos <folder>` | Use another data folder. |
| `--idioma es\|en\|automatico` | Language for this run only: Spanish, English, or the Mac's. |
| `--iniciar-sesion si\|no\|estado` | Open at login: on, off, or show the status. |
| `--revisar-guiones` | Check that the AppleScript scripts compile. Sends nothing to the apps. |
| `--revisar-red <ip>…` | Tell whether the server would accept connections from these addresses. |

To try a test copy in the iOS Simulator without touching the Mac, start it like this:

```bash
./construir.sh sin-instalar
~/Library/Caches/local.botonera/Botonera.app/Contents/MacOS/Botonera --prueba --simular safari \
  --puerto 8091 --puerto-cifrado 8444 --anfitrion-prueba localhost --datos /tmp/escudero-prueba
```

The pairing code and the QR link appear in the log it prints.

## Where things live

| What | Where |
|---|---|
| The app | `~/Applications/Botonera.app` if you built it, `/Applications/Botonera.app` if you downloaded it. Both show up as Escudero. |
| Panel, buttons, language, certificates, paired iPhones | `~/Library/Application Support/Botonera/` |
| Log | `~/Library/Logs/Botonera.log` |
| Code-signing certificate (only if you built it) | `~/Library/Keychains/botonera-firma.keychain-db` |
| Face ID unlock password | Login keychain, item “Escudero: unlock the Mac” or “Escudero: desbloquear el Mac” |

Escudero was first called Botonera. The file names, the bundle id (`local.botonera`) and the data folder keep the old name, because macOS permissions, the login item, the certificate and the paired iPhones depend on them.

### Uninstall

1. If you used Face ID unlock, click **Turn Off…** in Escudero's window. Untick **Open Escudero when you log in to the Mac**, then quit Escudero.
2. Delete the app (Escudero, in your Applications folder or in `~/Applications`), `~/Library/Application Support/Botonera` and `~/Library/Logs/Botonera.log`.
3. If you built it from source, delete the signing keychain:
   ```bash
   security delete-keychain ~/Library/Keychains/botonera-firma.keychain-db
   ```
4. Remove Escudero from System Settings › Privacy & Security › Accessibility (and Automation).
5. On the iPhone, delete the Escudero icon. Then remove the “Botonera” profile in Settings › General › VPN & Device Management.

## How it works

- It is native Swift (AppKit, Network, Security), built with `swiftc` by [`construir.sh`](construir.sh). There are no packages to install.
- A small HTTP and HTTPS server listens on IPv4 only. It answers only the Mac itself and devices on the same local network.
- The panel is a single HTML file written in plain JavaScript, so it runs on iOS 12's Safari. It keeps a request open to the Mac, and the Mac answers as soon as something changes (long polling). Your taps go back as separate requests.
- The iPhone only sends the id of an action, and the Mac decides what that id does. It can be a button from its own list, a fixed system action, a few per-app commands (switch browser tab, set a Finder tag color, control Music), opening one of the listed Claude sessions, or a shortcut from the “Escudero” folder. The phone can't type text or run commands on the Mac.
- Buttons press keyboard shortcuts through Quartz events. Live info comes from AppleScript.
- Brightness, volume and the keyboard light work like the Mac's own keys, so macOS shows its usual on-screen indicator.
- Reading the brightness and locking the screen use private macOS frameworks, so a future macOS update could break them.
- Each paired iPhone gets its own key. You can forget them all from the Mac.

## Limitations

- The interface is in English and Spanish. The log, the code and the names in `botones.json` are in Spanish.
- It has been tested on macOS 27 on Apple silicon, with an iPhone 6 (iOS 12), an iPhone 13 Pro, and the iOS Simulator. iPad and Intel Macs haven't been tested: the Intel version has only run through Rosetta.

## Credits

- Inspired by [PhoneBox](https://github.com/ersinkoc/phonebox), which turns an old Android phone into a desk panel, and by [clawd-touchbar](https://github.com/b-barri/clawd-touchbar), which puts Clawd on the MacBook Touch Bar.
- The optional Clawd animations are by rullerzhou, from [clawd-on-desk](https://github.com/rullerzhou-afk/clawd-on-desk) (AGPL‑3.0). They aren't included here.
- Built with [Claude Code](https://claude.com/claude-code).

Escudero isn't affiliated with Apple or Anthropic. Claude is a trademark of Anthropic, and iPhone, Mac and Touch Bar are trademarks of Apple. The Claude spark in the panel is read from the Claude app installed on your Mac and isn't included in this repository.

## License

The code is under the [MIT License](LICENSE). The optional Clawd animations keep their own license (AGPL‑3.0).

---

## Resumen en español

**Escudero** convierte un iPhone viejo en un panel táctil para el Mac, al estilo de la Touch Bar. Es una app nativa de macOS. Sirve el panel por la Wi‑Fi de la casa, y el panel se agrega a la pantalla de inicio del iPhone.

- **App:** botones según la app que tienes al frente (18 apps y un juego general), con las pestañas del navegador, lo seleccionado en el Finder o la canción que suena.
- **Dock:** las apps abiertas, en el orden del Dock y con sus globos rojos. Al tocar una, se trae al frente.
- **Atajos:** los atajos de la carpeta «Escudero» de la app Atajos.
- **Sistema:** música, volumen, brillo, luz del teclado, captura, bloquear y salida de sonido.
- **Mac:** batería, procesador, memoria, red, disco y temperatura, y botones para acomodar ventanas.
- **Claude:** tus sesiones de Claude Code: cuál trabaja, cuál te necesita y qué está haciendo. Con un toque abres una en la app de Claude.
- **Desbloqueo con Face ID** (opcional), y la pantalla del iPhone se queda encendida mientras usas el Mac.
- **En español e inglés:** usa el idioma del Mac o el que elijas en su ventana o en su menú («Idioma · Language»), y el iPhone cambia solo.

**Instalación:** necesitas macOS 14 o posterior (Apple silicon o Intel) y un iPhone con iOS 12 o posterior en la misma Wi‑Fi.

- **Descárgala** desde la [última versión](https://github.com/MJLemusM/escudero/releases/latest) y arrastra Escudero a Aplicaciones. La primera vez macOS no la abre, porque Apple no la ha notarizado (eso exige la cuenta pagada de desarrollador). Cierra el aviso sin mandarla a la Papelera y, en Configuración del Sistema › Privacidad y seguridad › Seguridad, elige «Abrir de todos modos». Se hace una sola vez ([guía de Apple](https://support.apple.com/guide/mac-help/mh40616/mac)).
- **O compílala** con las herramientas de línea de comandos de Xcode (`xcode-select --install`):

```bash
git clone https://github.com/MJLemusM/escudero.git
cd escudero
./construir.sh certificado
./construir.sh
```

Después:

1. Abre **Escudero** desde Spotlight.
2. Dale permiso de **Accesibilidad**.
3. Elige **Emparejar un iPhone…** y escanea el QR con la cámara del iPhone.
4. La página te guía para instalar el certificado.
5. Agrega el panel a la pantalla de inicio y ábrelo desde ese ícono: se empareja solo.

**Con una IA:** si usas un agente de programación como Claude Code, Codex o Cursor, pídele «Instala Escudero desde https://github.com/MJLemusM/escudero siguiendo su AGENTS.md». La IA lo compila e instala; los permisos del Mac, el emparejamiento del iPhone y tu contraseña quedan en tus manos.

Los detalles están más arriba, en [Install](#install), [Pair your iPhone](#pair-your-iphone) y [Face ID unlock](#face-id-unlock-optional).

Licencia MIT. Las animaciones de Clawd son opcionales, no vienen en el repositorio y tienen su propia licencia (AGPL‑3.0).
