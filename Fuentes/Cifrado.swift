import CryptoKit
import Foundation
import Security

/// Conexión cifrada (https) para el panel: la Botonera crea su propio certificado raíz y, con él,
/// el del servidor para «<nombre del Mac>.local». El iPhone instala el raíz una sola vez.
///
/// Seguridad:
/// - La clave del raíz se usa una sola vez, para firmar el certificado del servidor
///   («Mi-Mac.local»), y se borra en seguida: nadie puede firmar nada más con ese raíz,
///   así que no sirve para hacerse pasar por un banco, por otro equipo de la casa ni por ningún
///   sitio de internet. (Las primeras versiones lo limitaban con «name constraints», pero iOS 12
///   instala esos raíces y no los muestra en la lista de confianza: se cambian solos por uno clásico.)
/// - Por lo mismo, cuando hay que rehacer el del servidor (vence en menos de 60 días, se perdió o el
///   Mac cambió de nombre) también se crea un raíz nuevo, y hay que instalarlo otra vez en el iPhone.
/// - La clave del servidor queda en la carpeta de datos (solo tu usuario), nunca en el llavero de
///   macOS. El servidor la carga solo en memoria.
/// - Los certificados se hacen con /usr/bin/openssl de macOS, con argumentos fijos; la clave del
///   archivo .p12 pasa por una variable de entorno, no por la línea de comandos.
enum Cifrado {
    struct Listo {
        let identidad: SecIdentity
        let certificadoRaiz: Data       // DER, el que instala el iPhone
        let nombreRaiz: String          // como lo muestra el iPhone: «Botonera de Mi-Mac»
        let raizNuevo: Bool             // se acaba de crear: hay que instalarlo en el iPhone
        let vence: Date?                // cuándo vence el certificado del servidor
    }

    struct Falla: Error, CustomStringConvertible {
        let es: String, en: String
        var description: String { T(es, en) }
        init(_ es: String, _ en: String) { (self.es, self.en) = (es, en) }
    }

    static let openssl = URL(fileURLWithPath: "/usr/bin/openssl")
    static let diasServidor = 800           // iOS y macOS no aceptan más de 825 días
    static let renovarAntes: TimeInterval = 60 * 86_400

    /// Fuera del hilo principal: crear las claves puede tardar un par de segundos.
    static func preparar(dir: URL, anfitrion: String) -> Result<Listo, Falla> {
        guard #available(macOS 15.0, *) else { return .failure(Falla("necesita macOS 15 o más nuevo", "it needs macOS 15 or later")) }
        let nombre = limpio(anfitrion)
        guard !nombre.isEmpty else {
            return .failure(Falla("el nombre del Mac no sirve para un certificado",
                                  "the Mac’s name can’t be used in a certificate"))
        }
        let dominio = nombre == "localhost" ? nombre : "\(nombre).local"     // «localhost»: solo en prueba
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
        } catch {
            return .failure(Falla("no pude crear la carpeta de certificados", "couldn’t create the certificates folder"))
        }
        let raizPEM = dir.appendingPathComponent("raiz.crt")
        let raizClave = dir.appendingPathComponent("raiz.key")
        let p12 = dir.appendingPathComponent("servidor.p12")
        let claveP12 = dir.appendingPathComponent("servidor.clave")

        func listo(_ raiz: SecCertificate, _ raizDER: Data, _ identidad: SecIdentity, nuevo: Bool) -> Result<Listo, Falla> {
            .success(Listo(identidad: identidad, certificadoRaiz: raizDER,
                           nombreRaiz: (SecCertificateCopySubjectSummary(raiz) as String?) ?? "Botonera",
                           raizNuevo: nuevo, vence: vencimiento(identidad)))
        }

        // Lo de antes sirve si el raíz es clásico y el del servidor pasa la revisión por 60 días más
        // (con el mismo nombre del Mac).
        if let (raiz, raizDER) = certificado(raizPEM), !tieneLimitesDeNombre(raiz),
           let clave = try? String(contentsOf: claveP12, encoding: .utf8),
           let identidad = identidad(p12, clave: clave),
           sirve(identidad, raiz: raiz, dominio: dominio, dentroDe: renovarAntes) {
            try? fm.removeItem(at: raizClave)       // por si quedó de antes: ya no se guarda
            return listo(raiz, raizDER, identidad, nuevo: false)
        }

