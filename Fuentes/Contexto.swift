import AppKit
import ApplicationServices
import ImageIO
import UniformTypeIdentifiers

// Lo que la Botonera sabe de la app al frente, como la zona central de la Touch Bar:
// el título de la ventana (Accesibilidad) y, en algunas apps, más información con
// AppleScript (Automatización: macOS pregunta una vez por cada app).
//
// Regla de seguridad: los guiones son textos fijos. Lo único que se les agrega son
// números ya revisados (índice de pestaña, color, segundos). Nunca texto que venga del
// iPhone ni de las páginas web.

enum TipoInfo {
    case navegador, finder, musica
}

enum AppsConInfo {
    static let tipos: [String: TipoInfo] = [
        "com.apple.Safari": .navegador,
        "com.google.Chrome": .navegador,
        "com.brave.Browser": .navegador,
        "com.apple.finder": .finder,
        "com.apple.Music": .musica,
    ]

    static func tipo(_ id: String) -> TipoInfo? { tipos[id] }
}

// MARK: - Guiones

enum Guiones {
    private static func conTiempo(_ segundos: Int, _ cuerpo: String) -> String {
        "with timeout of \(segundos) seconds\n\(cuerpo)\nend timeout"
    }

    /// Safari: pestañas de la primera ventana del navegador (las de Ajustes o Descargas no tienen).
    private static let safariLeer = conTiempo(2, """
    tell application id "com.apple.Safari"
        repeat with w in windows
            try
                set actual to index of current tab of w
                return {actual, name of every tab of w, URL of every tab of w}
            end try
        end repeat
        return {0, {}, {}}
    end tell
    """)

    private static func chromeLeer(_ id: String) -> String {
        conTiempo(2, """
        tell application id "\(id)"
            repeat with w in windows
                try
                    set actual to active tab index of w
                    return {actual, title of every tab of w, URL of every tab of w}
                end try
            end repeat
            return {0, {}, {}}
        end tell
        """)
    }

    private static let finderLeer = conTiempo(2, """
    tell application id "com.apple.finder"
        set carpeta to ""
        try
            set carpeta to displayed name of (target of Finder window 1)
        end try
        set sel to selection
        set n to count of sel
        if n is 0 then return {carpeta, 0, "", "", -1, 0}
        set primero to item 1 of sel
        set nombre to ""
        set clase to ""
        set etiqueta to 0
        set tam to -1
        try
            set nombre to displayed name of primero
        end try
        try
            set clase to kind of primero
        end try
        try
            set etiqueta to label index of primero
        end try
        if n is 1 then
            try
                if class of primero is not folder then set tam to size of primero
            end try
        end if
        return {carpeta, n, nombre, clase, tam, etiqueta}
    end tell
    """)

    private static let musicaLeer = conTiempo(2, """
    tell application id "com.apple.Music"
        if player state is stopped then return {"detenida"}
        set estado to "sonando"
        if player state is paused then set estado to "pausa"
        try
            set t to current track
        on error
            return {"detenida"}
        end try
        set nombre to ""
        set artista to ""
        set disco to ""
        set dur to -1
        set clave to ""
        set pos to -1
        try
            set nombre to name of t
        end try
        try
            set artista to artist of t
        end try
        try
            set disco to album of t
        end try
        try
            set dur to duration of t
        end try
        try
            set clave to persistent ID of t
        end try
        try
            set pos to player position
        end try
        return {estado, nombre, artista, disco, dur, pos, clave}
    end tell
    """)

    static let musicaPortada = conTiempo(3, """
    tell application id "com.apple.Music"
        try
            return raw data of artwork 1 of current track
        end try
        return ""
    end tell
    """)

    static func leer(_ id: String) -> String? {
        switch id {
        case "com.apple.Safari": return safariLeer
        case "com.google.Chrome", "com.brave.Browser": return chromeLeer(id)
        case "com.apple.finder": return finderLeer
        case "com.apple.Music": return musicaLeer
        default: return nil
        }
    }

