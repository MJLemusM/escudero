import AppKit
import ApplicationServices

// MARK: - Botones (botones.json)

struct Boton: Codable, Equatable {
    var id: String
    var etiqueta: String
    var icono: String
    var atajo: String?
    var color: String?
}

struct JuegoBotones: Codable, Equatable {
    var nombre: String
    var botones: [Boton]
}

struct ConfigBotones: Codable, Equatable {
    var apps: [String: JuegoBotones]
    var general: JuegoBotones
}

/// Archivos del panel. Primero busca en la carpeta de datos (~/Library/Application Support/Botonera),
/// así el panel y los botones se pueden ajustar sin recompilar la app; si no están, usa los de la app.
final class Recursos {
    let dirDatos: URL
    private(set) var icono: Data?
    private(set) var chispa: Data?
    private var config: ConfigBotones?
    private var rutaConfig: URL?
    private var fechaConfig: Date?

    init(dirDatos: URL) {
        self.dirDatos = dirDatos
    }

    func url(_ nombre: String) -> URL? {
        let propio = dirDatos.appendingPathComponent(nombre)
        if FileManager.default.fileExists(atPath: propio.path) { return propio }
        let punto = nombre.lastIndex(of: ".") ?? nombre.endIndex
        let base = String(nombre[..<punto])
        let ext = punto < nombre.endIndex ? String(nombre[nombre.index(after: punto)...]) : nil
        return Bundle.main.url(forResource: base, withExtension: ext)
    }

    func panel() -> Data? {
        guard let u = url("panel.html") else { return nil }
        return try? Data(contentsOf: u)
    }

