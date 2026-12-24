import CryptoKit
import Foundation

/// Llaves de acceso (WebAuthn) para desbloquear el Mac con Face ID desde el iPhone.
///
/// Alta: en el Mac se abre la espera (opciones › Desbloquear el Mac › Activar…) y, mientras dura,
/// un iPhone emparejado por la conexión cifrada crea su llave con Face ID. El Mac guarda solo la
/// clave pública (P-256) y el nombre del iPhone; la llave privada nunca sale del iPhone (o de iCloud).
///
/// Desbloqueo: con el Mac bloqueado, el panel pide un desafío (de un solo uso, del mismo iPhone y
/// pedido después del bloqueo), el iPhone lo firma con Face ID y el Mac comprueba la firma. Recién
/// entonces `Desbloqueo` escribe la contraseña.
///
/// La llave vale solo para el nombre del Mac en la red («mi-mac.local», el RP ID): Safari
/// la usa solo en esa dirección y con la conexión cifrada.
final class LlavesFaceID {
    struct Llave: Codable {
        var id: String              // identificador de la credencial (base64url)
        var clave: String           // clave pública P-256 (x‖y, 64 bytes) en base64
        var nombre: String          // el iPhone que la creó
        var creada: Date
        var usada: Date?
        var firmas: UInt32          // contador de firmas (las llaves de iCloud lo dejan en 0)
    }

    private struct Archivo: Codable {
        var usuario: String         // identificador fijo de este Mac para las llaves (base64url)
        var llaves: [Llave]
    }

    enum Tipo { case alta, desbloqueo }

    private struct Reto {
        let tipo: Tipo
        let creado: Date
        let dispositivo: String     // huella de la llave de emparejamiento del iPhone que lo pidió
    }

    struct Falla: Error {
        let texto: String           // para el panel
        let detalle: String         // para el registro
        let estado: Int
    }

    /// Cuánto sirve un desafío, y cuánto espera el Mac a que un iPhone cree su llave.
    static let vigenciaReto: TimeInterval = 300
    static let vigenciaAlta: TimeInterval = 300
    private static let maxRetos = 16

    let rpId: String                // en minúsculas, como lo usa Safari
    let origen: String              // «https://mi-mac.local:8443»
    let nombreMac: String
    private let archivo: URL
    private let bloqueo = NSLock()
    private var usuario = ""
    private var llaves: [Llave] = []
    private var retos: [String: Reto] = [:]
    private var altaHasta = Date.distantPast
    private var fallos = 0
    private var pausaHasta = Date.distantPast
    /// Se llama en el hilo principal cuando cambia la lista o la espera del alta. Trae el nombre del
    /// iPhone que se acaba de registrar (nil en los demás cambios).
    var alCambiar: ((_ nuevo: String?) -> Void)?

    init(dirDatos: URL, anfitrion: String, origen: String, nombreMac: String) {
        archivo = dirDatos.appendingPathComponent("desbloqueo-llaves.json")
        rpId = anfitrion.lowercased()
        self.origen = origen.lowercased()
        self.nombreMac = nombreMac
        let lector = JSONDecoder()
        lector.dateDecodingStrategy = .iso8601
        if let d = try? Data(contentsOf: archivo), let a = try? lector.decode(Archivo.self, from: d) {
            usuario = a.usuario
            llaves = a.llaves
        }
    }

    var cantidad: Int {
        bloqueo.lock(); defer { bloqueo.unlock() }
        return llaves.count
    }

    /// Los identificadores de las llaves (base64url), para el panel.
    var ids: [String] {
        bloqueo.lock(); defer { bloqueo.unlock() }
        return llaves.map(\.id)
    }

    /// Los iPhones que tienen llave, sin repetir.
    var nombres: [String] {
        bloqueo.lock(); defer { bloqueo.unlock() }
        var vistos = Set<String>()
        return llaves.map(\.nombre).filter { vistos.insert($0).inserted }
    }

