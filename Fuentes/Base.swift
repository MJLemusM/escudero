import Foundation

/// Opciones de arranque. `--prueba` es para revisar la app sin tocar el Mac:
/// no muestra menú ni ventanas y nunca ejecuta los botones (solo dice qué haría).
struct Opciones {
    var puerto: UInt16 = 8090
    var puertoCifrado: UInt16 = 8443    // el panel con conexión cifrada (https)
    var prueba = false
    var simular: String?        // solo con --prueba: app inventada (safari, finder, musica…)
    /// Solo con --prueba: nombre para la conexión cifrada (por ejemplo «localhost», así el simulador
    /// de iOS llega a la copia de prueba, que solo escucha en este Mac).
    var anfitrionPrueba: String?
    var datos: URL
    /// «--idioma es|en|automatico»: solo por esta vez, sin guardarlo (para probar y para las capturas).
    var idioma: Idioma.Eleccion?

    init(argumentos: [String]) {
        var rutaDatos: String?
        var i = 1
        while i < argumentos.count {
            let a = argumentos[i]
            if a == "--prueba" {
                prueba = true
            } else if a == "--simular", i + 1 < argumentos.count {
                simular = argumentos[i + 1]
                i += 1
            } else if a == "--puerto", i + 1 < argumentos.count, let p = UInt16(argumentos[i + 1]) {
                puerto = p
                i += 1
            } else if a == "--puerto-cifrado", i + 1 < argumentos.count, let p = UInt16(argumentos[i + 1]) {
                puertoCifrado = p
                i += 1
            } else if a == "--anfitrion-prueba", i + 1 < argumentos.count {
                anfitrionPrueba = argumentos[i + 1]
                i += 1
            } else if a == "--idioma", i + 1 < argumentos.count {
                idioma = Idioma.Eleccion(rawValue: argumentos[i + 1])
                i += 1
            } else if a == "--datos", i + 1 < argumentos.count {
                rutaDatos = argumentos[i + 1]
                i += 1
            }
            i += 1
        }
        if !prueba { simular = nil; anfitrionPrueba = nil }
        if let rutaDatos {
            datos = URL(fileURLWithPath: rutaDatos, isDirectory: true)
        } else {
            let soporte = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            datos = soporte.appendingPathComponent("Botonera", isDirectory: true)
        }
    }
}

/// Registro simple: a la consola y, en uso normal, a ~/Library/Logs/Botonera.log.
enum Registro {
    private static let cola = DispatchQueue(label: "botonera.registro")
    private static var archivo: FileHandle?
    private static let formato: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return f
    }()

    static func configurar(archivoEn url: URL) {
        cola.sync {
            let fm = FileManager.default
            try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            if !fm.fileExists(atPath: url.path) {
                fm.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600])
            }
            archivo = try? FileHandle(forWritingTo: url)
            archivo?.seekToEndOfFile()
        }
    }

    static func anotar(_ texto: String) {
        cola.async {
            let linea = Data("[\(formato.string(from: Date()))] \(texto)\n".utf8)
            FileHandle.standardError.write(linea)
            archivo?.write(linea)
        }
    }
}

// MARK: - Estado que ve el iPhone

struct BotonPanel: Codable, Equatable {
    var id: String
    var etiqueta: String
    var icono: String
    var color: String?
}

struct Pestana: Codable, Equatable {
    var t: String           // título
    var s: String           // sitio (solo el nombre del servidor)
}

struct InfoNavegador: Codable, Equatable {
    var actual: Int         // pestaña activa, desde 1 (0 si no hay ventana)
    var total: Int          // cuántas pestañas tiene la ventana
    var pestanas: [Pestana] // las primeras 80
}

struct InfoFinder: Codable, Equatable {
    var carpeta: String     // carpeta de la ventana al frente
    var seleccion: Int      // cuántos ítems hay seleccionados
    var nombre: String      // nombre del primero
    var clase: String       // tipo del primero, por ejemplo «Imagen JPEG»
    var tamano: Double?     // bytes, solo con un archivo
    var etiqueta: Int       // color del primero: 0 ninguno, 1…7 como en el Finder
}

struct InfoMusica: Codable, Equatable {
    var estado: String      // sonando | pausa | detenida
    var cancion: String
    var artista: String
    var album: String
    var duracion: Double?   // segundos
    var posicion: Double?   // segundos, en el momento `leido`
    var leido: Double       // milisegundos desde 1970
    var portada: String     // id de la canción si hay portada (se pide aparte)
}

