import Foundation

/// Atajos de macOS en el iPhone: solo los de la carpeta «Escudero» de la app Atajos, que el usuario
/// arma en el Mac. Se leen y se corren con la herramienta `shortcuts` de macOS (sin terminal ni
/// texto del iPhone: el iPhone solo elige uno de esa lista, por su identificador).
enum AtajosMac {
    static let carpeta = "Escudero"
    static let herramienta = URL(fileURLWithPath: "/usr/bin/shortcuts")
    static let maximo = 60

    /// Lee la carpeta. Fuera del hilo principal: llama tres veces a `shortcuts` (unos 30 ms cada vez).
    /// nil si no se pudo leer. Ojo: `shortcuts list --folder-name` con una carpeta que no existe
    /// devuelve TODOS los atajos, por eso primero se busca la carpeta y al final se confirma que sigue.
    static func leer() -> EstadoAtajos? {
        guard let carpetas = correr(["list", "--folders", "--show-identifiers"]).map(separar) else { return nil }
        guard let id = carpetaBotonera(carpetas) else {
            // Sin carpeta: se cuentan todos, solo para el texto de ayuda del panel.
            guard let todos = correr(["list"]) else { return nil }
            return EstadoAtajos(leido: true, carpeta: false, lista: [], total: todos.split(separator: "\n").count)
        }
        guard let lista = correr(["list", "--folder-name", id, "--show-identifiers"]).map(separar),
              let despues = correr(["list", "--folders", "--show-identifiers"]).map(separar),
              carpetaBotonera(despues) == id else { return nil }
        var vistos = Set<String>()
        let atajos = lista.filter { vistos.insert($0.id).inserted }.prefix(maximo)
            .map { AtajoPanel(id: $0.id, nombre: $0.nombre) }
        return EstadoAtajos(leido: true, carpeta: true, lista: Array(atajos), total: atajos.count)
    }