    var altaAbierta: Bool {
        bloqueo.lock(); defer { bloqueo.unlock() }
        return Date() < altaHasta
    }

    func abrirAlta() {
        bloqueo.lock()
        altaHasta = Date().addingTimeInterval(LlavesFaceID.vigenciaAlta)
        bloqueo.unlock()
        avisar(nil)
    }

    func cerrarAlta() {
        bloqueo.lock()
        altaHasta = .distantPast
        retos = retos.filter { $0.value.tipo != .alta }
        bloqueo.unlock()
        avisar(nil)
    }

    /// Olvida las llaves (al apagar el desbloqueo o al olvidar los iPhones emparejados). El
    /// identificador de este Mac se queda: así una llave nueva reemplaza a la vieja en el iPhone.
    func olvidarTodas() {
        bloqueo.lock()
        llaves = []
        retos = [:]
        altaHasta = .distantPast
        guardar()
        bloqueo.unlock()
        avisar(nil)
    }

    /// El Mac se bloqueó o se desbloqueó: los desafíos pedidos antes ya no sirven para desbloquear.
    func olvidarRetosDeDesbloqueo() {
        bloqueo.lock()
        retos = retos.filter { $0.value.tipo != .desbloqueo }
        bloqueo.unlock()
    }

    // MARK: Lo que pide el panel (hilos del servidor)

    /// Lo que el panel necesita para crear la llave (navigator.credentials.create).
    func opcionesAlta(dispositivo: String) -> Result<[String: Any], Falla> {
        bloqueo.lock()
        defer { bloqueo.unlock() }
        guard Date() < altaHasta else {
            return .failure(Falla(texto: Textos.primeroActivar,
                                  detalle: "pidió crear la llave sin la espera abierta en el Mac", estado: 409))
        }
        if usuario.isEmpty {
            usuario = LlavesFaceID.b64u(LlavesFaceID.alAzar(16))
            guardar()
        }
        let reto = nuevoReto(.alta, dispositivo)
        return .success(["ok": true, "reto": reto,
                         "rp": ["id": rpId, "name": "Escudero"],
                         "usuario": ["id": usuario, "nombre": nombreMac, "visible": "Escudero · \(nombreMac)"],
                         "excluir": llaves.map(\.id)])
    }

    /// Guarda la llave que creó el iPhone, después de revisar que venga de Safari, para este Mac,
    /// con el desafío que se le dio y con Face ID. Devuelve el nombre del iPhone.
    func registrar(_ o: [String: Any], dispositivo: String, nombre: String) -> Result<String, Falla> {
        guard let id = (o["id"] as? String).flatMap(LlavesFaceID.desB64u), !id.isEmpty, id.count <= 1023,
              let cliente = (o["cliente"] as? String).flatMap(LlavesFaceID.desB64u), cliente.count < 4096,
              let atestacion = (o["atestacion"] as? String).flatMap(LlavesFaceID.desB64u), atestacion.count < 8192 else {
            return .failure(Falla(texto: Textos.pedidoInvalido, detalle: "pedido inválido", estado: 400))
        }
        if let f = revisarCliente(cliente, tipo: "webauthn.create", reto: .alta, dispositivo: dispositivo) {
            return .failure(f)
        }
        let datos: DatosAutenticador
        let clave: P256.Signing.PublicKey
        do {
            var lector = LectorCBOR([UInt8](atestacion))
            guard case .bytes(let d)? = try lector.leer()[.texto("authData")] else { throw LectorCBOR.Falla.invalido }
            datos = try DatosAutenticador(d)
            guard let cose = datos.clave else { throw LectorCBOR.Falla.invalido }
            clave = try LlavesFaceID.claveP256(cose)
        } catch {
            return .failure(malo("la llave no se pudo leer (\(error))",
                                 texto: T("El iPhone mandó una llave que el Mac no entiende.",
                                          "The iPhone sent a key the Mac doesn’t understand.")))
        }
        guard datos.rpIdHash == Data(SHA256.hash(data: Data(rpId.utf8))) else {
            return .failure(malo("la llave es para otro nombre (RP ID)"))
        }
        guard datos.presencia, datos.verificado else {
            return .failure(malo("sin Face ID (UV)", texto: T("La llave se creó sin Face ID: vuelve a intentarlo.",
                                                               "The key was created without Face ID: try again.")))
        }
        guard datos.credencial == id else { return .failure(malo("el identificador no coincide")) }
        let idTexto = LlavesFaceID.b64u(id)
        let nombre = String(nombre.prefix(40))
        bloqueo.lock()
        guard Date() < altaHasta else {
            bloqueo.unlock()
            return .failure(Falla(texto: T("En el Mac se cerró la espera: vuelve a tocar «Activar…» allí.",
                                           "The Mac stopped waiting: click “Turn On…” there again."),
                                  detalle: "la espera del Mac se cerró antes de terminar", estado: 409))
        }
        llaves.removeAll { $0.id == idTexto }
        llaves.append(Llave(id: idTexto, clave: clave.rawRepresentation.base64EncodedString(), nombre: nombre,
                            creada: Date(), usada: nil, firmas: datos.firmas))
        altaHasta = .distantPast
        retos = retos.filter { $0.value.tipo != .alta }
        guardar()
        bloqueo.unlock()
        avisar(nombre)
        return .success(nombre)
    }