struct AppFrente: Codable, Equatable {
    var id: String          // bundle id de la app al frente
    var nombre: String
    var juego: String       // bundle id del juego de botones, o "general"
    var botones: [BotonPanel]
    var titulo = ""         // título de la ventana al frente
    var permiso: String?    // si | no | preguntar: solo en apps con información propia
    var navegador: InfoNavegador?
    var finder: InfoFinder?
    var musica: InfoMusica?
}

struct EstadoSistema: Codable, Equatable {
    var volumen: Double?
    var silencio: Bool?
    var brillo: Double?
    var salidas: [SalidaAudio] = []     // dónde puede sonar el Mac (ver `Audio.salidas`)
}

/// Una salida de sonido: parlantes del Mac, audífonos, AirPods, AirPlay, una pantalla…
struct SalidaAudio: Codable, Equatable {
    var id: UInt32          // número del dispositivo en macOS (cambia al reconectarlo)
    var uid: String         // identificador estable del dispositivo
    var nombre: String
    var tipo: String        // mac | audifonos | bluetooth | airplay | pantalla | otra (elige el dibujo)
    var actual: Bool        // es por donde suena ahora
}

/// Un atajo de la carpeta «Escudero» de la app Atajos (ver `AtajosMac`).
struct AtajoPanel: Codable, Equatable {
    var id: String          // identificador del atajo (UUID)
    var nombre: String
    var corriendo = false   // se está ejecutando en el Mac
    var fallo = false       // la última vez no funcionó (se ve unos segundos)
}

struct EstadoAtajos: Codable, Equatable {
    var leido = false       // false hasta la primera lectura buena
    var carpeta = false     // existe la carpeta «Escudero» en la app Atajos
    var lista: [AtajoPanel] = []
    var total = 0           // sin carpeta: cuántos atajos hay en el Mac (para el texto de ayuda)
}

struct SesionPanel: Codable, Equatable {
    var nombre: String
    var proyecto: String
    var estado: String      // trabajando | libre | te_necesita
    var desde: Double       // milisegundos desde 1970
    var id: String          // local_… para abrirla en la app de Claude ("" si no se puede)
    var actividad: String   // qué hace ahora («Editando Mando.swift»), solo si trabaja o te espera
    var tipo: String        // esa actividad en una palabra fija (ver `Actividad`): elige la animación de Clawd
    var reciente: Bool      // trabaja, te espera o se usó en las últimas 12 horas
    var clave = ""          // id de su conversación (UUID): el panel la elige para leerla
}

struct EstadoClaude: Codable, Equatable {
    var estado: String      // wk (trabajando) | as (te necesita) | ha (listo) | sl (durmiendo)
    var sesiones: [SesionPanel]     // hasta 30: las recientes por importancia y después las viejas
    var total: Int                  // todas las sesiones abiertas
    var cuentas: [String: Int]      // cuántas recientes hay en cada estado
    var viejas: Int                 // cuántas llevan más de 12 horas sin uso
    var conversacion: ConversacionClaude? = nil     // solo mientras alguien mira la pestaña Claude
    var limite: LimiteClaude? = nil                 // «Llegaste al límite» del plan, mientras dura
}

/// Un mensaje de la conversación que muestra la pestaña Claude. Solo lo que escribiste y lo que
/// contestó Claude; de las herramientas, nada más que cuántos pasos dio (nunca lo que leyó o ejecutó).
struct MensajeClaude: Codable, Equatable {
    var de: String          // tu | claude | pasos | pregunta
    var texto: String
}

struct ConversacionClaude: Codable, Equatable {
    var sesion: String      // `clave` de la sesión
    var mensajes: [MensajeClaude]
    var antes: Bool         // hay mensajes más antiguos que no se mandan
}

/// Se llegó al límite del plan de Claude: Claude Code lo anota en la conversación cuando pasa.
struct LimiteClaude: Codable, Equatable {
    var tipo: String        // cinco (5 horas) | semana | otro
    var vuelve: Double      // cuándo se renueva (ms desde 1970)
}

struct EstadoMac: Codable, Equatable {
    var nombre: String
    /// El idioma de Escudero («es» o «en»). Al cambiarlo, el iPhone recibe la marca nueva del panel y se recarga.
    var idioma = Idioma.actual.rawValue
    var accesibilidad: Bool
    /// Lo estás usando: sin bloquear, con la pantalla encendida y sin el protector de pantalla
    /// (ver `MacEnUso`). Mientras tanto el panel mantiene encendida la pantalla del iPhone.
    var enUso = true
    /// La pantalla del Mac está bloqueada: el panel ofrece «Desbloquear el Mac» (con Face ID).
    var bloqueado = false
    /// Desbloquear con Face ID: "" apagado (sin contraseña guardada), "listo", o "revisar" (en el
    /// Mac falta algo: el permiso, volver a guardar la contraseña o salir de la pausa).
    var desbloqueo = ""
    /// El Mac espera que un iPhone cree su llave (se abre en las opciones del Mac, 5 minutos).
    var altaFaceID = false
    /// Las llaves que el Mac acepta (identificadores, base64url): así el panel sabe si la suya sigue.
    var llaves: [String] = []
}