    /// Cambia cuando cambia panel.html: el iPhone la compara y, si es otra, se recarga solo.
    func marcaPanel() -> String {
        guard let u = url("panel.html"),
              let a = try? FileManager.default.attributesOfItem(atPath: u.path) else { return "" }
        let tam = (a[.size] as? NSNumber)?.intValue ?? 0
        let fecha = (a[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        return "\(tam)-\(Int(fecha))"
    }

    /// Animaciones de Clawd. No vienen con Escudero: son dibujos de rullerzhou (clawd-on-desk),
    /// publicados en clawd-touchbar con licencia AGPL-3.0. Quien las quiera las baja con
    /// `./traer-clawd.sh` a la carpeta clawd/ de sus datos (ver ORIGEN.txt ahí); sin ellas el panel
    /// muestra la chispa. Solo se leen estos nombres, nunca una ruta que mande el iPhone.
    static let animacionesClawd: Set<String> = [
        "clawd-bubble", "clawd-building", "clawd-carrying", "clawd-conducting", "clawd-debugger",
        "clawd-error", "clawd-happy", "clawd-headphones-groove", "clawd-idle-reading", "clawd-notification",
        "clawd-react-double-jump", "clawd-sleeping", "clawd-sweeping", "clawd-thinking", "clawd-typing",
    ]

    func clawd(_ nombre: String) -> Data? {
        guard Recursos.animacionesClawd.contains(nombre) else { return nil }
        let u = dirDatos.appendingPathComponent("clawd", isDirectory: true).appendingPathComponent(nombre + ".gif")
        guard let gif = try? Data(contentsOf: u), gif.count < 2_000_000, gif.starts(with: Data("GIF8".utf8))
        else { return nil }
        return gif
    }

    func botones() -> ConfigBotones? {
        if config == nil { recargarSiCambio() }
        return config
    }

    /// Vuelve a leer botones.json si cambió. Devuelve true si la lista de botones cambió.
    @discardableResult
    func recargarSiCambio() -> Bool {
        guard let u = url("botones.json") else { return false }
        let fecha = (try? FileManager.default.attributesOfItem(atPath: u.path))?[.modificationDate] as? Date
        if u == rutaConfig, fecha == fechaConfig { return false }
        rutaConfig = u
        fechaConfig = fecha
        guard let datos = try? Data(contentsOf: u) else { return false }
        do {
            let nueva = try JSONDecoder().decode(ConfigBotones.self, from: datos)
            let cambio = nueva != config
            config = nueva
            if cambio { Registro.anotar("Botones leídos de \(u.path)") }
            return cambio
        } catch {
            Registro.anotar("botones.json tiene un error y no lo usé: \(error)")
            return false
        }
    }

    /// La chispa de Claude (se lee una vez, antes de abrir el servidor).
    func cargarChispa() {
        chispa = Chispa.cargar()
        Registro.anotar(chispa == nil ? "No encontré la chispa de Claude: el panel usa un dibujo propio."
                                      : "Chispa de Claude leída de la app de Claude.")
    }

    /// Ícono para «Agregar a inicio» en el iPhone (180 × 180). Lo dibuja Icono/icono.swift junto con
    /// el del Mac (`./construir.sh icono`).
    func prepararIcono() {
        guard let u = url("icono-iphone.png") else { return }
        icono = try? Data(contentsOf: u)
    }
}

// MARK: - Acciones

struct Accion {
    var id: String
    var juego: String?
    var app: String?
    var valor: Double?
    var sesion: String?     // solo claude.*: el local_… de la sesión
}

/// Una orden «contexto.*» ya revisada en el hilo principal, lista para el servidor.
enum PlanContexto {
    case listo(String)                  // no hay que hacer nada más (o es una prueba)
    case fallo(String)
    case permiso(id: String, nombre: String)
    case guion(String, nombreApp: String, mensaje: String, comprobar: ((NSAppleEventDescriptor?) -> String?)?)
}

/// Lo que el iPhone puede pedir. Solo botones de botones.json, una lista fija del sistema,
/// unas pocas órdenes por app (cambiar de pestaña, color del Finder, canción de Música),
/// abrir en la app de Claude una de las sesiones que muestra el panel y traer al frente una de
/// las apps abiertas de la pestaña Dock:
/// el teléfono no puede escribir texto ni ejecutar comandos en el Mac.
/// Todo lo de aquí se llama en el hilo principal.
final class Mando {
    let almacen: Almacen
    let recursos: Recursos
    let lector: LectorContexto
    let iconos: IconosApps
    let prueba: Bool
    var simulado: String?           // solo en prueba: app inventada
    let macEnUso = MacEnUso()       // mientras lo usas, el panel mantiene encendido el iPhone
    /// Se llama en el hilo principal cuando la pantalla del Mac se bloquea o se desbloquea.
    var alCambiarBloqueo: ((_ bloqueado: Bool) -> Void)?
    private var bloqueadoAntes = false
    private(set) var appActual = AppFrente(id: "", nombre: "", juego: "general", botones: [])
    private var pidActual: pid_t = 0
    private var leyendo = false
    private var musicaPrevia: InfoMusica?
    private var accesoPrevio: Bool?         // para anotar cuando cambia el permiso de Accesibilidad
    private var sim = Simulacion.Estado()
    private var yaPedido = false
    private let volumenConAviso = VolumenConAviso()
    private var avisosDock: [String: String] = [:]      // bundle id → aviso del Dock («3»)
    private var leyendoAvisos = false
    private var ultimosAvisos = Date.distantPast
    private var avisosAnotados = false
    private var avisosFalla = false
    private let colaAvisos = DispatchQueue(label: "local.botonera.avisos-dock")
    private let corredor = CorredorAtajos()
    private let ventanas = Ventanas()
    private let medidor = MedidorMac()
    private var atajosLeidos = EstadoAtajos()
    private var leyendoAtajos = false
    private var ultimosAtajos = Date.distantPast
    private var atajosFallaAnotada = false
    private var fallosAtajos: [String: Date] = [:]      // id → hasta cuándo se ve «No funcionó»

    init(almacen: Almacen, recursos: Recursos, lector: LectorContexto, iconos: IconosApps, prueba: Bool) {
        self.almacen = almacen
        self.recursos = recursos
        self.lector = lector
        self.iconos = iconos
        self.prueba = prueba
        corredor.alCambiar = { [weak self] id, corriendo, fallo in self?.cambioAtajo(id, corriendo: corriendo, fallo: fallo) }
        let enUso = macEnUso.enUso, bloqueado = macEnUso.bloqueado
        bloqueadoAntes = bloqueado
        almacen.modificar {
            $0.mac.enUso = enUso
            $0.mac.bloqueado = bloqueado
        }
        macEnUso.alCambiar = { [weak self] enUso, motivo in
            guard let self else { return }
            let bloqueado = motivo == MacEnUso.bloqueo
            self.almacen.modificar {
                $0.mac.enUso = enUso
                $0.mac.bloqueado = bloqueado
            }
            Registro.anotar(enUso ? "Mac en uso." : "Mac sin uso (\(motivo ?? "?")).")
            if bloqueado != self.bloqueadoAntes {
                self.bloqueadoAntes = bloqueado
                self.alCambiarBloqueo?(bloqueado)
            }
        }
    }

    func actualizarApp() {
        let id: String
        let nombreApp: String
        let pid: pid_t
        if let s = simulado, let (app, _) = Simulacion.separar(s), let bid = Simulacion.apps[app] {
            id = bid
            let ruta = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bid)?.path
            nombreApp = ruta.map { FileManager.default.displayName(atPath: $0) } ?? app
            pid = -1
        } else {
            guard let frente = NSWorkspace.shared.frontmostApplication else { return }
            id = frente.bundleIdentifier ?? ""
            if id == Bundle.main.bundleIdentifier { return }    // nuestra propia ventana
            nombreApp = frente.localizedName ?? "App"
            pid = frente.processIdentifier
        }
        guard let config = recursos.botones() else { return }
        let propio = config.apps[id]
        let juego = propio ?? config.general
        var nueva = AppFrente(
            id: id,
            nombre: propio?.nombre ?? nombreApp,
            juego: propio == nil ? "general" : id,
            botones: juego.botones.map { BotonPanel(id: $0.id, etiqueta: $0.etiqueta, icono: $0.icono, color: $0.color) })
        let mismaApp = simulado == nil && id == appActual.id && pid == pidActual
        if mismaApp {
            // Solo cambiaron los botones: se mantiene lo que ya se sabía de la ventana.
            nueva.titulo = appActual.titulo
            nueva.permiso = appActual.permiso
            nueva.navegador = appActual.navegador
            nueva.finder = appActual.finder
            nueva.musica = appActual.musica
        } else {
            musicaPrevia = nil
            iconos.preparar(id)
        }
        pidActual = pid
        appActual = nueva
        almacen.modificar { $0.app = nueva }
        if !mismaApp { refrescarContexto(forzar: true) }
    }

    func revisarBotones() {
        if recursos.recargarSiCambio() { actualizarApp() }
    }

    /// Cuando se abre, se cierra, se oculta o pasa al frente una app, o cambian sus avisos.
    func actualizarDock() {
        let lista = DockMac.leer(avisos: avisosDock)
        almacen.modificar { $0.dock = lista }
    }

    /// Los avisos del Dock cambian sin que macOS avise: se leen cada 2 segundos, solo mientras
    /// alguien mira el panel y nunca en modo prueba (ahí no se lee ninguna app real).
    func revisarAvisosDock() {
        guard !prueba, !leyendoAvisos, almacen.alguienMira, Date().timeIntervalSince(ultimosAvisos) >= 2 else { return }
        leyendoAvisos = true
        ultimosAvisos = Date()
        colaAvisos.async { [weak self] in
            let leidos = AvisosDock.leer()
            DispatchQueue.main.async {
                guard let self else { return }
                self.leyendoAvisos = false
                // Una línea en el registro la primera vez que funciona y la primera vez que falla.
                if let leidos, !self.avisosAnotados {
                    self.avisosAnotados = true
                    Registro.anotar("Avisos del Dock: los leo bien (ahora \(leidos.count) apps con aviso).")
                } else if leidos == nil, !self.avisosFalla {
                    self.avisosFalla = true
                    Registro.anotar("Avisos del Dock: no pude leerlos ("
                        + (AXIsProcessTrusted() ? "el Dock no respondió)." : "falta el permiso de Accesibilidad)."))
                }
                let nuevos = leidos ?? [:]
                guard nuevos != self.avisosDock else { return }
                self.avisosDock = nuevos
                self.actualizarDock()
            }
        }
    }

    // MARK: Atajos de macOS (atajo.*)

    /// La carpeta «Escudero» de la app Atajos: macOS no avisa cuando cambia, así que se vuelve a leer
    /// cada 3 segundos mientras el iPhone muestra la pestaña Atajos, y cada 30 si mira otra.
    /// Leerla no corre ningún atajo.
    func revisarAtajos(forzar: Bool = false) {
        let cada: TimeInterval = almacen.mira("at") ? 3 : 30
        guard !leyendoAtajos, forzar || (almacen.alguienMira && Date().timeIntervalSince(ultimosAtajos) >= cada)
        else { return }
        leyendoAtajos = true
        ultimosAtajos = Date()
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let leido = AtajosMac.leer()
            DispatchQueue.main.async {
                guard let self else { return }
                self.leyendoAtajos = false
                if let leido {
                    self.atajosLeidos = leido
                } else if !self.atajosFallaAnotada {
                    self.atajosFallaAnotada = true
                    Registro.anotar("Atajos: no pude leer la carpeta «\(AtajosMac.carpeta)» de la app Atajos.")
                }
                self.publicarAtajos()
            }
        }
    }

    /// Junta lo leído con lo que está corriendo ahora y lo que acaba de fallar.
    private func publicarAtajos() {
        var e = atajosLeidos
        let ahora = Date()
        fallosAtajos = fallosAtajos.filter { $0.value > ahora }
        for i in e.lista.indices {
            e.lista[i].corriendo = corredor.estaCorriendo(e.lista[i].id)
            e.lista[i].fallo = fallosAtajos[e.lista[i].id] != nil
        }
        almacen.modificar { $0.atajos = e }
    }

    private func cambioAtajo(_ id: String, corriendo: Bool, fallo: Bool) {
        if fallo {
            fallosAtajos[id] = Date().addingTimeInterval(6)
            DispatchQueue.main.asyncAfter(deadline: .now() + 6.1) { [weak self] in self?.publicarAtajos() }
        } else {
            fallosAtajos[id] = nil
        }
        publicarAtajos()
    }

