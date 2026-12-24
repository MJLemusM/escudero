import Darwin
import Foundation

/// Lee el estado de las sesiones de Claude Code desde ~/.claude/sessions/<pid>.json.
/// Solo lee los .json (nunca los .key) y solo los campos que muestra el panel.
/// Todo se llama desde una sola cola (la de Claude, en el delegado).
enum SesionesClaude {
    /// Una sesión libre sin uso en estas horas pasa al grupo de las viejas.
    static let horasRecientes: Double = 12
    /// Cuántas sesiones se mandan al iPhone (primero las recientes).
    private static let maximo = 30
    private static var desconocidos = Set<String>()
    /// Claude Code anota la hora de inicio en UTC; por si alguna versión la anota en hora local,
    /// se aceptan las dos lecturas.
    private static let formatosInicio: [DateFormatter] = [TimeZone(identifier: "UTC"), TimeZone.current].map {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = $0
        f.dateFormat = "EEE MMM d HH:mm:ss yyyy"
        return f
    }

    /// `conversacion`: la `clave` de la sesión elegida en el panel ("" = la primera), o nil si nadie
    /// mira la pestaña Claude (entonces no se lee ninguna conversación).
    static func leer(conversacion elegida: String?) -> EstadoClaude {
        let dir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".claude/sessions", isDirectory: true)
        let nombres = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        let ahora = Date().timeIntervalSince1970 * 1000
        var sesiones: [SesionPanel] = []
        var vivas = Set<String>()
        var carpetas: [String: String] = [:]       // clave → carpeta de trabajo
        for nombre in nombres where nombre.hasSuffix(".json") {
            let url = dir.appendingPathComponent(nombre)
            guard let datos = try? Data(contentsOf: url), datos.count < 65_536,
                  let obj = (try? JSONSerialization.jsonObject(with: datos)) as? [String: Any],
                  let pid = (obj["pid"] as? NSNumber)?.int32Value, pid > 0,
                  procesoVivo(pid, inicio: obj["procStart"] as? String)
            else { continue }
            let cwd = obj["cwd"] as? String ?? ""
            let proyecto = (cwd as NSString).lastPathComponent
            var titulo = (obj["name"] as? String) ?? ""
            if titulo.isEmpty { titulo = proyecto.isEmpty ? T("Sesión", "Session") : proyecto }
            let estado = traducir(obj["status"] as? String ?? "idle")
            let desde = (obj["statusUpdatedAt"] as? NSNumber)?.doubleValue
                ?? (obj["updatedAt"] as? NSNumber)?.doubleValue ?? 0
            // El id con que la app de Claude abre la sesión (claude://code/continue?session=…).
            let id = (obj["hostSessionId"] as? String).flatMap { idValido($0) ? $0 : nil } ?? ""
            var actividad = Actividad.nada
            let clave = (obj["sessionId"] as? String).flatMap { claveValida($0) ? $0 : nil } ?? ""
            if !clave.isEmpty { carpetas[clave] = cwd }
            if estado != "libre", !clave.isEmpty {
                vivas.insert(clave)
                actividad = ActividadClaude.leer(sesion: clave, cwd: cwd, esperando: estado == "te_necesita")
            }
            let reciente = estado != "libre" || ahora - desde < horasRecientes * 3_600_000
            sesiones.append(SesionPanel(nombre: String(titulo.prefix(60)), proyecto: proyecto, estado: estado,
                                        desde: desde, id: id, actividad: actividad.texto, tipo: actividad.tipo,
                                        reciente: reciente, clave: clave))
        }
        // Primero las recientes (las que te necesitan, luego las que trabajan), después las viejas;
        // dentro de cada grupo, la más nueva primero.
        let orden = ["te_necesita": 0, "trabajando": 1, "libre": 2]
        sesiones.sort {
            if $0.reciente != $1.reciente { return $0.reciente }
            let a = orden[$0.estado] ?? 3, b = orden[$1.estado] ?? 3
            return a != b ? a < b : $0.desde > $1.desde
        }
        let estado: String
        if sesiones.contains(where: { $0.estado == "te_necesita" }) {
            estado = "as"
        } else if sesiones.contains(where: { $0.estado == "trabajando" }) {
            estado = "wk"
        } else if let ultima = sesiones.map(\.desde).max(), ahora - ultima < 10 * 60 * 1000 {
            estado = "ha"
        } else {
            estado = "sl"
        }
        var cuentas: [String: Int] = [:]
        for s in sesiones where s.reciente { cuentas[s.estado, default: 0] += 1 }
        let mostradas = Array(sesiones.prefix(maximo))
        // La conversación de la sesión elegida (o de la primera), solo si alguien mira la pestaña.
        var conversacion: ConversacionClaude?
        var limite: (tipo: String, vuelve: Double)?
        if let elegida,
           let s = mostradas.first(where: { $0.clave == elegida && !elegida.isEmpty })
                ?? mostradas.first(where: { !$0.clave.isEmpty }) {
            if let lectura = ConversacionesClaude.leer(clave: s.clave, cwd: carpetas[s.clave] ?? "") {
                conversacion = lectura.conversacion
                limite = lectura.limite
            }
        }
        ActividadClaude.olvidar(salvo: vivas)
        let aviso = limite.map {
            LimiteClaude(tipo: $0.tipo == "five_hour" ? "cinco" : $0.tipo.hasPrefix("seven_day") ? "semana" : "otro",
                         vuelve: $0.vuelve * 1000)
        }
        return EstadoClaude(estado: estado, sesiones: mostradas, total: sesiones.count,
                            cuentas: cuentas, viejas: sesiones.filter { !$0.reciente }.count,
                            conversacion: conversacion, limite: aviso)
    }

    /// Igual que la app de Claude: `local_` y hasta 64 letras, números o guiones.
    static func idValido(_ id: String) -> Bool {
        id.range(of: "^local_[A-Za-z0-9-]{1,64}$", options: .regularExpression) != nil
    }

    /// El id de una conversación de Claude Code (UUID): letras hexadecimales y guiones.
    static func claveValida(_ clave: String) -> Bool {
        clave.range(of: "^[0-9A-Fa-f-]{8,64}$", options: .regularExpression) != nil
    }

    private static func traducir(_ crudo: String) -> String {
        switch crudo {
        case "busy": return "trabajando"
        case "idle": return "libre"
        case "waiting": return "te_necesita"     // espera tu respuesta o tu permiso (visto el 12-12)
        default:
            // Otro estado: lo tratamos como «te necesita».
            if !desconocidos.contains(crudo) {
                desconocidos.insert(crudo)
                Registro.anotar("Estado de sesión nuevo en Claude Code: \(crudo) (se muestra como «te necesita»)")
            }
            return "te_necesita"
        }
    }

    /// El proceso existe y es el mismo que escribió el archivo (misma hora de inicio).
    private static func procesoVivo(_ pid: Int32, inicio: String?) -> Bool {
        var info = kinfo_proc()
        var tam = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, 4, &info, &tam, nil, 0) == 0, tam > 0, info.kp_proc.p_pid == pid else { return false }
        guard let inicio else { return true }
        let texto = inicio.replacingOccurrences(of: "  ", with: " ")
        let lecturas = formatosInicio.compactMap { $0.date(from: texto) }
        if lecturas.isEmpty { return true }     // formato desconocido: basta con que el proceso exista
        let tv = info.kp_proc.p_un.__p_starttime
        let real = Double(tv.tv_sec) + Double(tv.tv_usec) / 1_000_000
        return lecturas.contains { abs(real - $0.timeIntervalSince1970) < 3 }
    }
}