    /// Cambia a la pestaña `indice` (desde 1) de la misma ventana que se leyó. Devuelve 1 si pudo.
    static func pestana(_ id: String, _ indice: Int) -> String? {
        switch id {
        case "com.apple.Safari":
            return conTiempo(2, """
            tell application id "com.apple.Safari"
                set destino to missing value
                repeat with w in windows
                    try
                        set actual to index of current tab of w
                        set destino to contents of w
                        exit repeat
                    end try
                end repeat
                if destino is missing value then return 0
                if \(indice) > (count of tabs of destino) then return 0
                set current tab of destino to tab \(indice) of destino
                return 1
            end tell
            """)
        case "com.google.Chrome", "com.brave.Browser":
            return conTiempo(2, """
            tell application id "\(id)"
                set destino to missing value
                repeat with w in windows
                    try
                        set actual to active tab index of w
                        set destino to contents of w
                        exit repeat
                    end try
                end repeat
                if destino is missing value then return 0
                if \(indice) > (count of tabs of destino) then return 0
                set active tab index of destino to \(indice)
                return 1
            end tell
            """)
        default:
            return nil
        }
    }

    /// Pone el color `n` (0 = ninguno) a lo seleccionado en el Finder. Devuelve cuántos ítems cambió.
    static func etiqueta(_ n: Int) -> String {
        conTiempo(6, """
        tell application id "com.apple.finder"
            set sel to selection
            set total to count of sel
            if total is 0 or total > 500 then return total
            repeat with f in sel
                set label index of f to \(n)
            end repeat
            return total
        end tell
        """)
    }

    static func musica(_ orden: String) -> String? {
        let comando: String
        switch orden {
        case "reproducir": comando = "playpause"
        case "siguiente": comando = "next track"
        case "anterior": comando = "previous track"
        default: return nil
        }
        return conTiempo(2, "tell application id \"com.apple.Music\" to \(comando)")
    }

    static func posicion(_ segundos: Double) -> String {
        conTiempo(2, "tell application id \"com.apple.Music\" to set player position to "
                  + String(format: "%.1f", segundos))
    }

    /// Para revisar que todos compilan (no envía nada a las apps).
    static func todos() -> [(String, String)] {
        [
            ("Safari: leer", safariLeer), ("Chrome: leer", chromeLeer("com.google.Chrome")),
            ("Brave: leer", chromeLeer("com.brave.Browser")), ("Finder: leer", finderLeer),
            ("Música: leer", musicaLeer), ("Música: portada", musicaPortada),
            ("Safari: pestaña", pestana("com.apple.Safari", 2)!),
            ("Chrome: pestaña", pestana("com.google.Chrome", 2)!),
            ("Brave: pestaña", pestana("com.brave.Browser", 2)!),
            ("Finder: etiqueta", etiqueta(2)), ("Música: reproducir", musica("reproducir")!),
            ("Música: siguiente", musica("siguiente")!), ("Música: anterior", musica("anterior")!),
            ("Música: posición", posicion(42.5)),
        ]
    }
}

// MARK: - Lectura de resultados

private let codigoFalta: FourCharCode = 0x6D73_6E67    // 'msng' = missing value

private extension NSAppleEventDescriptor {
    var falta: Bool { descriptorType == typeType && typeCodeValue == codigoFalta }
    var lista: [NSAppleEventDescriptor] {
        guard descriptorType == typeAEList, numberOfItems > 0 else { return [] }
        return (1...numberOfItems).compactMap { atIndex($0) }
    }
    var texto: String { falta ? "" : (stringValue ?? "") }
    var numero: Double? {
        guard !falta, let d = coerce(toDescriptorType: DescType(typeIEEE64BitFloatingPoint)) else { return nil }
        return d.doubleValue
    }
    func en(_ i: Int) -> NSAppleEventDescriptor? { i <= numberOfItems ? atIndex(i) : nil }
}

private func corto(_ s: String, _ largo: Int) -> String {
    let limpio = s.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
    return limpio.count > largo ? String(limpio.prefix(largo - 1)) + "…" : limpio
}

