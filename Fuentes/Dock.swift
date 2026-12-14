import AppKit
import ApplicationServices

/// El Dock en el iPhone: las apps abiertas en el Mac, en el mismo orden que el Dock.
/// Solo se lee el nombre, el bundle id y si la app está oculta. Tocar una la trae al frente,
/// igual que un clic en su ícono del Dock; nunca abre una app que no esté abierta.
enum DockMac {
    static let finder = "com.apple.finder"
    static let maximo = 60

    struct Candidata: Equatable {
        var id: String          // bundle id ("" si la app no tiene)
        var nombre: String
        var pid: Int32
        var oculta: Bool
        var indice: Int         // lugar en la lista del sistema: el orden en que se abrieron
    }

    /// Las apps fijas del Dock, de izquierda a derecha (solo su bundle id).
    static func fijas() -> [String] {
        let dominio = "com.apple.dock" as CFString
        CFPreferencesAppSynchronize(dominio)
        guard let lista = CFPreferencesCopyAppValue("persistent-apps" as CFString, dominio) as? [[String: Any]]
        else { return [] }
        return lista.compactMap { ($0["tile-data"] as? [String: Any])?["bundle-identifier"] as? String }
    }

    /// Como el Dock: el Finder primero, después las apps fijas en su orden y al final las demás,
    /// en el orden en que se abrieron.
    static func ordenar(_ apps: [Candidata], fijas: [String]) -> [Candidata] {
        var posicion: [String: Int] = [:]
        for (i, id) in fijas.enumerated() where posicion[id] == nil { posicion[id] = i }
        func clave(_ a: Candidata) -> (Int, Int, Int) {
            (a.id == finder ? 0 : 1, a.id.isEmpty ? Int.max : (posicion[a.id] ?? Int.max), a.indice)
        }
        return apps.sorted { clave($0) < clave($1) }
    }

    /// En el hilo principal. `avisos`: lo que leyó `AvisosDock`, por bundle id.
    static func leer(avisos: [String: String] = [:]) -> [AppDock] {
        let propio = ProcessInfo.processInfo.processIdentifier
        let frente = NSWorkspace.shared.frontmostApplication?.processIdentifier
        var candidatas: [Candidata] = []
        for (i, app) in NSWorkspace.shared.runningApplications.enumerated()
        where app.activationPolicy == .regular && !app.isTerminated && app.processIdentifier != propio {
            candidatas.append(Candidata(id: app.bundleIdentifier ?? "", nombre: nombreLimpio(app.localizedName),
                                        pid: app.processIdentifier, oculta: app.isHidden, indice: i))
        }
        return ordenar(candidatas, fijas: fijas()).prefix(maximo).map {
            AppDock(id: $0.id, nombre: $0.nombre, pid: $0.pid, frente: $0.pid == frente, oculta: $0.oculta,
                    aviso: $0.id.isEmpty ? "" : avisos[$0.id] ?? "")
        }
    }

    /// Sin espacios ni marcas invisibles de dirección del texto en los bordes (WhatsApp trae una
    /// al comienzo del nombre) y con 60 letras como máximo.
    static func nombreLimpio(_ nombre: String?) -> String {
        let limpio = (nombre ?? "").trimmingCharacters(
            in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{200E}\u{200F}\u{202A}\u{202B}\u{202C}\u{202D}\u{202E}\u{2066}\u{2067}\u{2068}\u{2069}")))
        return limpio.isEmpty ? "App" : String(limpio.prefix(60))
    }

    /// Trae al frente una app abierta, como un clic en el Dock: si está oculta la muestra y si no
    /// tiene ventanas, la app abre una. Devuelve false si ya se cerró (entonces no hace nada).
    static func traerAlFrente(pid: Int32, id: String, nombre: String) -> Bool {
        guard let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated,
              (app.bundleIdentifier ?? "") == id else { return false }
        if let url = app.bundleURL, !id.isEmpty {
            let config = NSWorkspace.OpenConfiguration()
            config.activates = true
            NSWorkspace.shared.openApplication(at: url, configuration: config) { _, error in
                if let error { Registro.anotar("No pude traer \(nombre) al frente: \(error.localizedDescription)") }
            }
        } else {
            _ = app.activate(options: [.activateAllWindows])
        }
        return true
    }
}

/// Los avisos que las apps ponen sobre su ícono del Dock (el número rojo de WhatsApp o Mail, o
/// un punto). macOS no avisa cuando cambian, así que se leen del propio Dock con el permiso de
/// Accesibilidad: solo el texto del aviso y de qué app es.
enum AvisosDock {
    /// bundle id → texto del aviso («3», «•»). nil si no se pudo leer (sin permiso, Dock ocupado).
    /// Fuera del hilo principal: cada consulta al Dock espera como máximo medio segundo.
    static func leer() -> [String: String]? {
        guard AXIsProcessTrusted(),
              let dock = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first
        else { return nil }
        let raiz = AXUIElementCreateApplication(dock.processIdentifier)
        AXUIElementSetMessagingTimeout(raiz, 0.5)
        guard let hijos = valor(raiz, kAXChildrenAttribute) as? [AXUIElement],
              let lista = hijos.first(where: { (valor($0, kAXRoleAttribute) as? String) == kAXListRole }),
              let iconos = valor(lista, kAXChildrenAttribute) as? [AXUIElement]
        else { return nil }
        var avisos: [String: String] = [:]
        for icono in iconos.prefix(200) {
            guard (valor(icono, kAXSubroleAttribute) as? String) == "AXApplicationDockItem",
                  let texto = limpiar(valor(icono, "AXStatusLabel") as? String),
                  let url = valor(icono, kAXURLAttribute) as? URL,
                  let id = Bundle(url: url)?.bundleIdentifier else { continue }
            avisos[id] = texto
        }
        return avisos
    }

    /// Sin espacios en los bordes y con 5 letras como máximo («999+»); nil si queda vacío.
    static func limpiar(_ texto: String?) -> String? {
        let t = (texto ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? nil : String(t.prefix(5))
    }

    private static func valor(_ elemento: AXUIElement, _ atributo: String) -> AnyObject? {
        var v: AnyObject?
        guard AXUIElementCopyAttributeValue(elemento, atributo as CFString, &v) == .success else { return nil }
        return v
    }
}