    enum InicioAtajo {
        case listo(String)
        case fallo(String)
        case enMarcha(CorredorAtajos.Ejecucion)
    }

    /// Solo corre un atajo que el panel está mostrando (es decir, de la carpeta «Escudero»).
    func correrAtajo(_ a: Accion) -> InicioAtajo {
        guard a.id == "atajo.correr" else { return .fallo("Ese botón no existe.") }
        guard let id = a.app, AtajosMac.idValido(id),
              let atajo = almacen.leer().1.atajos.lista.first(where: { $0.id == id })
        else { return .fallo("Ese atajo ya no está en la carpeta «\(AtajosMac.carpeta)» de Atajos.") }
        if prueba { return .listo("Prueba: correría «\(atajo.nombre)»") }
        if corredor.estaCorriendo(id) { return .listo("«\(atajo.nombre)» ya está corriendo") }
        guard let ejecucion = corredor.correr(id: id, nombre: atajo.nombre) else {
            return .fallo("No pude correr «\(atajo.nombre)».")
        }
        return .enMarcha(ejecucion)
    }

    /// Título de la ventana e información de la app. Solo mientras alguien mira el panel.
    func refrescarContexto(forzar: Bool = false) {
        if simulado != nil {
            aplicar(Simulacion.lectura(simulado ?? "", sim))
            return
        }
        if prueba { return }        // en prueba no se lee ninguna app real
        guard forzar || almacen.alguienMira, !leyendo, !appActual.id.isEmpty, pidActual > 0 else { return }
        leyendo = true
        let id = appActual.id
        let pid = pidActual
        lector.leer(id: id, pid: pid, conAccesibilidad: AXIsProcessTrusted()) { [weak self] lectura in
            guard let self else { return }
            self.leyendo = false
            guard self.appActual.id == id, self.pidActual == pid else { return }
            self.aplicar(lectura)
        }
    }

    private func aplicar(_ l: LectorContexto.Lectura) {
        // La posición de la canción avanza sola en el iPhone: solo se avisa si saltó.
        var musica = l.musica
        if var m = musica, let p = musicaPrevia, p.cancion == m.cancion, p.estado == m.estado,
           p.portada == m.portada, p.duracion == m.duracion, let p0 = p.posicion, let p1 = m.posicion {
            let esperado = p.estado == "sonando" ? p0 + (m.leido - p.leido) / 1000 : p0
            if abs(esperado - p1) < 1.5 {
                m.posicion = p0
                m.leido = p.leido
                musica = m
            }
        }
        musicaPrevia = musica
        var app = appActual
        app.titulo = l.titulo
        app.permiso = l.permiso
        app.navegador = l.navegador
        app.finder = l.finder
        app.musica = musica
        guard app != appActual else { return }
        appActual = app
        almacen.modificar { $0.app = app }
    }

    /// Batería, procesador, memoria, red… solo mientras alguien mira la pestaña Mac.
    func actualizarMedidas() {
        guard almacen.mira("mac") else { return }
        let m = medidor.medir()
        almacen.modificar { $0.medidas = m }
    }

    func actualizarSistema() {
        let volumen = Audio.volumen().map { ($0 * 100).rounded() / 100 }
        let silencio = Audio.silencio()
        let brillo = Brillo.leer().map { ($0 * 100).rounded() / 100 }
        let salidas = Audio.salidas()
        let acceso = AXIsProcessTrusted()
        if let previo = accesoPrevio, previo != acceso {
            Registro.anotar("Accesibilidad: " + (acceso ? "con permiso" : "sin permiso"))
        }
        accesoPrevio = acceso
        almacen.modificar {
            $0.sistema = EstadoSistema(volumen: volumen, silencio: silencio, brillo: brillo, salidas: salidas)
            $0.mac.accesibilidad = acceso
        }
    }

    private func conPermiso() -> Bool {
        if AXIsProcessTrusted() { return true }
        if !yaPedido {
            yaPedido = true
            pedirAccesibilidad()
        }
        return false
    }

    private let sinPermiso = "Falta el permiso de Accesibilidad en el Mac."

    func ejecutar(_ a: Accion) -> (ok: Bool, mensaje: String) {
        if a.id.hasPrefix("sistema.") { return ejecutarSistema(a) }
        if a.id.hasPrefix("claude.") { return ejecutarClaude(a) }
        if a.id.hasPrefix("dock.") { return ejecutarDock(a) }
        if a.id.hasPrefix("ventana.") { return ejecutarVentana(a) }
        if a.id.hasPrefix("atajo.") { return (false, "Ese botón no existe.") }     // van por `correrAtajo`
        guard let config = recursos.botones() else { return (false, "No pude leer la lista de botones del Mac.") }
        guard a.juego == appActual.juego, a.app == appActual.id else {
            return (false, "Cambió la app al frente: vuelve a tocar el botón.")
        }
        let juego = appActual.juego == "general" ? config.general : config.apps[appActual.juego]
        guard let boton = juego?.botones.first(where: { $0.id == a.id }) else { return (false, "Ese botón ya no existe.") }
        guard let texto = boton.atajo, let atajo = Teclado.interpretar(texto) else {
            return (false, "El atajo de «\(boton.etiqueta)» no es válido en botones.json.")
        }
        if prueba { return (true, "Prueba: \(boton.etiqueta) enviaría \(atajo.texto) a \(appActual.nombre)") }
        guard conPermiso() else { return (false, sinPermiso) }
        Teclado.enviar(atajo)
        return (true, boton.etiqueta)
    }

    // MARK: Órdenes de la tarjeta de la app (contexto.*)

    private static let colores = ["Sin etiqueta", "Etiqueta naranja", "Etiqueta roja", "Etiqueta amarilla",
                                  "Etiqueta azul", "Etiqueta morada", "Etiqueta verde", "Etiqueta gris"]

    static func minutos(_ s: Double) -> String {
        let t = Int(s.rounded(.down))
        return "\(t / 60):" + String(format: "%02d", t % 60)
    }

    private func textoSinPermiso(_ nombre: String) -> String {
        "Escudero no tiene permiso para ver \(nombre). En el Mac: Ajustes del Sistema › "
            + "Privacidad y seguridad › Automatización › Escudero."
    }