private func sitio(_ url: String) -> String {
    guard let c = URLComponents(string: url), let h = c.host, !h.isEmpty else {
        if url.hasPrefix("file:") { return T("archivo", "file") }
        return url.isEmpty ? "" : corto(url, 40)
    }
    return h.hasPrefix("www.") ? String(h.dropFirst(4)) : h
}

// MARK: - Lector

final class LectorContexto {
    struct Lectura {
        var titulo = ""
        var permiso: String?
        var navegador: InfoNavegador?
        var finder: InfoFinder?
        var musica: InfoMusica?
    }

    private let cola = DispatchQueue(label: "botonera.contexto", qos: .userInitiated)
    private var compilados: [String: NSAppleScript] = [:]       // solo en `cola`
    private var pausaHasta: [String: Date] = [:]               // solo en `cola`
    private var erroresAnotados: Set<String> = []               // solo en `cola`
    private var clavePortada = ""                               // solo en `cola`
    private let cerrojo = NSLock()
    private var portada: (clave: String, jpg: Data)?            // con `cerrojo`
    private var permisos: [String: (estado: String, cuando: Date)] = [:]   // solo en `cola`
    private var primeras: [String: Bool] = [:]                  // solo en `cola`: id → ya trajo datos
    private var titulosOK = false                               // solo en `cola`

    // MARK: Permiso de Automatización

    /// si | no | preguntar | cerrada. Con `preguntar: true` macOS muestra su aviso (y espera la respuesta).
    static func permiso(_ id: String, preguntar: Bool) -> String {
        let destino = NSAppleEventDescriptor(bundleIdentifier: id)
        guard let desc = destino.aeDesc else { return "no" }
        let comodin = AEEventClass(typeWildCard)
        let r = AEDeterminePermissionToAutomateTarget(desc, comodin, AEEventID(typeWildCard), preguntar)
        switch Int(r) {
        case 0: return "si"
        case -1744: return "preguntar"      // errAEEventWouldRequireUserConsent
        case -600: return "cerrada"         // procNotFound
        default: return "no"                // errAEEventNotPermitted (-1743)
        }
    }

    private func permisoGuardado(_ id: String) -> String {
        if let p = permisos[id], p.estado == "si", Date().timeIntervalSince(p.cuando) < 10 { return "si" }
        let estado = Self.permiso(id, preguntar: false)
        permisos[id] = (estado, Date())
        return estado
    }

    /// Muestra el aviso de macOS «Escudero quiere controlar…». No bloquea a quien llama.
    func pedirPermiso(_ id: String, nombre: String) {
        DispatchQueue.global(qos: .userInitiated).async {
            let estado = Self.permiso(id, preguntar: true)
            Registro.anotar("Permiso de Automatización para \(nombre): \(estado)")
            self.cola.async { self.permisos[id] = nil }
        }
    }

    // MARK: Título de la ventana