    /// El identificador de la carpeta «Escudero» (sin importar mayúsculas ni tildes).
    static func carpetaBotonera(_ carpetas: [(nombre: String, id: String)]) -> String? {
        carpetas.first {
            $0.nombre.trimmingCharacters(in: .whitespaces)
                .compare(carpeta, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
        }?.id
    }

    /// Cada línea de `shortcuts list --show-identifiers` es «Nombre (identificador)».
    static func separar(_ texto: String) -> [(nombre: String, id: String)] {
        texto.split(separator: "\n").compactMap { linea in
            let l = String(linea)
            guard l.hasSuffix(")"), let abre = l.range(of: " (", options: .backwards) else { return nil }
            let id = String(l[abre.upperBound..<l.index(before: l.endIndex)])
            let nombre = String(l[..<abre.lowerBound]).trimmingCharacters(in: .whitespaces)
            guard idValido(id), !nombre.isEmpty else { return nil }
            return (String(nombre.prefix(80)), id.uppercased())
        }
    }

    /// Los identificadores de Atajos son UUID.
    static func idValido(_ id: String) -> Bool {
        UUID(uuidString: id) != nil
    }

    /// Corre `shortcuts` con argumentos fijos y devuelve lo que escribe (o nil si falla o se demora).
    private static func correr(_ argumentos: [String], espera: TimeInterval = 8) -> String? {
        let p = Process()
        p.executableURL = herramienta
        p.arguments = argumentos
        let salida = Pipe()
        p.standardOutput = salida
        p.standardError = FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice
        do { try p.run() } catch { return nil }
        // Si se demora, se detiene: así la lectura de abajo termina igual.
        let vencido = DispatchWorkItem { if p.isRunning { p.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + espera, execute: vencido)
        let datos = salida.fileHandleForReading.readDataToEndOfFile()     // hasta que termina
        p.waitUntilExit()
        vencido.cancel()
        guard p.terminationReason == .exit, p.terminationStatus == 0 else { return nil }
        return String(data: datos, encoding: .utf8)
    }
}

/// Junta lo que un proceso escribe en un tubo, sin trabarlo, y lo entrega cuando el tubo se cierra.
final class LectorTubo {
    private let bloqueo = NSLock()
    private var datos = Data()
    private let fin = DispatchSemaphore(value: 0)

    init(_ tubo: Pipe, maximo: Int = 8192) {
        DispatchQueue.global(qos: .utility).async { [self] in
            let mano = tubo.fileHandleForReading
            while true {
                let trozo = mano.availableData       // vacío = se cerró
                if trozo.isEmpty { break }
                bloqueo.lock()
                if datos.count < maximo { datos.append(trozo.prefix(maximo - datos.count)) }
                bloqueo.unlock()
            }
            fin.signal()
        }
    }

    /// Lo leído hasta que se cerró el tubo (o hasta el plazo, si algo lo dejó abierto).
    func texto(esperando segundos: TimeInterval) -> String {
        _ = fin.wait(timeout: .now() + segundos)
        bloqueo.lock()
        defer { bloqueo.unlock() }
        return String(decoding: datos, as: UTF8.self)
    }
}

/// Corre los atajos que pide el iPhone, de a uno por atajo, y avisa cuando terminan.
final class CorredorAtajos {
    /// Lo que espera el pedido del iPhone para contestar «Listo» o el error.
    final class Ejecucion {
        let nombre: String
        private let fin = DispatchSemaphore(value: 0)
        private(set) var exito = false
        private(set) var error = ""

        init(nombre: String) { self.nombre = nombre }

        fileprivate func terminar(exito: Bool, error: String) {
            self.exito = exito
            self.error = error
            fin.signal()
        }

        /// true si terminó dentro del plazo (entonces `exito` y `error` ya valen).
        func esperar(_ segundos: TimeInterval) -> Bool {
            fin.wait(timeout: .now() + segundos) == .success
        }
    }

    private static let limite: TimeInterval = 300
    /// En el hilo principal: cuando empieza o termina un atajo (id, si sigue corriendo, si falló).
    var alCambiar: ((_ id: String, _ corriendo: Bool, _ fallo: Bool) -> Void)?
    private var procesos: [String: Process] = [:]   // los que corren ahora; solo en el hilo principal

    func estaCorriendo(_ id: String) -> Bool { procesos[id] != nil }

    /// En el hilo principal. nil si no se pudo empezar.
    func correr(id: String, nombre: String) -> Ejecucion? {
        guard AtajosMac.idValido(id), procesos[id] == nil else { return nil }
        let p = Process()
        p.executableURL = AtajosMac.herramienta
        p.arguments = ["run", id]
        let errores = Pipe()
        p.standardOutput = FileHandle.nullDevice
        p.standardError = errores
        p.standardInput = FileHandle.nullDevice
        let lector = LectorTubo(errores)
        let ejecucion = Ejecucion(nombre: nombre)
        let demora = DispatchWorkItem { [weak p] in
            guard let p, p.isRunning else { return }
            Registro.anotar("Atajo «\(nombre)»: llevaba \(Int(CorredorAtajos.limite / 60)) minutos y lo detuve.")
            p.terminate()
        }
        p.terminationHandler = { [weak self] proceso in
            demora.cancel()
            let exito = proceso.terminationStatus == 0 && proceso.terminationReason == .exit
            let error = exito ? "" : CorredorAtajos.primeraLinea(lector.texto(esperando: 2))
            if !exito { Registro.anotar("Atajo «\(nombre)» no funcionó: \(error.isEmpty ? "sin detalle" : error)") }
            ejecucion.terminar(exito: exito, error: error)
            DispatchQueue.main.async {
                self?.procesos[id] = nil
                self?.alCambiar?(id, false, !exito)
            }
        }
        do { try p.run() } catch {
            Registro.anotar("No pude correr el atajo «\(nombre)»: \(error.localizedDescription)")
            return nil
        }
        procesos[id] = p
        alCambiar?(id, true, false)
        DispatchQueue.global().asyncAfter(deadline: .now() + CorredorAtajos.limite, execute: demora)
        return ejecucion
    }

    /// La primera línea del error de `shortcuts`, sin el «Error:» del comienzo.
    static func primeraLinea(_ texto: String) -> String {
        var l = texto.split(separator: "\n").first.map(String.init)?.trimmingCharacters(in: .whitespaces) ?? ""
        if l.lowercased().hasPrefix("error:") { l = String(l.dropFirst(6)).trimmingCharacters(in: .whitespaces) }
        return String(l.prefix(140))
    }
}
