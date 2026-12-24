import Darwin
import Foundation
import Network

struct Peticion {
    var metodo: String
    var ruta: String
    var consulta: [String: String]
    var cabeceras: [String: String]     // nombres en minúscula
    var cuerpo: Data
    var ip: String
    var cifrada: Bool                   // llegó por la conexión cifrada (https)
}

struct Respuesta {
    var estado: Int
    var tipo: String
    var cuerpo: Data
    var politica: String? = nil         // Content-Security-Policy distinta de la de siempre (solo páginas)

    static func json(_ objeto: [String: Any], estado: Int = 200) -> Respuesta {
        let datos = (try? JSONSerialization.data(withJSONObject: objeto)) ?? Data("{}".utf8)
        return Respuesta(estado: estado, tipo: "application/json; charset=utf-8", cuerpo: datos)
    }

    static func texto(_ s: String, estado: Int) -> Respuesta {
        Respuesta(estado: estado, tipo: "text/plain; charset=utf-8", cuerpo: Data(s.utf8))
    }
}

/// Qué equipos pueden conectarse: el propio Mac y los de la misma red local que
/// alguna interfaz de Wi-Fi o cable (en0, en1…). Nada que venga de fuera de la casa.
enum RedLocal {
    static func permitida(_ direccion: in_addr) -> Bool {
        let ip = UInt32(bigEndian: direccion.s_addr)
        if ip >> 24 == 127 { return true }
        var lista: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&lista) == 0 else { return false }
        defer { freeifaddrs(lista) }
        var actual = lista
        while let a = actual {
            defer { actual = a.pointee.ifa_next }
            guard let sa = a.pointee.ifa_addr, sa.pointee.sa_family == sa_family_t(AF_INET),
                  let mascaraSA = a.pointee.ifa_netmask,
                  String(cString: a.pointee.ifa_name).hasPrefix("en") else { continue }
            let propia = sa.withMemoryRebound(to: sockaddr_in.self, capacity: 1) {
                UInt32(bigEndian: $0.pointee.sin_addr.s_addr)
            }
            let mascara = mascaraSA.withMemoryRebound(to: sockaddr_in.self, capacity: 1) {
                UInt32(bigEndian: $0.pointee.sin_addr.s_addr)
            }
            if mascara != 0, esPrivada(propia), (propia & mascara) == (ip & mascara) { return true }
        }
        return false
    }

    static func esPrivada(_ ip: UInt32) -> Bool {
        let a = ip >> 24, b = (ip >> 16) & 0xff
        return a == 10 || (a == 172 && (16...31).contains(b)) || (a == 192 && b == 168) || (a == 169 && b == 254)
    }

    static func texto(_ direccion: in_addr) -> String {
        var d = direccion
        var buffer = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
        inet_ntop(AF_INET, &d, &buffer, socklen_t(INET_ADDRSTRLEN))
        return String(cString: buffer)
    }
}

/// Servidor HTTP mínimo. Escucha solo por IPv4 (en 0.0.0.0): así no se corta cuando el Mac
/// cambia de dirección, y no queda visible desde internet por IPv6.
final class ServidorHTTP {
    private let puerto: UInt16
    private let soloEsteMac: Bool
    private let manejar: (Peticion) -> Respuesta
    private var descriptor: Int32 = -1

    /// `soloEsteMac`: escucha solo en 127.0.0.1 (para el modo prueba: nadie de la red puede entrar).
    init(puerto: UInt16, soloEsteMac: Bool = false, manejar: @escaping (Peticion) -> Respuesta) {
        self.puerto = puerto
        self.soloEsteMac = soloEsteMac
        self.manejar = manejar
    }

    struct ErrorPuerto: Error, CustomStringConvertible {
        let es: String, en: String
        var description: String { T(es, en) }
    }