    /// Un desafío para desbloquear, con las llaves que sirven (navigator.credentials.get).
    func reto(dispositivo: String) -> [String: Any] {
        bloqueo.lock()
        defer { bloqueo.unlock() }
        return ["ok": true, "reto": nuevoReto(.desbloqueo, dispositivo), "rpId": rpId, "llaves": llaves.map(\.id)]
    }

    /// Comprueba la firma de Face ID para desbloquear. Devuelve el nombre del iPhone de la llave.
    func verificar(_ o: [String: Any], dispositivo: String) -> Result<String, Falla> {
        guard let id = (o["id"] as? String).flatMap(LlavesFaceID.desB64u), !id.isEmpty, id.count <= 1023,
              let cliente = (o["cliente"] as? String).flatMap(LlavesFaceID.desB64u), cliente.count < 4096,
              let autenticador = (o["autenticador"] as? String).flatMap(LlavesFaceID.desB64u), autenticador.count < 4096,
              let firma = (o["firma"] as? String).flatMap(LlavesFaceID.desB64u), firma.count < 256 else {
            return .failure(Falla(texto: Textos.pedidoInvalido, detalle: "pedido inválido", estado: 400))
        }
        bloqueo.lock()
        let pausa = Date() < pausaHasta
        let idTexto = LlavesFaceID.b64u(id)
        let llave = llaves.first { $0.id == idTexto }
        bloqueo.unlock()
        if pausa {
            return .failure(Falla(texto: T("Demasiados intentos que no sirvieron: espera un minuto.",
                                           "Too many failed attempts: wait a minute."),
                                  detalle: "en pausa por intentos fallidos", estado: 429))
        }
        // El desafío se gasta antes de mirar la firma: así no sirve dos veces, salga bien o mal.
        if let f = revisarCliente(cliente, tipo: "webauthn.get", reto: .desbloqueo, dispositivo: dispositivo) {
            return .failure(contar(f))
        }
        guard let llave else {
            return .failure(contar(malo("llave desconocida",
                                        texto: T("El Mac no conoce la llave de este iPhone: créala en los ajustes del panel.",
                                                 "The Mac doesn’t know this iPhone’s key: create it in the panel’s settings."))))
        }
        let datos: DatosAutenticador
        do { datos = try DatosAutenticador(autenticador) } catch {
            return .failure(contar(malo("datos del autenticador ilegibles")))
        }
        guard datos.rpIdHash == Data(SHA256.hash(data: Data(rpId.utf8))) else {
            return .failure(contar(malo("la firma es para otro nombre (RP ID)")))
        }
        guard datos.presencia, datos.verificado else {
            return .failure(contar(malo("sin Face ID (UV)", texto: T("El iPhone no confirmó con Face ID.", "The iPhone didn’t confirm with Face ID."))))
        }
        guard let crudo = Data(base64Encoded: llave.clave),
              let clave = try? P256.Signing.PublicKey(rawRepresentation: crudo),
              let ecdsa = try? P256.Signing.ECDSASignature(derRepresentation: firma),
              clave.isValidSignature(ecdsa, for: autenticador + Data(SHA256.hash(data: cliente))) else {
            return .failure(contar(malo("la firma no es válida")))
        }
        // Las llaves que cuentan sus firmas tienen que avanzar (si no, podría ser una copia).
        if datos.firmas != 0 || llave.firmas != 0, datos.firmas <= llave.firmas {
            return .failure(contar(malo("el contador de firmas no avanzó (\(datos.firmas) ≤ \(llave.firmas))")))
        }
        bloqueo.lock()
        if let i = llaves.firstIndex(where: { $0.id == idTexto }) {
            llaves[i].usada = Date()
            llaves[i].firmas = datos.firmas
            guardar()
        }
        fallos = 0
        bloqueo.unlock()
        return .success(llave.nombre)
    }