        // Si no, raíz y servidor nuevos. La clave del raíz se borra apenas firma el del servidor.
        for viejo in [raizPEM, raizClave, p12, claveP12] { try? fm.removeItem(at: viejo) }
        defer { try? fm.removeItem(at: raizClave) }
        if let falla = crearRaiz(dir: dir, nombre: nombre, pem: raizPEM, clave: raizClave) { return .failure(falla) }
        guard let (raiz, raizDER) = certificado(raizPEM) else {
            return .failure(Falla("no pude leer el certificado raíz", "couldn’t read the root certificate"))
        }
        if let falla = crearServidor(dir: dir, dominio: dominio, raizPEM: raizPEM, raizClave: raizClave,
                                     p12: p12, claveP12: claveP12) { return .failure(falla) }
        try? fm.removeItem(at: raizClave)
        guard let clave = try? String(contentsOf: claveP12, encoding: .utf8),
              let identidad = identidad(p12, clave: clave) else {
            return .failure(Falla("no pude cargar el certificado del servidor", "couldn’t load the server certificate"))
        }
        guard sirve(identidad, raiz: raiz, dominio: dominio, dentroDe: 0) else {
            return .failure(Falla("el certificado nuevo no pasó la revisión de macOS",
                                  "the new certificate didn’t pass the macOS check"))
        }
        return listo(raiz, raizDER, identidad, nuevo: true)
    }

    /// Los raíces de las primeras versiones traían «name constraints» (OID 2.5.29.30).
    private static func tieneLimitesDeNombre(_ cert: SecCertificate) -> Bool {
        let valores = SecCertificateCopyValues(cert, [kSecOIDNameConstraints] as CFArray, nil) as? [String: Any]
        return valores?[kSecOIDNameConstraints as String] != nil
    }

    /// Solo letras, números y guiones: así se puede poner tal cual en un certificado.
    static func limpio(_ anfitrion: String) -> String {
        let permitido = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-")
        let s = String(String.UnicodeScalarView(anfitrion.unicodeScalars.filter { permitido.contains($0) }))
        return String(s.trimmingCharacters(in: CharacterSet(charactersIn: "-")).prefix(63))
    }

    // MARK: Crear

    /// Raíz clásico, como el de las herramientas para programadores: nombre, «es CA» y «firma
    /// certificados», nada más (iOS 12 lo muestra en la lista de confianza). La fecha en el nombre
    /// distingue en el iPhone el perfil nuevo de uno viejo.
    private static func crearRaiz(dir: URL, nombre: String, pem: URL, clave: URL) -> Falla? {
        let conf = dir.appendingPathComponent("raiz.cnf")
        let fecha = DateFormatter()
        fecha.locale = Locale(identifier: "en_US_POSIX")
        fecha.dateFormat = "dd-MM-yyyy"
        let texto = """
            [req]
            distinguished_name = dn
            prompt = no
            [dn]
            CN = Botonera de \(nombre) (\(fecha.string(from: Date())))
            O = Botonera (certificado propio del Mac)
            [ext]
            basicConstraints = critical,CA:true,pathlen:0
            keyUsage = critical,keyCertSign,cRLSign
            subjectKeyIdentifier = hash

            """
        defer { try? FileManager.default.removeItem(at: conf) }
        guard (try? texto.write(to: conf, atomically: true, encoding: .utf8)) != nil else {
            return Falla("no pude escribir la configuración del certificado", "couldn’t write the certificate settings")
        }
        let r = correr(["req", "-x509", "-newkey", "rsa:2048", "-nodes", "-days", "3650", "-sha256",
                        "-config", conf.path, "-extensions", "ext", "-keyout", clave.path, "-out", pem.path])
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: clave.path)
        return r
    }

    private static func crearServidor(dir: URL, dominio: String, raizPEM: URL, raizClave: URL,
                                      p12: URL, claveP12: URL) -> Falla? {
        let fm = FileManager.default
        let conf = dir.appendingPathComponent("servidor.cnf")
        let clave = dir.appendingPathComponent("servidor.key")
        let pedido = dir.appendingPathComponent("servidor.csr")
        let cert = dir.appendingPathComponent("servidor.crt")
        defer { for a in [conf, clave, pedido, cert] { try? fm.removeItem(at: a) } }
        let texto = """
            [ext]
            basicConstraints = critical,CA:false
            keyUsage = critical,digitalSignature,keyEncipherment
            extendedKeyUsage = serverAuth
            subjectAltName = DNS:\(dominio)
            subjectKeyIdentifier = hash
            authorityKeyIdentifier = keyid

            """
        guard (try? texto.write(to: conf, atomically: true, encoding: .utf8)) != nil else {
            return Falla("no pude escribir la configuración del certificado", "couldn’t write the certificate settings")
        }
        if let f = correr(["req", "-new", "-newkey", "rsa:2048", "-nodes", "-keyout", clave.path,
                           "-out", pedido.path, "-subj", "/CN=\(dominio)"]) { return f }
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: clave.path)
        if let f = correr(["x509", "-req", "-in", pedido.path, "-CA", raizPEM.path, "-CAkey", raizClave.path,
                           "-set_serial", "0x" + alAzar(16), "-days", String(diasServidor), "-sha256",
                           "-extfile", conf.path, "-extensions", "ext", "-out", cert.path]) { return f }
        let contrasena = alAzar(24)
        if let f = correr(["pkcs12", "-export", "-inkey", clave.path, "-in", cert.path, "-name", "Botonera",
                           "-keypbe", "PBE-SHA1-3DES", "-certpbe", "PBE-SHA1-3DES",
                           "-out", p12.path, "-passout", "env:BOTONERA_P12"],
                          entorno: ["BOTONERA_P12": contrasena]) { return f }
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: p12.path)
        fm.createFile(atPath: claveP12.path, contents: Data(contrasena.utf8), attributes: [.posixPermissions: 0o600])
        return nil
    }

    /// Corre openssl. nil si salió bien; si no, qué falló (sin mostrar claves).
    private static func correr(_ argumentos: [String], entorno: [String: String] = [:]) -> Falla? {
        let p = Process()
        p.executableURL = openssl
        p.arguments = argumentos
        var env = ["PATH": "/usr/bin:/bin"]
        for (k, v) in entorno { env[k] = v }
        p.environment = env
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = FileHandle.nullDevice
        let errores = Pipe()
        p.standardError = errores
        let lector = LectorTubo(errores)
        do { try p.run() } catch { return Falla("no pude abrir openssl", "couldn’t open openssl") }
        p.waitUntilExit()
        guard p.terminationReason == .exit, p.terminationStatus == 0 else {
            let detalle = lector.texto(esperando: 2).split(separator: "\n").first.map(String.init) ?? ""
            let resto = detalle.isEmpty ? "" : ": \(detalle.prefix(160))"
            let orden = argumentos.first ?? ""
            return Falla("openssl \(orden) falló" + resto, "openssl \(orden) failed" + resto)
        }
        return nil
    }

    private static func alAzar(_ bytes: Int) -> String {
        var g = SystemRandomNumberGenerator()
        return (0..<bytes).map { _ in String(format: "%02x", UInt8.random(in: 0...255, using: &g)) }.joined()
    }

    // MARK: Leer y revisar

    /// El certificado de un archivo PEM, y sus bytes DER.
    static func certificado(_ pem: URL) -> (SecCertificate, Data)? {
        guard let texto = try? String(contentsOf: pem, encoding: .utf8) else { return nil }
        let base64 = texto.components(separatedBy: .newlines)
            .filter { !$0.hasPrefix("-----") && !$0.isEmpty }.joined()
        guard let der = Data(base64Encoded: base64),
              let cert = SecCertificateCreateWithData(nil, der as CFData) else { return nil }
        return (cert, der)
    }

    /// Carga el .p12 solo en memoria (nunca en el llavero).
    @available(macOS 15.0, *)
    static func identidad(_ p12: URL, clave: String) -> SecIdentity? {
        guard let datos = try? Data(contentsOf: p12) else { return nil }
        let opciones: [String: Any] = [kSecImportExportPassphrase as String: clave,
                                       kSecImportToMemoryOnly as String: true]
        var items: CFArray?
        guard SecPKCS12Import(datos as CFData, opciones as CFDictionary, &items) == errSecSuccess,
              let lista = items as? [[String: Any]],
              let valor = lista.first?[kSecImportItemIdentity as String],
              CFGetTypeID(valor as CFTypeRef) == SecIdentityGetTypeID() else { return nil }
        return (valor as! SecIdentity)
    }

    /// ¿Lo aceptaría un equipo que confía en el raíz, para ese nombre, dentro de `dentroDe` segundos?
    /// Es la misma revisión que hace el iPhone: cadena, nombre, uso, fechas y límites del raíz.
    static func sirve(_ identidad: SecIdentity, raiz: SecCertificate, dominio: String, dentroDe: TimeInterval) -> Bool {
        var cert: SecCertificate?
        guard SecIdentityCopyCertificate(identidad, &cert) == errSecSuccess, let cert else { return false }
        var confianza: SecTrust?
        guard SecTrustCreateWithCertificates([cert, raiz] as CFArray, SecPolicyCreateSSL(true, dominio as CFString),
                                             &confianza) == errSecSuccess, let confianza else { return false }
        SecTrustSetAnchorCertificates(confianza, [raiz] as CFArray)
        SecTrustSetAnchorCertificatesOnly(confianza, true)
        SecTrustSetNetworkFetchAllowed(confianza, false)
        SecTrustSetVerifyDate(confianza, Date().addingTimeInterval(dentroDe) as CFDate)
        var error: CFError?
        return SecTrustEvaluateWithError(confianza, &error)
    }

    /// Huella SHA-256 del certificado, como la muestra el iPhone en los detalles del perfil («3F A2 91 …»).
    static func huella(_ der: Data) -> String {
        SHA256.hash(data: der).map { String(format: "%02X", $0) }.joined(separator: " ")
    }

    private static func vencimiento(_ identidad: SecIdentity) -> Date? {
        var cert: SecCertificate?
        guard SecIdentityCopyCertificate(identidad, &cert) == errSecSuccess, let cert else { return nil }
        if #available(macOS 15.0, *) { return SecCertificateCopyNotValidAfterDate(cert) as Date? }
        return nil
    }
}