    func iniciar() throws {
        signal(SIGPIPE, SIG_IGN)
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw ErrorPuerto(es: "no pude crear el socket", en: "couldn’t create the socket") }
        var uno: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &uno, socklen_t(MemoryLayout<Int32>.size))
        var dir = sockaddr_in()
        dir.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        dir.sin_family = sa_family_t(AF_INET)
        dir.sin_port = in_port_t(puerto).bigEndian
        dir.sin_addr = in_addr(s_addr: soloEsteMac ? UInt32(0x7f00_0001).bigEndian : 0)
        let enlace = withUnsafePointer(to: &dir) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard enlace == 0 else {
            let e = String(cString: strerror(errno))
            close(fd)
            throw ErrorPuerto(es: "el puerto \(puerto) no está libre (\(e))", en: "port \(puerto) isn’t free (\(e))")
        }
        guard listen(fd, 32) == 0 else {
            close(fd)
            throw ErrorPuerto(es: "no pude escuchar en el puerto \(puerto)", en: "couldn’t listen on port \(puerto)")
        }
        descriptor = fd
        let hilo = Thread { [weak self] in self?.aceptar() }
        hilo.name = "botonera.servidor"
        hilo.start()
    }

    private func aceptar() {
        while true {
            var cliente = sockaddr_in()
            var largo = socklen_t(MemoryLayout<sockaddr_in>.size)
            let c = withUnsafeMutablePointer(to: &cliente) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { accept(descriptor, $0, &largo) }
            }
            if c < 0 {
                if errno != EINTR { usleep(50_000) }
                continue
            }
            let ip = RedLocal.texto(cliente.sin_addr)
            guard RedLocal.permitida(cliente.sin_addr) else {
                close(c)
                Registro.anotar("Rechazado \(ip): no es de la red local")
                continue
            }
            var uno: Int32 = 1
            setsockopt(c, SOL_SOCKET, SO_NOSIGPIPE, &uno, socklen_t(MemoryLayout<Int32>.size))
            var espera = timeval(tv_sec: 10, tv_usec: 0)
            setsockopt(c, SOL_SOCKET, SO_RCVTIMEO, &espera, socklen_t(MemoryLayout<timeval>.size))
            setsockopt(c, SOL_SOCKET, SO_SNDTIMEO, &espera, socklen_t(MemoryLayout<timeval>.size))
            DispatchQueue.global(qos: .userInitiated).async { self.atender(c, ip: ip) }
        }
    }

    private func atender(_ c: Int32, ip: String) {
        defer { close(c) }
        guard let peticion = leer(c, ip: ip) else { return }
        escribir(c, HTTP.bytes(manejar(peticion)))
    }

    private func leer(_ c: Int32, ip: String) -> Peticion? {
        var datos = Data()
        var buffer = [UInt8](repeating: 0, count: 8192)
        while true {
            switch HTTP.analizar(datos, ip: ip, cifrada: false) {
            case .lista(let p): return p
            case .invalida: return nil
            case .incompleta:
                let n = recv(c, &buffer, buffer.count, 0)
                if n <= 0 { return nil }
                datos.append(buffer, count: n)
            }
        }
    }

    private func escribir(_ c: Int32, _ todo: Data) {
        todo.withUnsafeBytes { p in
            guard let base = p.baseAddress else { return }
            var enviado = 0
            while enviado < p.count {
                let n = send(c, base.advanced(by: enviado), p.count - enviado, 0)
                if n <= 0 { break }
                enviado += n
            }
        }
    }
}

/// Lo que comparten los dos servidores: leer un pedido HTTP y armar la respuesta.
enum HTTP {
    enum Analisis {
        case incompleta     // faltan bytes
        case invalida       // no es un pedido que se pueda atender
        case lista(Peticion)
    }

    private static let separador = Data("\r\n\r\n".utf8)
    static let politicaPaginas = "default-src 'self'; script-src 'self' 'unsafe-inline'; style-src 'self' 'unsafe-inline'; "
        + "img-src 'self' data:; media-src data:; connect-src 'self'; frame-ancestors 'none'"