    func prepararContexto(_ a: Accion) -> PlanContexto {
        let app = appActual
        guard !app.id.isEmpty, a.app == app.id else { return .fallo("Cambió la app al frente: vuelve a tocar.") }
        guard AppsConInfo.tipo(app.id) != nil else { return .fallo("Esta app no tiene información para el panel.") }
        let nombre = app.nombre
        let orden = String(a.id.dropFirst("contexto.".count))

        if orden == "permitir" {
            switch app.permiso {
            case "si": return .listo("Escudero ya puede ver \(nombre).")
            case "no": return .fallo(textoSinPermiso(nombre))
            default: break
            }
            if prueba {
                if let s = simulado, s.hasSuffix("-sinpermiso") {
                    simulado = String(s.dropLast("-sinpermiso".count))
                    refrescarContexto()
                }
                return .listo("Prueba: el Mac preguntaría si Escudero puede ver \(nombre)")
            }
            return .permiso(id: app.id, nombre: nombre)
        }
        switch app.permiso {
        case "si": break
        case "no": return .fallo(textoSinPermiso(nombre))
        default: return .fallo("Primero toca «Pedir permiso en el Mac».")
        }

        switch orden {
        case "pestana":
            guard let nav = app.navegador else { return .fallo("No hay pestañas que mostrar.") }
            guard let v = a.valor, v.isFinite, v == v.rounded(), v >= 1, v <= Double(nav.total) else {
                return .fallo("Esa pestaña ya no existe.")
            }
            let i = Int(v)
            let titulo = i <= nav.pestanas.count ? nav.pestanas[i - 1].t : "Pestaña \(i)"
            if prueba {
                sim.pestana = i
                refrescarContexto()
                return .listo("Prueba: cambiaría a «\(titulo)»")
            }
            guard let fuente = Guiones.pestana(app.id, i) else { return .fallo("Ese botón no existe.") }
            return .guion(fuente, nombreApp: nombre, mensaje: titulo, comprobar: { r in
                (r?.int32Value ?? 0) == 1 ? nil : "Esa pestaña ya no existe."
            })
        case "etiqueta":
            guard let f = app.finder else { return .fallo("No hay información del Finder.") }
            guard f.seleccion > 0 else { return .fallo("Primero selecciona algo en el Finder.") }
            guard let v = a.valor, v.isFinite, v == v.rounded(), v >= 0, v <= 7 else { return .fallo("Ese color no existe.") }
            let n = Int(v)
            if prueba {
                sim.etiqueta = n
                refrescarContexto()
                return .listo("Prueba: \(Self.colores[n])")
            }
            return .guion(Guiones.etiqueta(n), nombreApp: "Finder", mensaje: Self.colores[n], comprobar: { r in
                let total = Int(r?.int32Value ?? 0)
                if total == 0 { return "No hay nada seleccionado en el Finder." }
                if total > 500 { return "Son demasiados ítems: selecciona 500 o menos." }
                return nil
            })
        case "posicion":
            guard let m = app.musica, m.estado != "detenida" else { return .fallo("No suena nada en Música.") }
            guard let v = a.valor, v.isFinite, v >= 0 else { return .fallo("Esa posición no es válida.") }
            let s = min(v, m.duracion ?? v)
            if prueba {
                sim.posicion = s
                sim.momento = Date()
                refrescarContexto()
                return .listo("Prueba: ir a \(Self.minutos(s))")
            }
            return .guion(Guiones.posicion(s), nombreApp: nombre, mensaje: "Ir a \(Self.minutos(s))", comprobar: nil)
        case "reproducir", "siguiente", "anterior":
            guard app.musica != nil, let fuente = Guiones.musica(orden) else { return .fallo("No hay información de Música.") }
            let texto = orden == "reproducir" ? "Reproducir o pausa"
                : orden == "siguiente" ? "Canción siguiente" : "Canción anterior"
            if prueba {
                if orden == "reproducir" {
                    if sim.sonando { sim.posicion += Date().timeIntervalSince(sim.momento) }
                    sim.sonando.toggle()
                } else {
                    sim.cancion += 1
                    sim.posicion = 0
                }
                sim.momento = Date()
                refrescarContexto()
                return .listo("Prueba: \(texto)")
            }
            return .guion(fuente, nombreApp: nombre, mensaje: texto, comprobar: nil)
        default:
            return .fallo("Ese botón no existe.")
        }
    }

    private func ejecutarSistema(_ a: Accion) -> (ok: Bool, mensaje: String) {
        if a.id == "sistema.salida" { return ejecutarSalida(a) }
        let nombres = [
            "sistema.anterior": "Anterior", "sistema.reproducir": "Reproducir o pausa",
            "sistema.siguiente": "Siguiente", "sistema.silencio": "Silencio", "sistema.volumen": "Volumen",
            "sistema.brillo_menos": "Brillo −", "sistema.brillo_mas": "Brillo +",
            "sistema.teclado_menos": "Luz del teclado −", "sistema.teclado_mas": "Luz del teclado +",
            "sistema.captura": "Captura", "sistema.bloquear": "Bloquear",
        ]
        guard let nombre = nombres[a.id] else { return (false, "Ese botón no existe.") }
        if prueba { return (true, "Prueba: \(nombre)") }
        var mensaje = nombre
        switch a.id {
        case "sistema.anterior", "sistema.reproducir", "sistema.siguiente":
            guard conPermiso() else { return (false, sinPermiso) }
            let tecla = a.id == "sistema.anterior" ? Multimedia.anterior
                : a.id == "sistema.siguiente" ? Multimedia.siguiente : Multimedia.reproducir
            Multimedia.pulsar(tecla)
        // Silencio, volumen y brillo usan las teclas del Mac cuando hay permiso de Accesibilidad:
        // así macOS hace el cambio y muestra su propio aviso, como con el teclado. Sin permiso,
        // el cambio se hace directo y sin aviso.
        case "sistema.silencio":
            let actual = Audio.silencio()
            if AXIsProcessTrusted() {
                Multimedia.pulsar(Multimedia.silencio)
                if let actual { mensaje = actual ? "Sonido" : "Silencio" }
            } else if let actual, Audio.ponerSilencio(!actual) {
                mensaje = actual ? "Sonido" : "Silencio"
            } else {
                _ = conPermiso()
                return (false, sinPermiso)
            }
        case "sistema.volumen":
            guard let v = a.valor, v.isFinite else { return (false, "Falta el valor del volumen.") }
            guard Audio.sePuedeCambiarVolumen() else {
                return (false, "Esta salida de audio no deja cambiar el volumen desde aquí.")
            }
            if AXIsProcessTrusted() {
                volumenConAviso.pedir(v)
            } else {
                _ = Audio.ponerVolumen(v)
            }
            mensaje = "Volumen \(Int((max(0, min(1, v)) * 100).rounded())) %"
        case "sistema.brillo_menos", "sistema.brillo_mas":
            let subir = a.id == "sistema.brillo_mas"
            let actual = Brillo.leer()
            if AXIsProcessTrusted() {
                Multimedia.pulsar(subir ? Multimedia.subirBrillo : Multimedia.bajarBrillo)
                if let actual {
                    mensaje = "Brillo \(Int((Multimedia.paso(desde: actual, subir: subir) * 100).rounded())) %"
                }
            } else if let actual, Brillo.poner(actual + (subir ? 1.0 : -1.0) / 16) {
                mensaje = "Brillo \(Int((max(0, min(1, actual + (subir ? 1.0 : -1.0) / 16)) * 100).rounded())) %"
            } else {
                _ = conPermiso()
                return (false, sinPermiso)
            }
        case "sistema.teclado_menos", "sistema.teclado_mas":
            // Solo con la tecla del Mac (macOS muestra su aviso); sin permiso no hay otro camino.
            guard conPermiso() else { return (false, sinPermiso) }
            Multimedia.pulsar(a.id == "sistema.teclado_mas" ? Multimedia.subirLuzTeclado : Multimedia.bajarLuzTeclado)
        case "sistema.captura":
            guard conPermiso() else { return (false, sinPermiso) }
            if let atajo = Teclado.interpretar("ctrl+shift+cmd+4") { Teclado.enviar(atajo) }
            mensaje = "Captura: elige la zona en el Mac"
        case "sistema.bloquear":
            if !Pantalla.bloquear() {
                guard conPermiso() else { return (false, sinPermiso) }
                if let atajo = Teclado.interpretar("ctrl+cmd+q") { Teclado.enviar(atajo) }
            }
        default:
            break
        }
        actualizarSistema()
        // Las teclas las aplica macOS un instante después: volver a leer para el panel.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in self?.actualizarSistema() }
        return (true, mensaje)
    }

