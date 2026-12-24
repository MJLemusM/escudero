import Foundation

/// El idioma de lo que se ve: la hojita, las ventanas, el panel del iPhone y lo que el Mac le contesta.
/// Cada texto va con sus dos versiones en el mismo lugar: `T("Cerrar", "Close")`.
/// El registro (`Registro.anotar`) va siempre en español, y los valores que compara el código
/// («trabajando», «sonando», «si», los id de los botones…) no son textos: no se traducen.
enum Idioma: String {
    case es, en

    /// Lo que se elige en la hojita o en la ventana de opciones.
    enum Eleccion: String, CaseIterable {
        case automatico     // el idioma del Mac: español si es español; si no, inglés
        case es, en

        /// Los idiomas se nombran en su propio idioma, para encontrarlos aunque no entiendas el otro.
        var nombre: String {
            switch self {
            case .automatico:
                return T("Automático", "Automatic") + " (\(Idioma.delMac() == .es ? "Español" : "English"))"
            case .es: return "Español"
            case .en: return "English"
            }
        }
    }

    // El idioma se lee desde varios hilos (el servidor, Claude, el principal).
    private static let candado = NSLock()
    private static var _eleccion = Eleccion.automatico
    private static var _actual = Idioma.delMac()
    private static var archivo: URL?

    static var actual: Idioma {
        candado.lock()
        defer { candado.unlock() }
        return _actual
    }

    static var eleccion: Eleccion {
        candado.lock()
        defer { candado.unlock() }
        return _eleccion
    }

    /// Al arrancar: lo que se eligió la última vez (idioma.txt, en la carpeta de datos) o, si no hay
    /// nada guardado, el del Mac. `forzado` es la opción `--idioma`: vale para esta vez y no se guarda.
    static func preparar(dirDatos: URL, forzado: Eleccion?) {
        let url = dirDatos.appendingPathComponent("idioma.txt")
        let guardado = (try? String(contentsOf: url, encoding: .utf8))
            .flatMap { Eleccion(rawValue: $0.trimmingCharacters(in: .whitespacesAndNewlines)) }
        poner(forzado ?? guardado ?? .automatico)
        candado.lock()
        archivo = url
        candado.unlock()
    }

    /// Cambia el idioma y lo guarda.
    static func elegir(_ e: Eleccion) {
        poner(e)
        candado.lock()
        let url = archivo
        candado.unlock()
        guard let url else { return }
        do {
            try Data((e.rawValue + "\n").utf8).write(to: url, options: .atomic)
        } catch {
            Registro.anotar("No pude guardar el idioma: \(error.localizedDescription)")
        }
    }

    private static func poner(_ e: Eleccion) {
        let idioma = Idioma(rawValue: e.rawValue) ?? delMac()
        candado.lock()
        _eleccion = e
        _actual = idioma
        candado.unlock()
    }

    /// El primero entre español e inglés en la lista de idiomas de macOS (también cuenta el que se
    /// elige solo para Escudero en Configuración del Sistema). Sin ninguno de los dos, inglés.
    static func delMac() -> Idioma {
        for codigo in Locale.preferredLanguages {
            if let i = Idioma(rawValue: String(codigo.prefix { $0 != "-" && $0 != "_" }).lowercased()) { return i }
        }
        return .en
    }

    /// Las páginas del iPhone traen los dos idiomas y muestran el de `<html lang>`: aquí se pone el del Mac.
    static func aplicar(aPagina html: Data) -> Data {
        guard actual == .en, let marca = html.range(of: Data("<html lang=\"es\">".utf8)) else { return html }
        var pagina = html
        pagina.replaceSubrange(marca, with: Data("<html lang=\"en\">".utf8))
        return pagina
    }
}

/// El texto en el idioma elegido: `T("Cerrar", "Close")`.
func T(_ es: @autoclosure () -> String, _ en: @autoclosure () -> String) -> String {
    Idioma.actual == .es ? es() : en()
}

/// Los textos que se repiten en varios archivos.
enum Textos {
    static var sinAccesibilidad: String {
        T("Falta el permiso de Accesibilidad en el Mac.", "Escudero needs the Accessibility permission on the Mac.")
    }
    static var botonNoExiste: String { T("Ese botón no existe.", "That button doesn’t exist.") }
    static var pedidoInvalido: String { T("Pedido inválido.", "Invalid request.") }
    static var faltaAprobarInicio: String {
        T("Falta aprobarla en Configuración del Sistema › General › Ítems de inicio.",
          "Approve it in System Settings › General › Login Items & Extensions.")
    }
    static var primeroActivar: String {
        T("Primero, en el Mac: abre Escudero desde Spotlight y toca «Activar…» en «Desbloquear el Mac».",
          "First, on the Mac: open Escudero from Spotlight and click “Turn On…” under “Unlock the Mac”.")
    }
}

/// «50 %» en español, «50%» en inglés.
func porciento(_ n: Int) -> String { T("\(n) %", "\(n)%") }