/// Cómo anda el Mac (pestaña Mac). Se mide solo mientras alguien mira esa pestaña.
struct MedidasMac: Codable, Equatable {
    var leido = false
    var bateria: Int?           // %; nil si el Mac no tiene batería
    var cargando = false
    var enchufado = false
    var minutos: Int?           // para vaciarse (o para llenarse si carga), si macOS ya lo calculó
    var cpu: Int?               // % de uso del procesador (nil en la primera medida)
    var memoria = 0             // % usado
    var memoriaUsada = 0.0      // GB
    var memoriaTotal = 0.0      // GB
    var presion = "normal"      // normal | alta | critica
    var bajada: Double?         // bytes por segundo (Wi-Fi y cable); nil en la primera medida
    var subida: Double?
    var discoLibre = 0.0        // GB
    var discoTotal = 0.0
    var temperatura = "normal"  // normal | tibio | alto | critico
    var encendido = 0           // minutos desde que se encendió
}

/// Una app abierta, tal como sale en la pestaña Dock (ver `DockMac`).
struct AppDock: Codable, Equatable {
    var id: String          // bundle id ("" si la app no tiene)
    var nombre: String
    var pid: Int32
    var frente: Bool        // es la que está al frente
    var oculta: Bool        // oculta con ⌘H: el panel la muestra más tenue
    var aviso = ""          // lo que la app muestra sobre su ícono del Dock («3», «•»); "" si nada
}

struct EstadoPanel: Codable, Equatable {
    var app = AppFrente(id: "", nombre: "", juego: "general", botones: [])
    var dock: [AppDock] = []        // las apps abiertas, en el orden del Dock
    var atajos = EstadoAtajos()     // la carpeta «Escudero» de la app Atajos
    var sistema = EstadoSistema()
    var claude = EstadoClaude(estado: "sl", sesiones: [], total: 0, cuentas: [:], viejas: 0)
    var mac = EstadoMac(nombre: "Mac", accesibilidad: false)
    var medidas = MedidasMac()
}

/// Guarda el estado. Cada cambio sube la versión y despierta a los pedidos del
/// iPhone que esperan novedades (así el panel se actualiza al instante).
final class Almacen {
    let instancia = String(UInt32.random(in: 100_000...999_999))
    private let condicion = NSCondition()
    private var version = 1
    private var actual = EstadoPanel()
    private var visto = Date.distantPast
    private var pestana = ""
    private var sesion = ""

    /// El iPhone pidió el estado: hay alguien mirando el panel (y, si lo dice, en qué pestaña y
    /// qué sesión de Claude eligió para leer).
    func marcarVisto(pestana p: String? = nil, sesion s: String? = nil) {
        condicion.lock()
        visto = Date()
        if let p, p.count <= 8, p.allSatisfy({ $0.isASCII && $0.isLetter }) { pestana = p }
        if let s, s.isEmpty || SesionesClaude.claveValida(s) { sesion = s }
        condicion.unlock()
    }

    /// La sesión de Claude que eligieron en el panel ("" si ninguna: se muestra la primera).
    var sesionElegida: String {
        condicion.lock()
        defer { condicion.unlock() }
        return sesion
    }

    /// Si nadie mira el panel no se leen las apps (ni pestañas ni canciones).
    var alguienMira: Bool {
        condicion.lock()
        defer { condicion.unlock() }
        return Date().timeIntervalSince(visto) < 40
    }

    /// Alguien mira esa pestaña del panel ahora («at» es Atajos).
    func mira(_ p: String) -> Bool {
        condicion.lock()
        defer { condicion.unlock() }
        return pestana == p && Date().timeIntervalSince(visto) < 40
    }

    func modificar(_ cambio: (inout EstadoPanel) -> Void) {
        condicion.lock()
        var nuevo = actual
        cambio(&nuevo)
        if nuevo != actual {
            actual = nuevo
            version += 1
            condicion.broadcast()
        }
        condicion.unlock()
    }

    func leer() -> (Int, EstadoPanel) {
        condicion.lock()
        defer { condicion.unlock() }
        return (version, actual)
    }

    func esperarCambio(desde v: Int, segundos: TimeInterval) -> (Int, EstadoPanel) {
        let limite = Date().addingTimeInterval(segundos)
        condicion.lock()
        defer { condicion.unlock() }
        while version <= v {
            if !condicion.wait(until: limite) { break }
        }
        return (version, actual)
    }
}