    /// Cambia por dónde suena el Mac. Solo a una de las salidas que muestra el panel
    /// (`valor` es su número y `app` su identificador: los dos tienen que coincidir).
    private func ejecutarSalida(_ a: Accion) -> (ok: Bool, mensaje: String) {
        guard let v = a.valor, v.isFinite, v == v.rounded(), v > 0, v <= Double(UInt32.max),
              let s = almacen.leer().1.sistema.salidas.first(where: { $0.id == UInt32(v) && $0.uid == (a.app ?? "") })
        else { return (false, "Esa salida de sonido ya no está en el Mac.") }
        if s.actual { return (true, "Ya suena por \(s.nombre)") }
        if prueba { return (true, "Prueba: el sonido pasaría a \(s.nombre)") }
        guard Audio.ponerSalida(s.id) else {
            actualizarSistema()
            return (false, "No pude pasar el sonido a \(s.nombre).")
        }
        actualizarSistema()
        return (true, "Sonido por \(s.nombre)")
    }

    // MARK: Sesiones de Claude (claude.*)

    /// Abre una sesión en la app de Claude con los mismos enlaces que usa la app en su menú del
    /// Dock y en Spotlight. Solo acepta sesiones que la Botonera está mostrando ahora.
    private func ejecutarClaude(_ a: Accion) -> (ok: Bool, mensaje: String) {
        guard a.id == "claude.abrir" || a.id == "claude.te_espera" else { return (false, "Ese botón no existe.") }
        guard let id = a.sesion, SesionesClaude.idValido(id) else { return (false, "Esa sesión no es válida.") }
        guard let sesion = almacen.leer().1.claude.sesiones.first(where: { $0.id == id }) else {
            return (false, "Esa sesión ya no está abierta en el Mac.")
        }
        let ruta = a.id == "claude.te_espera" ? "needs-input" : "continue"
        if prueba { return (true, "Prueba: abriría «\(sesion.nombre)» en Claude (\(ruta))") }
        guard let enlace = URL(string: "claude://code/\(ruta)?session=\(id)"),
              let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.anthropic.claudefordesktop")
        else { return (false, "No encontré la app de Claude en el Mac.") }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        NSWorkspace.shared.open([enlace], withApplicationAt: app, configuration: config) { _, error in
            if let error { Registro.anotar("No pude abrir la sesión en Claude: \(error.localizedDescription)") }
        }
        return (true, "Abriendo «\(sesion.nombre)» en el Mac")
    }

    // MARK: Dock (dock.*)

    /// Solo trae al frente una de las apps que muestra la pestaña Dock, y solo si sigue abierta
    /// (`valor` es su número de proceso y `app` su bundle id: los dos tienen que coincidir).
    /// Pestaña Mac: acomoda la ventana de la app que está al frente.
    private func ejecutarVentana(_ a: Accion) -> (ok: Bool, mensaje: String) {
        let accion = String(a.id.dropFirst("ventana.".count))
        guard let que = Ventanas.nombres[accion] else { return (false, "Ese botón no existe.") }
        if prueba { return (true, "Prueba: la ventana de \(appActual.nombre) quedaría \(que)") }
        return ventanas.ejecutar(accion, pid: pidActual, nombre: appActual.nombre)
    }

    private func ejecutarDock(_ a: Accion) -> (ok: Bool, mensaje: String) {
        guard a.id == "dock.abrir" else { return (false, "Ese botón no existe.") }
        guard let v = a.valor, v.isFinite, v == v.rounded(), v > 0, v <= Double(Int32.max),
              let app = almacen.leer().1.dock.first(where: { $0.pid == Int32(v) && $0.id == (a.app ?? "") })
        else { return (false, "Esa app ya no está abierta en el Mac.") }
        if prueba { return (true, "Prueba: pondría \(app.nombre) al frente") }
        guard DockMac.traerAlFrente(pid: app.pid, id: app.id, nombre: app.nombre) else {
            actualizarDock()
            return (false, "\(app.nombre) ya se cerró.")
        }
        return (true, "\(app.nombre) al frente")
    }
}

// MARK: - Rutas del panel

/// Atiende los pedidos del iPhone (en hilos del servidor, nunca en el principal).
final class Puente {
    let almacen: Almacen
    let emparejamiento: Emparejamiento
    let recursos: Recursos
    let mando: Mando
    let cifrado: InfoCifrado
    let nombreLocal: String     // por ejemplo «mi-mac.local»
    let puertoSinCifrar: UInt16
    let desbloqueo: Desbloqueo
    let llaves: LlavesFaceID
    private let candadoPantalla = NSLock()
    private var pantallaAnotada: [String: String] = [:]     // IP → lo último anotado de su pantalla

    init(almacen: Almacen, emparejamiento: Emparejamiento, recursos: Recursos, mando: Mando, cifrado: InfoCifrado,
         nombreLocal: String, puertoSinCifrar: UInt16, desbloqueo: Desbloqueo, llaves: LlavesFaceID) {
        self.almacen = almacen
        self.emparejamiento = emparejamiento
        self.recursos = recursos
        self.mando = mando
        self.cifrado = cifrado
        self.nombreLocal = nombreLocal.lowercased()
        self.puertoSinCifrar = puertoSinCifrar
        self.desbloqueo = desbloqueo
        self.llaves = llaves
    }

    /// Solo se atiende si el pedido nombra al Mac por su nombre .local, por «localhost» o por una
    /// dirección IPv4. Así una página de internet no puede hacerse pasar por el panel
    /// (lo que se conoce como «DNS rebinding»).
    private func anfitrionValido(_ host: String?) -> Bool {
        guard var h = host?.lowercased(), !h.isEmpty else { return false }
        if let dosPuntos = h.lastIndex(of: ":") { h = String(h[..<dosPuntos]) }
        if h.hasSuffix(".") { h.removeLast() }
        if h == nombreLocal || h == "localhost" { return true }
        let partes = h.split(separator: ".", omittingEmptySubsequences: false)
        return partes.count == 4 && partes.allSatisfy { UInt8($0) != nil }
    }

    private struct Envoltorio: Encodable {
        let v: Int
        let i: String
        let p: String           // marca del panel
        let ahora: Double
        let estado: EstadoPanel
    }