    // MARK: Revisiones

    /// Revisa lo que firmó Safari: el tipo, que la página sea la de Escudero en este Mac y que el
    /// desafío sea uno que se dio a este mismo iPhone (lo gasta). nil si todo está bien.
    private func revisarCliente(_ cliente: Data, tipo: String, reto: Tipo, dispositivo: String) -> Falla? {
        guard let cd = (try? JSONSerialization.jsonObject(with: cliente)) as? [String: Any] else {
            return malo("datos del cliente ilegibles")
        }
        // El desafío se gasta antes de revisar lo demás: salga bien o mal, no sirve otra vez.
        var guardado: Reto?
        if let r = cd["challenge"] as? String {
            bloqueo.lock()
            guardado = retos.removeValue(forKey: r)
            bloqueo.unlock()
        }
        guard cd["type"] as? String == tipo else { return malo("tipo «\(cd["type"] ?? "?")»") }
        guard let origen = cd["origin"] as? String, origen.lowercased() == self.origen else {
            return malo("página «\(cd["origin"] ?? "?")» (se esperaba \(self.origen))",
                        texto: T("Abre Escudero desde su ícono (la dirección cifrada del Mac) y vuelve a intentarlo.",
                                 "Open Escudero from its icon (the Mac’s encrypted address) and try again."))
        }
        if (cd["crossOrigin"] as? Bool) == true { return malo("pedido desde otra página (crossOrigin)") }
        guard let guardado, guardado.tipo == reto, guardado.dispositivo == dispositivo,
              Date().timeIntervalSince(guardado.creado) < LlavesFaceID.vigenciaReto else {
            return malo("desafío vencido, gastado o de otro iPhone", texto: T("El pedido venció: vuelve a intentarlo.", "The request expired: try again."))
        }
        return nil
    }

    private func malo(_ detalle: String, texto: String? = nil) -> Falla {
        Falla(texto: texto ?? T("El Mac no aceptó la firma de Face ID.", "The Mac didn’t accept the Face ID signature."),
              detalle: detalle, estado: 403)
    }

    /// Cinco fallas seguidas al desbloquear: un minuto de pausa.
    private func contar(_ f: Falla) -> Falla {
        bloqueo.lock()
        fallos += 1
        if fallos >= 5 {
            fallos = 0
            pausaHasta = Date().addingTimeInterval(60)
        }
        bloqueo.unlock()
        return f
    }

    // Lo que sigue se llama con el bloqueo tomado.