/// Lo que hace una sesión: la frase que se muestra y una palabra fija con que el panel elige la
/// animación de Clawd. Trabajando: pensar, responder, comando, leer, editar, buscar, navegar,
/// agentes, ordenar, entregar u otro. Te necesita: preguntar o permiso.
struct Actividad: Equatable {
    var texto: String
    var tipo: String
    static let nada = Actividad(texto: "", tipo: "")
    static var pensando: Actividad { Actividad(texto: T("Pensando…", "Thinking…"), tipo: "pensar") }
}

/// Qué está haciendo una sesión que trabaja o te espera, sacado del final de su conversación
/// (~/.claude/projects/<carpeta>/<sesión>.jsonl). Solo mira el tipo de cada entrada, el nombre
/// de la herramienta en curso y, si toca un archivo, su nombre: nunca el texto de la conversación.
enum ActividadClaude {
    private static var rutas: [String: URL] = [:]
    private static var sinArchivo: [String: Date] = [:]     // para no buscar a cada rato
    private static var memoria: [String: (tam: UInt64, fecha: Date, idioma: Idioma, actividad: Actividad)] = [:]

    static func leer(sesion: String, cwd: String, esperando: Bool) -> Actividad {
        guard sesion.range(of: "^[0-9A-Fa-f-]{8,64}$", options: .regularExpression) != nil,
              let url = ruta(sesion, cwd: cwd),
              let atributos = try? FileManager.default.attributesOfItem(atPath: url.path)
        else { return .nada }
        let tam = (atributos[.size] as? NSNumber)?.uint64Value ?? 0
        let fecha = atributos[.modificationDate] as? Date ?? .distantPast
        let clave = esperando ? sesion + "|esperando" : sesion
        let idioma = Idioma.actual          // lo guardado trae el texto: vale solo en su idioma
        if let m = memoria[clave], m.tam == tam, m.fecha == fecha, m.idioma == idioma { return m.actividad }
        let actividad = leerFinal(url, tam: tam, esperando: esperando)
        memoria[clave] = (tam, fecha, idioma, actividad)
        return actividad
    }