    /// Cabeceras de hasta 32 KB y cuerpo de hasta 64 KB.
    static func analizar(_ datos: Data, ip: String, cifrada: Bool) -> Analisis {
        // Todo pedido empieza con el método (GET, POST…). Si no, se corta de inmediato: por ejemplo, un
        // iPhone con iOS nuevo que prueba https en el puerto sin cifrar esperaría el plazo entero (10 s).
        if let primero = datos.first, !(UInt8(ascii: "A")...UInt8(ascii: "Z")).contains(primero) { return .invalida }
        guard let fin = datos.range(of: separador) else { return datos.count > 32_768 ? .invalida : .incompleta }
        guard fin.lowerBound - datos.startIndex <= 32_768,
              let cabecera = String(data: datos[..<fin.lowerBound], encoding: .utf8) else { return .invalida }
        var lineas = cabecera.components(separatedBy: "\r\n")
        let primera = lineas.removeFirst().split(separator: " ")
        guard primera.count >= 2 else { return .invalida }
        var cabeceras: [String: String] = [:]
        for linea in lineas {
            guard let i = linea.firstIndex(of: ":") else { continue }
            let nombre = linea[..<i].trimmingCharacters(in: .whitespaces).lowercased()
            cabeceras[nombre] = linea[linea.index(after: i)...].trimmingCharacters(in: .whitespaces)
        }
        let largo = Int(cabeceras["content-length"] ?? "0") ?? -1
        guard largo >= 0, largo <= 65_536 else { return .invalida }
        let resto = datos[fin.upperBound...]
        if resto.count < largo { return .incompleta }
        let objetivo = String(primera[1])
        let partes = objetivo.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
        var consulta: [String: String] = [:]
        if partes.count > 1 {
            for par in partes[1].split(separator: "&") {
                let kv = par.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                let clave = String(kv[0]).removingPercentEncoding ?? String(kv[0])
                let valor = kv.count > 1
                    ? (String(kv[1]).replacingOccurrences(of: "+", with: " ").removingPercentEncoding ?? "")
                    : ""
                consulta[clave] = valor
            }
        }
        return .lista(Peticion(metodo: String(primera[0]), ruta: String(partes.first ?? "/"), consulta: consulta,
                               cabeceras: cabeceras, cuerpo: Data(resto.prefix(largo)), ip: ip, cifrada: cifrada))
    }

    static func bytes(_ r: Respuesta) -> Data {
        var cabecera = "HTTP/1.1 \(r.estado) \(frase(r.estado))\r\n"
        cabecera += "Content-Type: \(r.tipo)\r\n"
        cabecera += "Content-Length: \(r.cuerpo.count)\r\n"
        cabecera += "Cache-Control: no-store\r\n"
        cabecera += "X-Content-Type-Options: nosniff\r\n"
        cabecera += "Referrer-Policy: no-referrer\r\n"
        if r.tipo.hasPrefix("text/html") {
            cabecera += "Content-Security-Policy: \(r.politica ?? politicaPaginas)\r\n"
        }
        cabecera += "Connection: close\r\n\r\n"
        var todo = Data(cabecera.utf8)
        todo.append(r.cuerpo)
        return todo
    }