    static func tituloVentana(pid: pid_t) -> String {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.5)
        var valor: CFTypeRef?
        var r = AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &valor)
        if r != .success || valor == nil {
            r = AXUIElementCopyAttributeValue(app, kAXMainWindowAttribute as CFString, &valor)
        }
        guard r == .success, let v = valor, CFGetTypeID(v) == AXUIElementGetTypeID() else { return "" }
        let ventana = unsafeBitCast(v, to: AXUIElement.self)
        var titulo: CFTypeRef?
        guard AXUIElementCopyAttributeValue(ventana, kAXTitleAttribute as CFString, &titulo) == .success,
              let t = titulo as? String else { return "" }
        return corto(t, 200)
    }

    // MARK: Leer

    /// Lee la ventana y la información de la app (en su propia cola) y entrega el resultado
    /// en el hilo principal.
    func leer(id: String, pid: pid_t, conAccesibilidad: Bool, listo: @escaping (Lectura) -> Void) {
        cola.async {
            var l = Lectura()
            if conAccesibilidad {
                l.titulo = Self.tituloVentana(pid: pid)
                if !self.titulosOK, !l.titulo.isEmpty {
                    self.titulosOK = true
                    Registro.anotar("Accesibilidad funcionando: ya leo el título de las ventanas.")
                }
            }
            if let tipo = AppsConInfo.tipo(id) {
                let permiso = self.permisoGuardado(id)
                l.permiso = permiso == "cerrada" ? "no" : permiso
                if permiso == "si", let fuente = Guiones.leer(id), let r = self.correrLectura(fuente, id: id) {
                    switch tipo {
                    case .navegador:
                        let n = Self.navegador(r)
                        l.navegador = n
                        self.anotarLectura(id, conDatos: n.total > 0,
                                           "\(n.total) pestañas, la actual es la \(n.actual)")
                    case .finder:
                        let f = Self.finder(r)
                        l.finder = f
                        self.anotarLectura(id, conDatos: !f.carpeta.isEmpty || f.seleccion > 0,
                                           "carpeta \(f.carpeta.isEmpty ? "sin leer" : "leída"), \(f.seleccion) ítems seleccionados")
                    case .musica:
                        let m = self.musica(r)
                        l.musica = m
                        self.anotarLectura(id, conDatos: m.estado != "detenida",
                                           m.estado + (m.portada.isEmpty ? "" : ", con portada"))
                    }
                }
            }
            DispatchQueue.main.async { listo(l) }
        }
    }

    /// Anota la primera lectura de cada app y otra vez cuando por fin trae datos. Solo
    /// cantidades: nunca títulos, direcciones ni nombres de archivos o canciones.
    private func anotarLectura(_ id: String, conDatos: Bool, _ resumen: String) {
        if let previa = primeras[id], previa || !conDatos { return }
        primeras[id] = conDatos
        Registro.anotar("Lectura de \(id): \(resumen).")
    }

    private static func navegador(_ r: NSAppleEventDescriptor) -> InfoNavegador {
        let actual = Int(r.en(1)?.numero ?? 0)
        let nombres = r.en(2)?.lista ?? []
        let direcciones = r.en(3)?.lista ?? []
        var pestanas: [Pestana] = []
        for (i, n) in nombres.prefix(80).enumerated() {
            let url = i < direcciones.count ? direcciones[i].texto : ""
            var titulo = corto(n.texto, 120)
            if titulo.isEmpty { titulo = url.isEmpty ? T("Pestaña nueva", "New tab") : corto(url, 120) }
            pestanas.append(Pestana(t: titulo, s: sitio(url)))
        }
        return InfoNavegador(actual: actual, total: nombres.count, pestanas: pestanas)
    }

    private static func finder(_ r: NSAppleEventDescriptor) -> InfoFinder {
        let tam = r.en(5)?.numero
        return InfoFinder(carpeta: corto(r.en(1)?.texto ?? "", 80),
                          seleccion: Int(r.en(2)?.numero ?? 0),
                          nombre: corto(r.en(3)?.texto ?? "", 120),
                          clase: corto(r.en(4)?.texto ?? "", 60),
                          tamano: (tam ?? -1) >= 0 ? tam : nil,
                          etiqueta: max(0, min(7, Int(r.en(6)?.numero ?? 0))))
    }

    private func musica(_ r: NSAppleEventDescriptor) -> InfoMusica {
        let estado = r.en(1)?.texto ?? "detenida"
        let ahora = Date().timeIntervalSince1970 * 1000
        guard estado != "detenida", r.numberOfItems >= 7 else {
            return InfoMusica(estado: "detenida", cancion: "", artista: "", album: "", duracion: nil,
                              posicion: nil, leido: ahora, portada: "")
        }
        let dur = r.en(5)?.numero
        let pos = r.en(6)?.numero
        let clave = corto(r.en(7)?.texto ?? "", 40)
        return InfoMusica(estado: estado, cancion: corto(r.en(2)?.texto ?? "", 120),
                          artista: corto(r.en(3)?.texto ?? "", 80), album: corto(r.en(4)?.texto ?? "", 80),
                          duracion: (dur ?? -1) > 0 ? dur : nil, posicion: (pos ?? -1) >= 0 ? pos : nil,
                          leido: ahora, portada: prepararPortada(clave) ? clave : "")
    }

    // MARK: Portada de la canción

    /// Pide la portada solo cuando cambia la canción. Devuelve true si hay portada para `clave`.
    private func prepararPortada(_ clave: String) -> Bool {
        guard !clave.isEmpty else { return false }
        if clave == clavePortada { return portadaActual(clave) != nil }
        clavePortada = clave
        var jpg: Data?
        if let r = correrLectura(Guiones.musicaPortada, id: "com.apple.Music.portada"), r.descriptorType != typeUnicodeText {
            jpg = Self.miniatura(r.data, lado: 240)
        }
        cerrojo.lock()
        portada = jpg.map { (clave, $0) }
        cerrojo.unlock()
        return jpg != nil
    }

    func portadaActual(_ clave: String) -> Data? {
        cerrojo.lock()
        defer { cerrojo.unlock() }
        guard let p = portada, p.clave == clave else { return nil }
        return p.jpg
    }

    static func miniatura(_ datos: Data, lado: Int) -> Data? {
        guard !datos.isEmpty, let fuente = CGImageSourceCreateWithData(datos as CFData, nil) else { return nil }
        let opciones: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: lado,
            kCGImageSourceCreateThumbnailWithTransform: true,
        ]
        guard let imagen = CGImageSourceCreateThumbnailAtIndex(fuente, 0, opciones as CFDictionary) else { return nil }
        let salida = NSMutableData()
        guard let destino = CGImageDestinationCreateWithData(salida as CFMutableData, UTType.jpeg.identifier as CFString, 1, nil)
        else { return nil }
        CGImageDestinationAddImage(destino, imagen, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        return CGImageDestinationFinalize(destino) ? salida as Data : nil
    }

    // MARK: Correr guiones

    private func compilado(_ fuente: String) -> NSAppleScript? {
        if let s = compilados[fuente] { return s }
        guard let s = NSAppleScript(source: fuente) else { return nil }
        var error: NSDictionary?
        guard s.compileAndReturnError(&error) else {
            Registro.anotar("Un guion no compiló: \(error?[NSAppleScript.errorMessage] ?? "?")")
            return nil
        }
        compilados[fuente] = s
        return s
    }

    /// Para leer: si la app no responde, espera 10 segundos antes de volver a intentar.
    private func correrLectura(_ fuente: String, id: String) -> NSAppleEventDescriptor? {
        if let hasta = pausaHasta[id], hasta > Date() { return nil }
        let r = correr(fuente, compilar: true)
        if let codigo = r.codigo {
            if codigo == -1712 || codigo == -609 { pausaHasta[id] = Date().addingTimeInterval(10) }
            if codigo == -1743 { permisos[id] = nil }
            let marca = "\(id) \(codigo)"
            if !erroresAnotados.contains(marca) {
                erroresAnotados.insert(marca)
                Registro.anotar("No pude leer \(id): \(r.mensaje) (\(codigo))")
            }
            return nil
        }
        return r.resultado
    }

    private func correr(_ fuente: String, compilar: Bool) -> (resultado: NSAppleEventDescriptor?, codigo: Int?, mensaje: String) {
        let guion = compilar ? compilado(fuente) : NSAppleScript(source: fuente)
        guard let guion else { return (nil, -2700, "el guion no compiló") }
        var error: NSDictionary?
        let r = guion.executeAndReturnError(&error)
        if let error {
            let codigo = (error[NSAppleScript.errorNumber] as? Int) ?? -1
            return (nil, codigo, (error[NSAppleScript.errorMessage] as? String) ?? "error")
        }
        return (r, nil, "")
    }

    /// Para las órdenes del iPhone (en el hilo del servidor; espera a que termine).
    func ejecutar(_ fuente: String, nombreApp: String) -> (ok: Bool, resultado: NSAppleEventDescriptor?, error: String) {
        cola.sync {
            let r = correr(fuente, compilar: false)
            guard let codigo = r.codigo else { return (true, r.resultado, "") }
            Registro.anotar("Orden a \(nombreApp) falló: \(r.mensaje) (\(codigo))")
            switch codigo {
            case -1743: return (false, nil, T("Falta el permiso para controlar \(nombreApp) (Automatización).",
                                              "Escudero isn’t allowed to control \(nombreApp) (Automation)."))
            case -1712: return (false, nil, T("\(nombreApp) no respondió a tiempo.", "\(nombreApp) didn’t respond in time."))
            case -600, -609: return (false, nil, T("\(nombreApp) no está abierta.", "\(nombreApp) isn’t open."))
            default: return (false, nil, T("\(nombreApp) no aceptó la orden.", "\(nombreApp) didn’t accept the command."))
            }
        }
    }
}