    /// Olvida lo guardado de las sesiones que ya no trabajan.
    static func olvidar(salvo vivas: Set<String>) {
        let sesion = { (clave: String) in String(clave.split(separator: "|").first ?? "") }
        memoria = memoria.filter { vivas.contains(sesion($0.key)) }
        rutas = rutas.filter { vivas.contains($0.key) }
        sinArchivo = sinArchivo.filter { vivas.contains($0.key) }
    }

    static func ruta(_ sesion: String, cwd: String) -> URL? {
        if let u = rutas[sesion] { return u }
        if let t = sinArchivo[sesion], Date().timeIntervalSince(t) < 60 { return nil }
        let fm = FileManager.default
        let base = fm.homeDirectoryForCurrentUser.appendingPathComponent(".claude/projects", isDirectory: true)
        let archivo = sesion + ".jsonl"
        // Claude Code guarda cada conversación en una carpeta con el nombre de su carpeta de trabajo,
        // cambiando todo lo que no sea letra o número por «-».
        if !cwd.isEmpty {
            let carpeta = cwd.replacingOccurrences(of: "[^A-Za-z0-9]", with: "-", options: .regularExpression)
            let u = base.appendingPathComponent(carpeta, isDirectory: true).appendingPathComponent(archivo)
            if fm.fileExists(atPath: u.path) {
                rutas[sesion] = u
                return u
            }
        }
        // Si la sesión cambió de carpeta, su conversación sigue en la de antes: buscarla.
        for carpeta in (try? fm.contentsOfDirectory(atPath: base.path)) ?? [] {
            let u = base.appendingPathComponent(carpeta, isDirectory: true).appendingPathComponent(archivo)
            if fm.fileExists(atPath: u.path) {
                rutas[sesion] = u
                return u
            }
        }
        sinArchivo[sesion] = Date()
        return nil
    }

    /// Lee los últimos 256 KB y, si ahí no alcanza a haber ningún mensaje, los últimos 4 MB.
    private static func leerFinal(_ url: URL, tam: UInt64, esperando: Bool) -> Actividad {
        guard let f = try? FileHandle(forReadingFrom: url) else { return .nada }
        defer { try? f.close() }
        for trozo: UInt64 in [256 * 1024, 4 * 1024 * 1024] {
            let inicio = tam > trozo ? tam - trozo : 0
            guard (try? f.seek(toOffset: inicio)) != nil,
                  let datos = try? f.read(upToCount: Int(tam - inicio)) else { return .nada }
            var lineas = datos.split(separator: UInt8(ascii: "\n"))
            if inicio > 0, !lineas.isEmpty { lineas.removeFirst() }     // la primera puede venir cortada
            if let actividad = interpretar(lineas, esperando: esperando) { return actividad }
            if inicio == 0 { break }
        }
        return .nada
    }