/// Lo que el servidor sabe de la conexión cifrada (se lee desde los hilos del servidor).
final class InfoCifrado {
    let anfitrion: String           // «Mi-Mac.local»
    let puerto: UInt16
    private let bloqueo = NSLock()
    private var _listo = false
    private var _raiz: Data?
    private var _nombreRaiz = ""
    private var _error: () -> String = { "" }      // se arma al leerlo, en el idioma de ese momento

    init(anfitrion: String, puerto: UInt16) {
        self.anfitrion = anfitrion
        self.puerto = puerto
    }

    var direccion: String { "https://\(anfitrion):\(puerto)" }

    func marcarListo(raiz: Data, nombre: String) {
        bloqueo.lock(); _listo = true; _raiz = raiz; _nombreRaiz = nombre; _error = { "" }; bloqueo.unlock()
    }

    func marcarError(_ texto: @autoclosure @escaping () -> String) {
        bloqueo.lock(); _listo = false; _error = texto; bloqueo.unlock()
    }

    var listo: Bool { bloqueo.lock(); defer { bloqueo.unlock() }; return _listo }
    var raiz: Data? { bloqueo.lock(); defer { bloqueo.unlock() }; return _raiz }
    var nombreRaiz: String { bloqueo.lock(); defer { bloqueo.unlock() }; return _nombreRaiz }
    var error: String { bloqueo.lock(); let texto = _error; bloqueo.unlock(); return texto() }
}