// MARK: - Íconos de las apps (los mismos del Dock)

final class IconosApps {
    private let cerrojo = NSLock()
    private var cache: [String: Data] = [:]

    static func idValido(_ s: String) -> Bool {
        !s.isEmpty && s.count <= 200
            && s.unicodeScalars.allSatisfy { $0.isASCII && (CharacterSet.alphanumerics.contains($0) || "._-".unicodeScalars.contains($0)) }
    }

    func leer(_ id: String) -> Data? {
        cerrojo.lock()
        defer { cerrojo.unlock() }
        return cache[id]
    }

    /// En el hilo principal. Si la app está abierta se usa esa copia (aunque haya otra instalada).
    /// 128 px: se ve nítido en el iPhone tanto en la tarjeta de la app como en el Dock.
    @discardableResult
    func preparar(_ id: String) -> Data? {
        if let d = leer(id) { return d }
        guard Self.idValido(id),
              let url = NSRunningApplication.runningApplications(withBundleIdentifier: id).first?.bundleURL
                ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else { return nil }
        let imagen = NSWorkspace.shared.icon(forFile: url.path)
        guard let png = Self.png(imagen, lado: 128) else { return nil }
        cerrojo.lock()
        if cache.count > 80 { cache.removeAll() }
        cache[id] = png
        cerrojo.unlock()
        return png
    }