    /// Recorre la conversación desde el final. Devuelve nil si no encontró ningún mensaje.
    /// (No es privada para poder probarla con conversaciones inventadas.)
    static func interpretar(_ lineas: [Data], esperando: Bool) -> Actividad? {
        var terminadas = Set<String>()      // herramientas que ya respondieron
        var porDefecto: Actividad?
        var revisados = 0
        for linea in lineas.reversed() {
            // Las entradas de mensajes llevan "type":"user" o "type":"assistant"; las demás se saltan sin leerlas.
            guard linea.range(of: Data("\"type\":\"user\"".utf8)) != nil
                    || linea.range(of: Data("\"type\":\"assistant\"".utf8)) != nil,
                  let o = (try? JSONSerialization.jsonObject(with: linea)) as? [String: Any],
                  let tipo = o["type"] as? String, tipo == "user" || tipo == "assistant",
                  (o["isSidechain"] as? Bool) != true,
                  let mensaje = o["message"] as? [String: Any]
            else { continue }
            revisados += 1
            if revisados > 80 { break }
            let partes = mensaje["content"] as? [[String: Any]] ?? []
            if tipo == "user" {
                let respuestas = partes.compactMap { p -> String? in
                    p["type"] as? String == "tool_result" ? p["tool_use_id"] as? String : nil
                }
                // Un mensaje tuyo: todo lo anterior ya terminó.
                if respuestas.isEmpty { return porDefecto ?? .pensando }
                terminadas.formUnion(respuestas)
                if porDefecto == nil { porDefecto = .pensando }
                continue
            }
            for parte in partes.reversed() {
                switch parte["type"] as? String {
                case "tool_use":
                    if let id = parte["id"] as? String, !terminadas.contains(id) {
                        return describir(parte, esperando: esperando)
                    }
                    if porDefecto == nil { porDefecto = .pensando }
                case "text":
                    return porDefecto ?? Actividad(texto: T("Escribiendo la respuesta", "Writing the reply"), tipo: "responder")
                case "thinking", "redacted_thinking":
                    return porDefecto ?? .pensando
                default:
                    break
                }
            }
        }
        return revisados > 0 ? (porDefecto ?? .nada) : nil
    }

    private static func describir(_ uso: [String: Any], esperando: Bool) -> Actividad {
        let nombre = uso["name"] as? String ?? ""
        if nombre == "AskUserQuestion" {
            return Actividad(texto: T("Te hizo una pregunta", "Asked you a question"), tipo: "preguntar")
        }
        if nombre == "ExitPlanMode" {
            return Actividad(texto: T("Quiere que apruebes un plan", "Wants you to approve a plan"), tipo: "preguntar")
        }
        let entrada = uso["input"] as? [String: Any] ?? [:]
        let ruta = (entrada["file_path"] as? String) ?? (entrada["notebook_path"] as? String) ?? ""
        let archivo = String((ruta as NSString).lastPathComponent.prefix(40))
        let (haciendo, hacer, tipo) = frases(nombre, archivo: archivo)
        return esperando ? Actividad(texto: T("Pide permiso para \(hacer)", "Wants permission to \(hacer)"), tipo: "permiso")
                         : Actividad(texto: haciendo, tipo: tipo)
    }