    /// Para el registro: qué equipo y navegador hizo el pedido, según su User-Agent
    /// (por ejemplo «iPhone con iOS 12.5.8, Safari»).
    static func equipo(_ agente: String?) -> String {
        guard let ua = agente, !ua.isEmpty else { return "equipo sin identificar" }
        let ns = ua as NSString
        var texto = "otro equipo"
        if let re = try? NSRegularExpression(pattern: #"\((iPhone|iPad|iPod)[^)]*? OS (\d+)_(\d+)(?:_(\d+))?"#),
           let m = re.firstMatch(in: ua, range: NSRange(location: 0, length: ns.length)) {
            var version = ns.substring(with: m.range(at: 2)) + "." + ns.substring(with: m.range(at: 3))
            if m.range(at: 4).location != NSNotFound { version += "." + ns.substring(with: m.range(at: 4)) }
            // Desde iOS 26, Safari deja fijo «OS 18_x»: el iOS real viene en «Version/…».
            if let rv = try? NSRegularExpression(pattern: #"Version/(\d+)\.(\d+)(?:\.(\d+))?"#),
               let v = rv.firstMatch(in: ua, range: NSRange(location: 0, length: ns.length)),
               let mayor = Int(ns.substring(with: v.range(at: 1))), mayor >= 26 {
                version = (1...3).filter { v.range(at: $0).location != NSNotFound }
                    .map { ns.substring(with: v.range(at: $0)) }.joined(separator: ".")
            }
            texto = ns.substring(with: m.range(at: 1)) + " con iOS " + version
        } else if ua.contains("Macintosh") {
            texto = "Mac"
        }
        if ua.contains("CriOS/") { return texto + ", Chrome" }
        if ua.contains("FxiOS/") { return texto + ", Firefox" }
        if ua.contains("Safari/") { return texto + ", Safari" }
        return texto + (ua.contains("Mobile/") ? ", desde el ícono de inicio u otra app (no Safari)" : "")
    }

    private static func frase(_ estado: Int) -> String {
        switch estado {
        case 200: return "OK"
        case 204: return "No Content"
        case 400: return "Bad Request"
        case 401: return "Unauthorized"
        case 403: return "Forbidden"
        case 404: return "Not Found"
        case 405: return "Method Not Allowed"
        default: return "Error"
        }
    }
}

/// Servidor cifrado (https) con el certificado de `Cifrado`. Igual que el otro: solo IPv4, solo la
/// red de la casa, y los mismos pedidos (los atiende el mismo `manejar`).
final class ServidorHTTPS {
    private let puerto: UInt16
    private let soloEsteMac: Bool
    private let identidad: SecIdentity
    private let manejar: (Peticion) -> Respuesta
    private let cola = DispatchQueue(label: "botonera.servidor-cifrado")
    private var oyente: NWListener?
    /// En el hilo principal: el puerto quedó abierto, o no se pudo abrir (con el motivo).
    var alCambiar: ((_ listo: Bool, _ error: String?) -> Void)?
    /// Para el registro (solo se tocan en `cola`): cuándo se anotó el último intento fallido de cada IP y
    /// qué IP ya entraron bien. Así se sabe desde el Mac si el iPhone confía o no en el certificado.
    private var ultimoFallo: [String: Date] = [:]
    private var funcionan: Set<String> = []

    init(puerto: UInt16, soloEsteMac: Bool, identidad: SecIdentity, manejar: @escaping (Peticion) -> Respuesta) {
        self.puerto = puerto
        self.soloEsteMac = soloEsteMac
        self.identidad = identidad
        self.manejar = manejar
    }

    func iniciar() throws {
        guard let id = sec_identity_create(identidad), let p = NWEndpoint.Port(rawValue: puerto) else {
            throw ServidorHTTP.ErrorPuerto(es: "no pude preparar el certificado", en: "couldn’t prepare the certificate")
        }
        let tls = NWProtocolTLS.Options()
        sec_protocol_options_set_local_identity(tls.securityProtocolOptions, id)
        sec_protocol_options_set_min_tls_protocol_version(tls.securityProtocolOptions, .TLSv12)
        let parametros = NWParameters(tls: tls, tcp: NWProtocolTCP.Options())
        if let ip = parametros.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options { ip.version = .v4 }
        parametros.requiredLocalEndpoint = .hostPort(host: soloEsteMac ? .ipv4(.loopback) : .ipv4(.any), port: p)
        parametros.allowLocalEndpointReuse = true
        let oyente = try NWListener(using: parametros)
        oyente.newConnectionHandler = { [weak self] c in self?.recibir(c) }
        oyente.stateUpdateHandler = { [weak self, weak oyente] estado in
            switch estado {
            case .ready:
                DispatchQueue.main.async { self?.alCambiar?(true, nil) }
            case .waiting(let error):
                DispatchQueue.main.async { self?.alCambiar?(false, "\(error)") }
            case .failed(let error):
                oyente?.cancel()
                DispatchQueue.main.async { self?.alCambiar?(false, "\(error)") }
            default:
                break
            }
        }
        self.oyente = oyente
        oyente.start(queue: cola)
    }

    /// Una línea por IP cada 10 minutos como mucho: la página de los pasos vuelve a probar cada 2,5 s.
    private func anotarFallo(_ ip: String, _ error: NWError) {
        let ahora = Date()
        if let antes = ultimoFallo[ip], ahora.timeIntervalSince(antes) < 600 { return }
        ultimoFallo[ip] = ahora
        let motivo: String
        switch error {
        case .tls(let codigo): motivo = "TLS \(codigo)"
        case .posix(let codigo): motivo = "POSIX \(codigo.rawValue)"
        default: motivo = "\(error)"
        }
        Registro.anotar("Conexión cifrada sin completar desde \(ip) (\(motivo))"
            + (funcionan.contains(ip) ? "." : ": si es el iPhone, todavía no confía en el certificado."))
    }

    private func anotarExito(_ ip: String) {
        guard funcionan.insert(ip).inserted else { return }
        Registro.anotar("Conexión cifrada funcionando desde \(ip): ese equipo ya confía en el certificado.")
    }

    private func recibir(_ c: NWConnection) {
        guard case .hostPort(let host, _) = c.endpoint, case .ipv4(let v4) = host, v4.rawValue.count == 4 else {
            c.cancel()
            return
        }
        let dir = in_addr(s_addr: v4.rawValue.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) })
        let ip = RedLocal.texto(dir)
        guard RedLocal.permitida(dir) else {
            Registro.anotar("Rechazado \(ip) (cifrada): no es de la red local")
            c.cancel()
            return
        }
        // 10 segundos para llegar con el pedido completo (como el otro servidor).
        let plazo = DispatchWorkItem { c.cancel() }
        cola.asyncAfter(deadline: .now() + 10, execute: plazo)
        c.stateUpdateHandler = { [weak self] estado in
            switch estado {
            case .failed(let error):                    // por ejemplo, el iPhone aún no confía en el certificado
                self?.anotarFallo(ip, error)
                c.cancel()
            case .cancelled:
                plazo.cancel()
                c.stateUpdateHandler = nil              // suelta la conexión (si no, quedaría en memoria)
            default: break
            }
        }
        c.start(queue: cola)
        leer(c, Data(), ip: ip, plazo: plazo)
    }