    static func png(_ imagen: NSImage, lado: Int) -> Data? {
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: lado, pixelsHigh: lado,
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let contexto = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = contexto
        contexto.imageInterpolation = .high
        imagen.draw(in: NSRect(x: 0, y: 0, width: lado, height: lado), from: .zero, operation: .copy, fraction: 1)
        NSGraphicsContext.restoreGraphicsState()
        return rep.representation(using: .png, properties: [:])
    }
}

/// La chispa de Claude, leída de la app de Claude instalada (no se copia al proyecto).
/// Es una imagen «plantilla»: negra con transparencia; el panel la pinta del color del estado.
enum Chispa {
    static func cargar() -> Data? {
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.anthropic.claudefordesktop")
        else { return nil }
        for nombre in ["TrayIconTemplate@3x.png", "TrayIconTemplate@2x.png", "TrayIconTemplate.png"] {
            let url = app.appendingPathComponent("Contents/Resources/\(nombre)")
            if let d = try? Data(contentsOf: url), d.count < 300_000, d.starts(with: [0x89, 0x50, 0x4E, 0x47]) {
                return d
            }
        }
        return nil
    }
}

// MARK: - Simulación (solo en modo prueba)

/// Datos inventados para revisar el panel sin leer ni tocar las apps reales.
enum Simulacion {
    static let apps: [String: String] = [
        "safari": "com.apple.Safari", "chrome": "com.google.Chrome", "finder": "com.apple.finder",
        "musica": "com.apple.Music", "word": "com.microsoft.Word", "garageband": "com.apple.garageband10",
        "claude": "com.anthropic.claudefordesktop",
        "whatsapp": "net.whatsapp.WhatsApp", "vistaprevia": "com.apple.Preview", "powerpoint": "com.microsoft.Powerpoint",
        "teams": "com.microsoft.teams2", "zoom": "us.zoom.xos", "vscode": "com.microsoft.VSCode",
        "excel": "com.microsoft.Excel",     // sin juego propio: muestra los botones generales
    ]