    /// Lo que hace la herramienta, en gerundio (trabajando) y en infinitivo (pidiendo permiso),
    /// y su tipo (ver `Actividad`).
    static func frases(_ nombre: String, archivo: String) -> (String, String, String) {
        let a = archivo.isEmpty ? T("un archivo", "a file") : archivo
        switch nombre {
        case "Read": return (T("Leyendo \(a)", "Reading \(a)"), T("leer \(a)", "read \(a)"), "leer")
        case "Edit", "MultiEdit", "NotebookEdit": return (T("Editando \(a)", "Editing \(a)"), T("editar \(a)", "edit \(a)"), "editar")
        case "Write": return (T("Escribiendo \(a)", "Writing \(a)"), T("escribir \(a)", "write \(a)"), "editar")
        case "Bash": return (T("Ejecutando un comando", "Running a command"), T("ejecutar un comando", "run a command"), "comando")
        case "Grep", "Glob", "LS": return (T("Buscando en los archivos", "Searching the files"), T("buscar en los archivos", "search the files"), "buscar")
        case "WebSearch": return (T("Buscando en internet", "Searching the web"), T("buscar en internet", "search the web"), "buscar")
        case "WebFetch": return (T("Leyendo una página web", "Reading a web page"), T("leer una página web", "read a web page"), "leer")
        case "Agent", "Task": return (T("Un agente está trabajando", "An agent is working"), T("usar un agente", "use an agent"), "agentes")
        case "Workflow": return (T("Coordinando varios agentes", "Coordinating several agents"), T("coordinar varios agentes", "coordinate several agents"), "agentes")
        case "Skill": return (T("Usando una habilidad", "Using a skill"), T("usar una habilidad", "use a skill"), "otro")
        case "ToolSearch": return (T("Preparando herramientas", "Getting tools ready"), T("preparar herramientas", "get tools ready"), "buscar")
        case "TodoWrite": return (T("Ordenando sus tareas", "Organizing its tasks"), T("ordenar sus tareas", "organize its tasks"), "ordenar")
        case "SendUserFile": return (T("Enviándote un archivo", "Sending you a file"), T("enviarte un archivo", "send you a file"), "entregar")
        case "Monitor": return (T("Vigilando un proceso", "Watching a process"), T("vigilar un proceso", "watch a process"), "otro")
        case "TaskStop": return (T("Deteniendo un proceso", "Stopping a process"), T("detener un proceso", "stop a process"), "otro")
        case "EnterPlanMode": return (T("Preparando un plan", "Preparing a plan"), T("preparar un plan", "prepare a plan"), "pensar")
        default: break
        }
        guard nombre.hasPrefix("mcp__") else { return (T("Trabajando", "Working"), T("continuar", "continue"), "otro") }
        let servidor = String(nombre.dropFirst(5)).components(separatedBy: "__").first?.lowercased() ?? ""
        if servidor.contains("browser") || servidor.contains("chrome") {
            return (T("Usando el navegador", "Using the browser"), T("usar el navegador", "use the browser"), "navegar")
        }
        if servidor.contains("computer-use") { return (T("Usando apps del Mac", "Using Mac apps"), T("usar apps del Mac", "use Mac apps"), "navegar") }
        if servidor.contains("simulator") {
            return (T("Usando el simulador de iPhone", "Using the iPhone simulator"), T("usar el simulador de iPhone", "use the iPhone simulator"), "navegar")
        }
        if servidor.contains("terminal") { return (T("Usando la terminal", "Using the terminal"), T("usar la terminal", "use the terminal"), "comando") }
        if servidor.contains("ccd_turn") { return (T("Ordenando sus tareas", "Organizing its tasks"), T("ordenar sus tareas", "organize its tasks"), "ordenar") }
        if servidor.hasPrefix("ccd_") { return (T("Organizando la sesión", "Organizing the session"), T("organizar la sesión", "organize the session"), "ordenar") }
        if servidor.contains("visualize") { return (T("Dibujando un gráfico", "Drawing a chart"), T("dibujar un gráfico", "draw a chart"), "editar") }
        if servidor.contains("artifacts") {
            return (T("Trabajando en un artefacto", "Working on an artifact"), T("trabajar en un artefacto", "work on an artifact"), "editar")
        }
        return (T("Usando un conector", "Using a connector"), T("usar un conector", "use a connector"), "otro")
    }
}