    /// Un desafío nuevo: 32 bytes al azar. Cada iPhone tiene a lo más dos vigentes de cada tipo.
    private func nuevoReto(_ tipo: Tipo, _ dispositivo: String) -> String {
        let ahora = Date()
        retos = retos.filter { ahora.timeIntervalSince($0.value.creado) < LlavesFaceID.vigenciaReto }
        let mios = retos.filter { $0.value.tipo == tipo && $0.value.dispositivo == dispositivo }
            .sorted { $0.value.creado < $1.value.creado }
        for (k, _) in mios.dropLast() { retos.removeValue(forKey: k) }
        while retos.count >= LlavesFaceID.maxRetos,
              let viejo = retos.min(by: { $0.value.creado < $1.value.creado })?.key {
            retos.removeValue(forKey: viejo)
        }
        let r = LlavesFaceID.b64u(LlavesFaceID.alAzar(32))
        retos[r] = Reto(tipo: tipo, creado: ahora, dispositivo: dispositivo)
        return r
    }

    private func guardar() {
        let fm = FileManager.default
        try? fm.createDirectory(at: archivo.deletingLastPathComponent(), withIntermediateDirectories: true,
                                attributes: [.posixPermissions: 0o700])
        let escritor = JSONEncoder()
        escritor.dateEncodingStrategy = .iso8601
        escritor.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let d = try? escritor.encode(Archivo(usuario: usuario, llaves: llaves)) {
            try? d.write(to: archivo, options: .atomic)
            try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: archivo.path)
        }
    }

    private func avisar(_ nuevo: String?) {
        DispatchQueue.main.async { self.alCambiar?(nuevo) }
    }

    // MARK: Utilidades

    /// La clave pública de la llave (COSE): solo P-256 con ES256, que es la que usan iPhone y iCloud.
    static func claveP256(_ cose: CBOR) throws -> P256.Signing.PublicKey {
        guard cose[.entero(1)] == .entero(2), cose[.entero(3)] == .entero(-7), cose[.entero(-1)] == .entero(1),
              case .bytes(let x)? = cose[.entero(-2)], case .bytes(let y)? = cose[.entero(-3)],
              x.count == 32, y.count == 32 else { throw LectorCBOR.Falla.invalido }
        return try P256.Signing.PublicKey(rawRepresentation: x + y)
    }

    static func alAzar(_ n: Int) -> Data {
        var generador = SystemRandomNumberGenerator()
        return Data((0..<n).map { _ in UInt8.random(in: 0...255, using: &generador) })
    }

    static func b64u(_ d: Data) -> String {
        d.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    static func desB64u(_ s: String) -> Data? {
        guard s.utf8.allSatisfy({ ($0 >= 48 && $0 <= 57) || ($0 >= 65 && $0 <= 90) || ($0 >= 97 && $0 <= 122)
                                    || $0 == 45 || $0 == 95 }) else { return nil }
        var t = s.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while t.count % 4 != 0 { t += "=" }
        return Data(base64Encoded: t)
    }
}

/// Los datos que firma el autenticador (el iPhone): para quién es, qué confirmó y, al crear la
/// llave, su identificador y su clave pública.
struct DatosAutenticador {
    let rpIdHash: Data
    let banderas: UInt8
    let firmas: UInt32
    private(set) var credencial: Data?
    private(set) var clave: CBOR?

    var presencia: Bool { banderas & 0x01 != 0 }    // UP: tocaron el iPhone
    var verificado: Bool { banderas & 0x04 != 0 }   // UV: Face ID, Touch ID o el código del iPhone