    struct Estado {
        var pestana = 3
        var etiqueta = 2
        var posicion = 42.0
        var sonando = true
        var momento = Date()
        var cancion = 0
    }

    /// `clave` puede llevar «-sinpermiso» o «-negado» (por ejemplo «safari-sinpermiso»).
    static func separar(_ clave: String) -> (app: String, permiso: String)? {
        var nombre = clave
        var permiso = "si"
        if nombre.hasSuffix("-sinpermiso") { nombre.removeLast(11); permiso = "preguntar" }
        if nombre.hasSuffix("-negado") { nombre.removeLast(7); permiso = "no" }
        guard apps[nombre] != nil else { return nil }
        return (nombre, permiso)
    }

    private static var pestanas: [Pestana] {
        [
            Pestana(t: T("Apple (Chile)", "Apple"), s: "apple.com"),
            Pestana(t: T("Pronóstico para Santiago", "Forecast for Santiago"), s: "meteochile.gob.cl"),
            Pestana(t: T("Escudero: el iPhone como barra táctil", "Escudero: your iPhone as a Touch Bar"), s: "github.com"),
            Pestana(t: T("Documentación de Swift", "Swift documentation"), s: "swift.org"),
            Pestana(t: T("Receta de pan amasado", "Homemade bread recipe"), s: "recetas.cl"),
            Pestana(t: T("Lluvias de primavera en el valle central y lo que viene para la semana",
                         "Spring rain in the central valley and what the rest of the week will bring"), s: "noticias.cl"),
            Pestana(t: T("Correo", "Mail"), s: "mail.google.com"),
            Pestana(t: T("Mapa de Chiloé", "Map of Chiloé"), s: "maps.apple.com"),
            Pestana(t: T("Pestaña nueva", "New tab"), s: ""),
        ]
    }

    private static var canciones: [(String, String, String, Double)] {
        [
            (T("Canción de prueba", "Test song"), T("Artista de prueba", "Test artist"), T("Álbum de prueba", "Test album"), 215),
            (T("Otra canción bastante más larga para ver cómo se corta", "Another, much longer song to see how it gets cut off"),
             T("Grupo inventado", "Made-up band"), T("Disco inventado", "Made-up record"), 184),
        ]
    }

    static func lectura(_ clave: String, _ e: Estado) -> LectorContexto.Lectura {
        guard let (app, permiso) = separar(clave) else { return LectorContexto.Lectura() }
        var l = LectorContexto.Lectura()
        var titulo = ""
        switch app {
        case "safari", "chrome":
            titulo = pestanas[max(0, min(pestanas.count - 1, e.pestana - 1))].t
            l.permiso = permiso
            if permiso == "si" { l.navegador = InfoNavegador(actual: e.pestana, total: pestanas.count, pestanas: pestanas) }
        case "finder":
            titulo = T("Descargas", "Downloads")
            l.permiso = permiso
            if permiso == "si" {
                l.finder = InfoFinder(carpeta: titulo, seleccion: 1, nombre: T("Cosecha 2026.xlsx", "Harvest 2026.xlsx"),
                                      clase: T("Libro de Microsoft Excel", "Microsoft Excel workbook"), tamano: 245_760, etiqueta: e.etiqueta)
            }
        case "musica":
            titulo = T("Música", "Music")
            l.permiso = permiso
            if permiso == "si" {
                let c = canciones[e.cancion % canciones.count]
                l.musica = InfoMusica(estado: e.sonando ? "sonando" : "pausa", cancion: c.0, artista: c.1, album: c.2,
                                      duracion: c.3, posicion: e.posicion,
                                      leido: e.momento.timeIntervalSince1970 * 1000, portada: "")
            }
        case "word": titulo = T("Informe de temporada.docx", "Season report.docx")
        case "garageband": titulo = T("Mi canción - Pistas", "My song - Tracks")
        default: titulo = "Claude"
        }
        l.titulo = titulo
        return l
    }
}
