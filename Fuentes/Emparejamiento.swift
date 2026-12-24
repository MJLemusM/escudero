import CryptoKit
import Foundation

/// Emparejamiento del iPhone: un código de 6 cifras que se muestra en el Mac y sirve una vez.
/// Solo se acepta mientras la ventana «Emparejar un iPhone» está abierta en el Mac (con su QR).
/// El iPhone recibe una llave al azar; el Mac guarda solo su huella (SHA-256).
///
/// Conexión cifrada: cuando un iPhone se empareja por https, el Mac olvida las llaves que se
/// entregaron sin cifrar y desde ahí el panel sin cifrar ya no acepta ninguna (`soloCifrado`).
/// «Olvidar los iPhones emparejados» vuelve todo a como era al principio.
final class Emparejamiento {
    struct Dispositivo: Codable {
        var huella: String
        var nombre: String
        var desde: Date
        var cifrado: Bool?      // se emparejó por la conexión cifrada (https)
    }

    private struct Archivo: Codable {
        var dispositivos: [Dispositivo]
    }

    enum Resultado {
        case llave(String, olvidados: Int)      // olvidados: llaves sin cifrar que se borraron
        case error(String, codigoMalo: Bool = false)     // `codigoMalo`: escribieron otro código (o el QR ya no sirve)
    }

    /// Cuánto dura un código (y la ventana): alcanza para instalar el certificado en un iPhone nuevo.
    static let vigencia: TimeInterval = 900

    private let bloqueo = NSLock()
    private let archivo: URL
    private var dispositivos: [Dispositivo] = []
    private var codigoActual = ""
    private var codigoCreado = Date.distantPast
    private var fallos = 0
    private var ultimoIntento = Date.distantPast
    private var pausaHasta = Date.distantPast
    private var abierto = false
    var esperando: Bool { bloqueo.lock(); defer { bloqueo.unlock() }; return abierto }
    /// Se llama en el hilo principal cuando cambia algo (código, lista, emparejado).
    var alCambiar: ((_ recienEmparejado: Bool) -> Void)?

    init(dirDatos: URL) {
        archivo = dirDatos.appendingPathComponent("dispositivos.json")
        let lector = JSONDecoder()
        lector.dateDecodingStrategy = .iso8601
        if let d = try? Data(contentsOf: archivo), let a = try? lector.decode(Archivo.self, from: d) {
            dispositivos = a.dispositivos
        }
        generar()
    }

    var cantidad: Int {
        bloqueo.lock(); defer { bloqueo.unlock() }
        return dispositivos.count
    }

    /// Algún iPhone ya se emparejó por la conexión cifrada: el panel sin cifrar queda apagado.
    var soloCifrado: Bool {
        bloqueo.lock(); defer { bloqueo.unlock() }
        return dispositivos.contains { $0.cifrado == true }
    }

    var codigo: String {
        bloqueo.lock(); defer { bloqueo.unlock() }
        if Date().timeIntervalSince(codigoCreado) > Emparejamiento.vigencia { generar() }
        return codigoActual
    }

    func abrir() {
        bloqueo.lock(); abierto = true; generar(); bloqueo.unlock()
        avisar(false)
    }

    func cerrar() {
        bloqueo.lock(); abierto = false; bloqueo.unlock()
    }

    func nuevoCodigo() {
        bloqueo.lock(); generar(); bloqueo.unlock()
        avisar(false)
    }

    func intentar(codigo: String, nombre: String, cifrada: Bool) -> Resultado {
        bloqueo.lock()
        let ahora = Date()
        if !abierto {
            bloqueo.unlock()
            return .error(T("En el Mac, abre Escudero (desde Spotlight) y toca «Emparejar un iPhone…».",
                            "On the Mac, open Escudero (from Spotlight) and click “Pair an iPhone…”."))
        }
        if ahora < pausaHasta || ahora.timeIntervalSince(ultimoIntento) < 1 {
            bloqueo.unlock()
            return .error(T("Espera unos segundos y vuelve a intentarlo.", "Wait a few seconds and try again."))
        }
        ultimoIntento = ahora
        if ahora.timeIntervalSince(codigoCreado) > Emparejamiento.vigencia { generar() }
        let cifras = codigo.filter(\.isNumber)
        guard cifras.count == 6, cifras == codigoActual else {
            fallos += 1
            let agotado = fallos >= 5
            if agotado {
                generar()
                pausaHasta = ahora.addingTimeInterval(30)
            }
            bloqueo.unlock()
            if agotado { avisar(false) }
            if agotado {
                return .error(T("Demasiados intentos: el Mac muestra un código nuevo. Espera 30 segundos.",
                                "Too many attempts: the Mac is showing a new code. Wait 30 seconds."))
            }
            return .error(T("Ese código no es. Revisa el que muestra el Mac.",
                            "That’s not the code. Check the one the Mac is showing."), codigoMalo: true)
        }
        let llave = Emparejamiento.alAzar()
        var olvidados = 0
        if cifrada {
            // Las llaves que viajaron sin cifrar dejan de servir.
            let antes = dispositivos.count
            dispositivos.removeAll { $0.cifrado != true }
            olvidados = antes - dispositivos.count
        }
        dispositivos.append(Dispositivo(huella: Emparejamiento.huella(llave), nombre: String(nombre.prefix(40)),
                                        desde: ahora, cifrado: cifrada ? true : nil))
        generar()
        abierto = false
        guardar()
        bloqueo.unlock()
        avisar(true)
        return .llave(llave, olvidados: olvidados)
    }

    func valida(_ llave: String?) -> Bool {
        dispositivo(llave) != nil
    }

    /// El iPhone emparejado con esta llave (nil si ninguno).
    func dispositivo(_ llave: String?) -> Dispositivo? {
        guard let llave, llave.count == 64 else { return nil }
        let h = Emparejamiento.huella(llave)
        bloqueo.lock(); defer { bloqueo.unlock() }
        return dispositivos.first { $0.huella == h }
    }

    func olvidarTodos() {
        bloqueo.lock()
        dispositivos = []
        guardar()
        generar()
        bloqueo.unlock()
        avisar(false)
    }

    // Lo que sigue se llama con el bloqueo tomado.

    private func generar() {
        codigoActual = String(format: "%06d", Int.random(in: 0...999_999))
        codigoCreado = Date()
        fallos = 0
    }

    private func guardar() {
        let fm = FileManager.default
        try? fm.createDirectory(at: archivo.deletingLastPathComponent(), withIntermediateDirectories: true,
                                attributes: [.posixPermissions: 0o700])
        let escritor = JSONEncoder()
        escritor.dateEncodingStrategy = .iso8601
        escritor.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let d = try? escritor.encode(Archivo(dispositivos: dispositivos)) {
            try? d.write(to: archivo, options: .atomic)
            try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: archivo.path)
        }
    }

    private func avisar(_ emparejado: Bool) {
        DispatchQueue.main.async { self.alCambiar?(emparejado) }
    }

    static func alAzar() -> String {
        var generador = SystemRandomNumberGenerator()
        return (0..<32).map { _ in String(format: "%02x", UInt8.random(in: 0...255, using: &generador)) }.joined()
    }

    static func huella(_ texto: String) -> String {
        SHA256.hash(data: Data(texto.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}