    /// La página de pasos manda la hora del iPhone (t, en milisegundos). Con la fecha mal, iOS no
    /// acepta el certificado (o lo da por vencido), así que queda anotado.
    private func revisarHora(_ p: Peticion) {
        guard let t = p.consulta["t"].flatMap({ Double($0) }) else { return }
        let diferencia = t / 1000 - Date().timeIntervalSince1970
        guard abs(diferencia) > 300 else { return }
        let m = Int((abs(diferencia) / 60).rounded())
        let lapso = m < 120 ? "\(m) minutos" : m < 2880 ? "\(m / 60) horas" : "\(m / 1440) días"
        Registro.anotar("La hora de \(p.ip) va \(lapso) " + (diferencia < 0 ? "atrasada" : "adelantada")
                        + " respecto del Mac: con la fecha mal, iOS puede rechazar el certificado.")
    }

    func manejar(_ p: Peticion) -> Respuesta {
        guard anfitrionValido(p.cabeceras["host"]) else {
            Registro.anotar("Rechazado \(p.ip): nombre de equipo no permitido (\(p.cabeceras["host"] ?? "sin nombre"))")
            return .texto("Nombre de equipo no permitido.", estado: 400)
        }
        let emparejado = { self.emparejamiento.valida(p.cabeceras["x-botonera"]) }
        // Con un iPhone emparejado por la conexión cifrada, el panel sin cifrar ya no hace nada:
        // solo muestra cómo abrir el cifrado (y sigue entregando el certificado y sus pasos).
        if !p.cifrada, p.ruta.hasPrefix("/api/"), p.ruta != "/api/error", p.ruta != "/api/cifrado",
           emparejamiento.soloCifrado {
            return .json(["ok": false, "error": "cifrado", "https": cifrado.direccion + "/"], estado: 403)
        }
        switch (p.metodo, p.ruta) {
        case ("GET", "/"), ("GET", "/index.html"):
            guard let html = recursos.panel() else { return .texto("Falta el panel.", estado: 500) }
            return Respuesta(estado: 200, tipo: "text/html; charset=utf-8", cuerpo: html)
        case ("GET", "/cifrado"):
            guard let u = recursos.url("cifrado.html"), let html = try? Data(contentsOf: u) else {
                return .texto("Falta la página.", estado: 500)
            }
            Registro.anotar("Pasos de la conexión cifrada abiertos desde \(p.ip) (\(HTTP.equipo(p.cabeceras["user-agent"])))"
                            + (p.cifrada ? " por la conexión cifrada." : "."))
            // Esta página revisa si el iPhone ya confía en el certificado cargando una imagen por https.
            return Respuesta(estado: 200, tipo: "text/html; charset=utf-8", cuerpo: html,
                             politica: HTTP.politicaPaginas.replacingOccurrences(
                                of: "img-src 'self' data:", with: "img-src 'self' data: \(cifrado.direccion)"))
        case ("GET", "/certificado.cer"):
            guard let der = cifrado.raiz else { return .texto("La conexión cifrada aún no está lista.", estado: 404) }
            Registro.anotar("Certificado descargado desde \(p.ip) (\(HTTP.equipo(p.cabeceras["user-agent"]))): "
                            + "falta instalarlo en Ajustes y confiar en él.")
            return Respuesta(estado: 200, tipo: "application/x-x509-ca-cert", cuerpo: der)
        case ("GET", "/api/cifrado"):
            revisarHora(p)
            return .json(["ok": true, "listo": cifrado.listo, "https": cifrado.direccion + "/",
                          "http": "http://\(cifrado.anfitrion):\(puertoSinCifrar)/",
                          "nombre": cifrado.nombreRaiz, "solo": emparejamiento.soloCifrado, "aqui": p.cifrada,
                          "ahora": Int(Date().timeIntervalSince1970 * 1000)])
        case ("GET", "/apple-touch-icon.png"), ("GET", "/apple-touch-icon-precomposed.png"), ("GET", "/icono.png"):
            guard let png = recursos.icono else { return .texto("", estado: 404) }
            return Respuesta(estado: 200, tipo: "image/png", cuerpo: png)
        case ("GET", "/favicon.ico"):
            return Respuesta(estado: 204, tipo: "text/plain", cuerpo: Data())
        case ("POST", "/api/emparejar"):
            return emparejar(p)
        case ("POST", "/api/error"):
            anotarError(p)
            return Respuesta(estado: 204, tipo: "text/plain", cuerpo: Data())
        case ("GET", "/api/estado"):
            guard emparejado() else { return noEmparejado() }
            return estado(p)
        case ("POST", "/api/accion"):
            guard emparejado() else { return noEmparejado() }
            return accion(p)
        case ("POST", "/api/pantalla"):
            guard emparejado() else { return noEmparejado() }
            anotarPantalla(p)
            return Respuesta(estado: 204, tipo: "text/plain", cuerpo: Data())
        case ("GET", "/api/icono"):
            guard emparejado() else { return noEmparejado() }
            return icono(p)
        case ("GET", "/api/chispa"):
            guard emparejado() else { return noEmparejado() }
            guard let png = recursos.chispa else { return .json(["ok": false], estado: 404) }
            return .json(["ok": true, "png": png.base64EncodedString()])
        case ("GET", "/api/clawd"):
            guard emparejado() else { return noEmparejado() }
            guard let n = p.consulta["n"], let gif = recursos.clawd(n) else { return .json(["ok": false], estado: 404) }
            return .json(["ok": true, "gif": gif.base64EncodedString()])
        case ("GET", "/api/portada"):
            guard emparejado() else { return noEmparejado() }
            guard let id = p.consulta["id"], let jpg = mando.lector.portadaActual(id) else {
                return .json(["ok": false], estado: 404)
            }
            return .json(["ok": true, "jpg": jpg.base64EncodedString()])
        case ("GET", "/api/desbloqueo/alta"), ("POST", "/api/desbloqueo/alta"), ("GET", "/api/desbloqueo/reto"),
             ("POST", "/api/desbloqueo"):
            return desbloqueoFaceID(p)
        case ("POST", "/api/simular") where mando.prueba:
            guard emparejado() else { return noEmparejado() }
            return simular(p)
        default:
            return .texto("No encontrado.", estado: 404)
        }
    }

    // MARK: Desbloquear el Mac con Face ID