    private func leer(_ c: NWConnection, _ previo: Data, ip: String, plazo: DispatchWorkItem) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { [weak self] datos, _, fin, error in
            guard let self else { c.cancel(); return }
            var todo = previo
            if let datos { todo.append(datos) }
            switch HTTP.analizar(todo, ip: ip, cifrada: true) {
            case .incompleta:
                // Error sin ningún byte: falló el saludo cifrado (casi siempre, el equipo aún no confía).
                if let error, todo.isEmpty { self.anotarFallo(ip, error) }
                if fin || error != nil { c.cancel() } else { self.leer(c, todo, ip: ip, plazo: plazo) }
            case .invalida:
                c.cancel()
            case .lista(let peticion):
                plazo.cancel()
                self.anotarExito(ip)
                // Como en el otro servidor, el pedido del estado puede esperar novedades hasta 20 s.
                DispatchQueue.global(qos: .userInitiated).async {
                    let respuesta = HTTP.bytes(self.manejar(peticion))
                    let envio = DispatchWorkItem { c.cancel() }
                    self.cola.asyncAfter(deadline: .now() + 10, execute: envio)
                    c.send(content: respuesta, contentContext: .finalMessage, isComplete: true,
                           completion: .contentProcessed { _ in
                               envio.cancel()
                               c.cancel()
                           })
                }
            }
        }
    }
}