    init(_ datos: Data) throws {
        let b = [UInt8](datos)
        guard b.count >= 37 else { throw LectorCBOR.Falla.corto }
        rpIdHash = Data(b[0..<32])
        banderas = b[32]
        firmas = UInt32(b[33]) << 24 | UInt32(b[34]) << 16 | UInt32(b[35]) << 8 | UInt32(b[36])
        guard banderas & 0x40 != 0 else { return }      // AT: trae la llave (solo al crearla)
        guard b.count >= 55 else { throw LectorCBOR.Falla.corto }
        let largo = Int(b[53]) << 8 | Int(b[54])        // después del AAGUID (16 bytes)
        guard largo > 0, largo <= 1023, b.count >= 55 + largo else { throw LectorCBOR.Falla.corto }
        credencial = Data(b[55..<(55 + largo)])
        var lector = LectorCBOR(Array(b[(55 + largo)...]))
        clave = try lector.leer()
    }
}

/// Lo justo de CBOR (RFC 8949) para leer lo que manda WebAuthn: enteros, bytes, textos, listas,
/// mapas y valores simples, con largos definidos.
indirect enum CBOR: Equatable {
    case entero(Int64)
    case bytes(Data)
    case texto(String)
    case lista([CBOR])
    case mapa([Par])
    case simple(UInt8)

    struct Par: Equatable {
        let clave: CBOR
        let valor: CBOR
    }

    subscript(_ clave: CBOR) -> CBOR? {
        guard case .mapa(let pares) = self else { return nil }
        return pares.first { $0.clave == clave }?.valor
    }
}

struct LectorCBOR {
    enum Falla: Error { case corto, invalido, profundo }

    private let b: [UInt8]
    private(set) var pos = 0

    init(_ bytes: [UInt8]) {
        b = bytes
    }

    mutating func leer(_ profundidad: Int = 0) throws -> CBOR {
        guard profundidad < 8 else { throw Falla.profundo }
        let inicial = try byte()
        let menor = inicial & 0x1f
        switch inicial >> 5 {
        case 0:
            let v = try largo(menor)
            guard v <= UInt64(Int64.max) else { throw Falla.invalido }
            return .entero(Int64(v))
        case 1:
            let v = try largo(menor)
            guard v < UInt64(Int64.max) else { throw Falla.invalido }
            return .entero(-1 - Int64(v))
        case 2:
            return .bytes(Data(try tomar(try largo(menor))))
        case 3:
            guard let s = String(bytes: try tomar(try largo(menor)), encoding: .utf8) else { throw Falla.invalido }
            return .texto(s)
        case 4:
            let n = try largo(menor)
            guard n <= 64 else { throw Falla.invalido }
            var lista: [CBOR] = []
            for _ in 0..<n { lista.append(try leer(profundidad + 1)) }
            return .lista(lista)
        case 5:
            let n = try largo(menor)
            guard n <= 64 else { throw Falla.invalido }
            var pares: [CBOR.Par] = []
            for _ in 0..<n {
                let clave = try leer(profundidad + 1)
                pares.append(CBOR.Par(clave: clave, valor: try leer(profundidad + 1)))
            }
            return .mapa(pares)
        case 7:
            if menor < 24 { return .simple(menor) }
            if menor == 24 { return .simple(try byte()) }
            throw Falla.invalido            // números con decimales: WebAuthn no los usa
        default:
            throw Falla.invalido            // etiquetas: WebAuthn no las usa
        }
    }

    private mutating func byte() throws -> UInt8 {
        guard pos < b.count else { throw Falla.corto }
        defer { pos += 1 }
        return b[pos]
    }

    private mutating func largo(_ menor: UInt8) throws -> UInt64 {
        if menor < 24 { return UInt64(menor) }
        let n: Int
        switch menor {
        case 24: n = 1
        case 25: n = 2
        case 26: n = 4
        case 27: n = 8
        default: throw Falla.invalido      // largo indefinido: WebAuthn no lo usa
        }
        var v: UInt64 = 0
        for _ in 0..<n { v = v << 8 | UInt64(try byte()) }
        return v
    }

    private mutating func tomar(_ n: UInt64) throws -> ArraySlice<UInt8> {
        guard n <= UInt64(b.count - pos) else { throw Falla.corto }
        let fin = pos + Int(n)
        defer { pos = fin }
        return b[pos..<fin]
    }
}