    /// Crear la llave de un iPhone y desbloquear con ella. Solo para un iPhone emparejado y por la
    /// conexión cifrada: Safari no deja usar Face ID en una página sin cifrar, y la llave vale solo
    /// para la dirección cifrada del Mac.
    /// Además, el iPhone tiene que haberse emparejado por la conexión cifrada: una llave entregada sin
    /// cifrar pudo verse en la Wi-Fi, y con ella otro equipo podría crear su propia llave de Face ID
    /// mientras el Mac espera una y después desbloquear el Mac.
    private func desbloqueoFaceID(_ p: Peticion) -> Respuesta {
        guard let iphone = emparejamiento.dispositivo(p.cabeceras["x-botonera"]) else { return noEmparejado() }
        guard p.cifrada else {
            return .json(["ok": false, "error": "Desbloquear con Face ID funciona solo con la conexión cifrada."],
                         estado: 403)
        }
        guard iphone.cifrado == true else {
            Registro.anotar("Desbloquear con Face ID: rechacé a \(iphone.nombre) (\(p.ip)): se emparejó sin cifrar.")
            return .json(["ok": false, "error": "Este iPhone se emparejó sin cifrar. Para usar Face ID, emparéjalo "
                            + "otra vez por la conexión cifrada (en el Mac: «Emparejar un iPhone…»)."], estado: 403)
        }
        func falla(_ texto: String, _ estado: Int) -> Respuesta { .json(["ok": false, "error": texto], estado: estado) }
        switch (p.metodo, p.ruta) {
        case ("GET", "/api/desbloqueo/alta"):
            guard desbloqueo.activo else {
                return falla("Primero, en el Mac: abre Escudero desde Spotlight y toca «Activar…» en «Desbloquear el Mac».", 409)
            }
            switch llaves.opcionesAlta(dispositivo: iphone.huella) {
            case .success(let o): return .json(o)
            case .failure(let f): return falla(f.texto, f.estado)
            }
        case ("POST", "/api/desbloqueo/alta"):
            guard p.cuerpo.count < 16384, let o = objeto(p) else { return falla("Pedido inválido.", 400) }
            // Safari no deja crear dos llaves para el mismo Mac en un iPhone: si ya tenía una, la espera se cierra.
            if o["ya"] as? Bool == true {
                guard llaves.altaAbierta else { return .json(["ok": true]) }
                llaves.cerrarAlta()
                Registro.anotar("Desbloquear con Face ID: \(iphone.nombre) (\(p.ip)) ya tenía su llave.")
                return .json(["ok": true, "mensaje": "Este iPhone ya tenía su llave: listo."])
            }
            // El nombre de la llave lo manda el panel (con el iOS de hoy); si no viene, el del emparejamiento.
            let propio = (o["nombre"] as? String).map {
                String(String.UnicodeScalarView($0.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }))
                    .trimmingCharacters(in: .whitespaces)
            }
            let nombreLlave = propio.flatMap { $0.isEmpty ? nil : String($0.prefix(40)) } ?? iphone.nombre
            switch llaves.registrar(o, dispositivo: iphone.huella, nombre: nombreLlave) {
            case .success(let nombre):
                Registro.anotar("Desbloquear con Face ID: \(nombre) creó su llave (\(p.ip)).")
                return .json(["ok": true, "mensaje": "Listo: ya puedes desbloquear el Mac con Face ID"])
            case .failure(let f):
                Registro.anotar("Desbloquear con Face ID: no acepté la llave de \(iphone.nombre) (\(p.ip)): \(f.detalle).")
                return falla(f.texto, f.estado)
            }
        case ("GET", "/api/desbloqueo/reto"):
            if let problema = desbloqueo.problema(alPedir: false) { return falla(problema.texto, problema.estado) }
            guard llaves.cantidad > 0 else {
                return falla("El Mac no tiene llaves: créala en los ajustes del panel (toca a Clawd).", 409)
            }
            return .json(llaves.reto(dispositivo: iphone.huella))
        case ("POST", "/api/desbloqueo"):
            guard p.cuerpo.count < 16384, let o = objeto(p) else { return falla("Pedido inválido.", 400) }
            // La firma se revisa primero (y el desafío se gasta), aunque después no se pueda desbloquear.
            switch llaves.verificar(o, dispositivo: iphone.huella) {
            case .failure(let f):
                Registro.anotar("Desbloqueo con Face ID rechazado (\(iphone.nombre), \(p.ip)): \(f.detalle).")
                return falla(f.texto, f.estado)
            case .success(let nombre):
                switch desbloqueo.pedir(desde: "\(nombre), \(p.ip)") {
                case .enMarcha(let mensaje):
                    return .json(["ok": true, "mensaje": mensaje])
                case .rechazo(let texto, let estado):
                    Registro.anotar("Face ID de \(nombre) (\(p.ip)) bien, pero no desbloqueé: \(texto)")
                    return falla(texto, estado)
                }
            }
        default:
            return .texto("No encontrado.", estado: 404)
        }
    }

    private func noEmparejado() -> Respuesta {
        .json(["ok": false, "error": "no_emparejado"], estado: 401)
    }

    private func objeto(_ p: Peticion) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: p.cuerpo)) as? [String: Any]
    }

    private func emparejar(_ p: Peticion) -> Respuesta {
        guard let o = objeto(p), let codigo = o["codigo"] as? String else {
            return .json(["ok": false, "error": "Pedido inválido."], estado: 400)
        }
        let nombre = (o["nombre"] as? String) ?? "iPhone"
        let yaCifrado = emparejamiento.soloCifrado
        switch emparejamiento.intentar(codigo: codigo, nombre: nombre, cifrada: p.cifrada) {
        case .llave(let llave, let olvidados):
            Registro.anotar("Emparejado: \(nombre) desde \(p.ip)" + (p.cifrada ? " por la conexión cifrada" : ""))
            if p.cifrada, !yaCifrado {
                Registro.anotar("Conexión cifrada activa: el panel sin cifrar quedó apagado"
                    + (olvidados == 0 ? "." : " y olvidé \(olvidados == 1 ? "1 llave entregada" : "\(olvidados) llaves entregadas") sin cifrar."))
            }
            return .json(["ok": true, "token": llave])
        case .error(let texto):
            Registro.anotar("Intento de emparejar fallido desde \(p.ip)")
            return .json(["ok": false, "error": texto], estado: 400)
        }
    }

    private func estado(_ p: Peticion) -> Respuesta {
        almacen.marcarVisto(pestana: p.consulta["ver"], sesion: p.consulta["ses"])
        let v = Int(p.consulta["v"] ?? "") ?? 0
        var (version, e) = p.consulta["i"] == almacen.instancia
            ? almacen.esperarCambio(desde: v, segundos: 20)
            : almacen.leer()
        almacen.marcarVisto()
        // Lo que dicen las conversaciones con Claude viaja solo por la conexión cifrada y solo a un
        // iPhone emparejado por ella: una llave entregada sin cifrar pudo verse en la Wi-Fi. (En prueba
        // el servidor atiende solo a este Mac: ahí también va por la otra, para revisar el panel.)
        let deConfianza = p.cifrada && emparejamiento.dispositivo(p.cabeceras["x-botonera"])?.cifrado == true
        if !deConfianza && !mando.prueba { e.claude.conversacion = nil }
        let sobre = Envoltorio(v: version, i: almacen.instancia, p: recursos.marcaPanel(),
                               ahora: Date().timeIntervalSince1970 * 1000, estado: e)
        // Campos siempre en el mismo orden: el panel compara el texto para saber si algo cambió
        // (sin esto el orden varía en cada respuesta y el panel se redibujaba entero cada vez).
        let codificador = JSONEncoder()
        codificador.outputFormatting = .sortedKeys
        guard let datos = try? codificador.encode(sobre) else { return .texto("Error.", estado: 500) }
        return Respuesta(estado: 200, tipo: "application/json; charset=utf-8", cuerpo: datos)
    }

    private func accion(_ p: Peticion) -> Respuesta {
        guard let o = objeto(p), let id = o["id"] as? String, id.count < 80 else {
            return .json(["ok": false, "error": "Pedido inválido."], estado: 400)
        }
        let sesion = (o["sesion"] as? String).flatMap { $0.count <= 80 ? $0 : nil }
        let a = Accion(id: id, juego: o["juego"] as? String, app: o["app"] as? String,
                       valor: (o["valor"] as? NSNumber)?.doubleValue, sesion: sesion)
        if id.hasPrefix("contexto.") { return accionContexto(a) }
        if id.hasPrefix("atajo.") { return accionAtajo(a) }
        let r = DispatchQueue.main.sync { mando.ejecutar(a) }
        return .json(r.ok ? ["ok": true, "mensaje": r.mensaje] : ["ok": false, "error": r.mensaje])
    }

    /// El atajo empieza en el hilo principal; aquí se espera un poco a que termine, para contestar
    /// «Listo» o el error. Si se demora más, sigue en el Mac y el panel lo muestra corriendo.
    private func accionAtajo(_ a: Accion) -> Respuesta {
        switch DispatchQueue.main.sync(execute: { mando.correrAtajo(a) }) {
        case .listo(let mensaje):
            return .json(["ok": true, "mensaje": mensaje])
        case .fallo(let mensaje):
            return .json(["ok": false, "error": mensaje])
        case .enMarcha(let e):
            guard e.esperar(2.5) else { return .json(["ok": true, "mensaje": "«\(e.nombre)» sigue corriendo en el Mac"]) }
            if e.exito { return .json(["ok": true, "mensaje": "Listo: \(e.nombre)"]) }
            return .json(["ok": false, "error": "«\(e.nombre)» no funcionó" + (e.error.isEmpty ? "." : ": \(e.error)")])
        }
    }

    /// Se revisa en el hilo principal y el guion corre aquí, sin detener el resto de la app.
    private func accionContexto(_ a: Accion) -> Respuesta {
        let plan = DispatchQueue.main.sync { mando.prepararContexto(a) }
        switch plan {
        case .listo(let mensaje):
            return .json(["ok": true, "mensaje": mensaje])
        case .fallo(let mensaje):
            return .json(["ok": false, "error": mensaje])
        case .permiso(let id, let nombre):
            mando.lector.pedirPermiso(id, nombre: nombre)
            return .json(["ok": true, "mensaje": "Mira el Mac: pregunta si Escudero puede ver \(nombre)."])
        case .guion(let fuente, let nombreApp, let mensaje, let comprobar):
            let r = mando.lector.ejecutar(fuente, nombreApp: nombreApp)
            DispatchQueue.main.async { self.mando.refrescarContexto(forzar: true) }
            if !r.ok { return .json(["ok": false, "error": r.error]) }
            if let problema = comprobar?(r.resultado) { return .json(["ok": false, "error": problema]) }
            return .json(["ok": true, "mensaje": mensaje])
        }
    }

    private func icono(_ p: Peticion) -> Respuesta {
        guard let id = p.consulta["app"], IconosApps.idValido(id) else { return .json(["ok": false], estado: 400) }
        let png = mando.iconos.leer(id) ?? DispatchQueue.main.sync { mando.iconos.preparar(id) }
        guard let png else { return .json(["ok": false], estado: 404) }
        return .json(["ok": true, "png": png.base64EncodedString()])
    }

    /// Solo en modo prueba: cambia la app inventada que ve el panel, si el Mac está en uso
    /// (`{"enUso": false}` = sin uso, como con la pantalla apagada), si está bloqueado
    /// (`{"bloqueado": true}`) o el desbloqueo con Face ID (`{"desbloqueo": "activar" | "alta" | "apagar"}`:
    /// «activar» guarda una contraseña inventada, solo en memoria, y abre la espera del alta).
    private func simular(_ p: Peticion) -> Respuesta {
        if let o = objeto(p), let enUso = o["enUso"] as? Bool {
            DispatchQueue.main.sync { mando.macEnUso.simulado = enUso ? .enUso : .sinUso }
            return .json(["ok": true, "mensaje": enUso ? "Simulando el Mac en uso" : "Simulando el Mac sin uso"])
        }
        if let o = objeto(p), let bloqueado = o["bloqueado"] as? Bool {
            DispatchQueue.main.sync { mando.macEnUso.simulado = bloqueado ? .bloqueado : .enUso }
            return .json(["ok": true, "mensaje": bloqueado ? "Simulando el Mac bloqueado" : "Simulando el Mac en uso"])
        }
        if let o = objeto(p), let que = o["desbloqueo"] as? String {
            switch que {
            case "activar":
                let problema = DispatchQueue.main.sync { () -> String? in
                    let r = desbloqueo.activar(con: "contraseña de prueba")
                    if r == nil { llaves.abrirAlta() }
                    return r
                }
                if let problema { return .json(["ok": false, "error": problema], estado: 400) }
                return .json(["ok": true, "mensaje": "Desbloqueo activado (prueba) y esperando la llave del iPhone"])
            case "alta":
                DispatchQueue.main.sync { llaves.abrirAlta() }
                return .json(["ok": true, "mensaje": "Esperando la llave del iPhone"])
            case "apagar":
                DispatchQueue.main.sync {
                    desbloqueo.desactivar()
                    llaves.olvidarTodas()
                }
                return .json(["ok": true, "mensaje": "Desbloqueo apagado"])
            default:
                return .json(["ok": false, "error": "¿activar, alta o apagar?"], estado: 400)
            }
        }
        guard let o = objeto(p), let app = o["app"] as? String, Simulacion.separar(app) != nil else {
            return .json(["ok": false, "error": "App desconocida."], estado: 400)
        }
        DispatchQueue.main.sync {
            mando.simulado = app
            mando.actualizarApp()
        }
        return .json(["ok": true, "mensaje": "Simulando \(app)"])
    }

    private func anotarError(_ p: Peticion) {
        guard p.cuerpo.count < 4096, let o = objeto(p) else { return }
        let m = String(((o["m"] as? String) ?? "").prefix(300))
        let ua = String(((o["ua"] as? String) ?? "").prefix(160))
        Registro.anotar("Error en el panel (\(p.ip)): \(m) · \(ua)")
    }

    /// El panel avisa cuando empieza o deja de mantener encendida la pantalla del iPhone, o si iOS
    /// no lo dejó. El panel avisa solo los cambios; aquí además se salta lo que ya se anotó.
    private func anotarPantalla(_ p: Peticion) {
        guard p.cuerpo.count < 1024, let o = objeto(p), let e = o["e"] as? String else { return }
        let d = String(((o["d"] as? String) ?? "").prefix(120))
        let texto: String
        switch e {
        case "activa": texto = "la mantengo encendida mientras usas el Mac."
        case "libre": texto = "se apagará sola" + (d.isEmpty ? "." : " (\(d)).")
        case "falla": texto = "no pude mantenerla encendida" + (d.isEmpty ? "." : ": \(d).")
        default: return
        }
        candadoPantalla.lock()
        let repetido = pantallaAnotada[p.ip] == e + d
        pantallaAnotada[p.ip] = e + d
        candadoPantalla.unlock()
        if !repetido { Registro.anotar("Pantalla del iPhone (\(p.ip)): " + texto) }
    }
}
