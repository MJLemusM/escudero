import Foundation

/// La conversación de una sesión para la pestaña Claude: lo que escribiste, lo que contestó Claude
/// y, entre medio, cuántos pasos dio. De las herramientas solo se cuenta el tipo de paso: nunca lo
/// que leyeron, escribieron o devolvieron. Solo se lee mientras alguien mira esa pestaña, y el
/// servidor la manda solo por la conexión cifrada. Todo se llama desde la cola de Claude.
enum ConversacionesClaude {
    struct Lectura {
        var conversacion: ConversacionClaude
        var limite: (tipo: String, vuelve: Double)?     // último «llegaste al límite» que sigue vigente
    }

    private static let maxMensajes = 24
    private static let maxClaude = 1_500
    private static let maxTuyo = 600
    private static var memoria: (url: URL, tam: UInt64, fecha: Date, idioma: Idioma, lectura: Lectura)?

    static func leer(clave: String, cwd: String) -> Lectura? {
        guard SesionesClaude.claveValida(clave),
              let url = ActividadClaude.ruta(clave, cwd: cwd),
              let atributos = try? FileManager.default.attributesOfItem(atPath: url.path)
        else { return nil }
        let tam = (atributos[.size] as? NSNumber)?.uint64Value ?? 0
        let fecha = atributos[.modificationDate] as? Date ?? .distantPast
        let idioma = Idioma.actual
        if let m = memoria, m.url == url, m.tam == tam, m.fecha == fecha, m.idioma == idioma,
           m.lectura.conversacion.sesion == clave {
            return m.lectura
        }
        guard let lectura = leerFinal(url, tam: tam, clave: clave) else { return nil }
        memoria = (url, tam, fecha, idioma, lectura)
        return lectura
    }

    /// Lee el último medio mega y, si ahí casi no hay mensajes (respuestas de herramientas muy
    /// largas), los últimos 8 MB.
    private static func leerFinal(_ url: URL, tam: UInt64, clave: String) -> Lectura? {
        guard let f = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? f.close() }
        var ultima: Lectura?
        for trozo: UInt64 in [512 * 1024, 8 * 1024 * 1024] {
            let inicio = tam > trozo ? tam - trozo : 0
            guard (try? f.seek(toOffset: inicio)) != nil,
                  let datos = try? f.read(upToCount: Int(tam - inicio)) else { return ultima }
            var lineas = datos.split(separator: UInt8(ascii: "\n"))
            if inicio > 0, !lineas.isEmpty { lineas.removeFirst() }     // la primera puede venir cortada
            let lectura = interpretar(lineas, clave: clave, desdeElInicio: inicio == 0)
            ultima = lectura
            if lectura.conversacion.mensajes.count >= 6 || inicio == 0 { break }
        }
        return ultima
    }

    /// Recorre la conversación desde el final. (No es privada para probarla con conversaciones inventadas.)
    static func interpretar(_ lineas: [Data], clave: String, desdeElInicio: Bool) -> Lectura {
        var alReves: [MensajeClaude] = []       // del más nuevo al más viejo
        var pasos: [String: Int] = [:]              // pasos seguidos de Claude: se juntan en una línea
        var respondidas = Set<String>()             // herramientas que ya tienen respuesta
        var pendiente: MensajeClaude?               // pregunta o plan sin contestar
        var limite: (tipo: String, vuelve: Double)?
        var contestoDespues = false                 // hay una respuesta normal de Claude más nueva
        var antes = !desdeElInicio
        let ahora = Date().timeIntervalSince1970
        func cerrarPasos() {
            guard !pasos.isEmpty else { return }
            alReves.append(MensajeClaude(de: "pasos", texto: resumen(pasos)))
            pasos = [:]
        }
        for linea in lineas.reversed() {
            if alReves.count >= maxMensajes {
                antes = true
                break
            }
            // Solo entradas de mensajes, y nunca las enormes (suelen ser respuestas de herramientas).
            guard linea.count < 300_000,
                  linea.range(of: Data("\"user\"".utf8)) != nil || linea.range(of: Data("\"assistant\"".utf8)) != nil,
                  let o = (try? JSONSerialization.jsonObject(with: linea)) as? [String: Any],
                  let tipo = o["type"] as? String, tipo == "user" || tipo == "assistant",
                  (o["isSidechain"] as? Bool) != true
            else { continue }
            // Los avisos de error de la API no son texto de Claude. Si avisan que se llegó al límite
            // del plan, vale solo si Claude no volvió a contestar después.
            if o["isApiErrorMessage"] as? Bool == true {
                if limite == nil, !contestoDespues, let q = o["quotaLimits"] as? [String: Any],
                   q["status"] as? String == "rejected",
                   let vuelve = (q["resetsAt"] as? NSNumber)?.doubleValue, vuelve > ahora {
                    limite = (q["rateLimitType"] as? String ?? "", vuelve)
                }
                continue
            }
            if tipo == "assistant" { contestoDespues = true }
            if o["isMeta"] as? Bool == true || o["isCompactSummary"] as? Bool == true { continue }
            guard let mensaje = o["message"] as? [String: Any] else { continue }

            if tipo == "user" {
                if let texto = mensaje["content"] as? String {
                    guard let t = textoTuyo(texto) else { continue }
                    cerrarPasos()
                    alReves.append(MensajeClaude(de: "tu", texto: recortar(t, maxTuyo)))
                    continue
                }
                var respuestas = false, textos: [String] = [], imagenes = 0
                for parte in mensaje["content"] as? [[String: Any]] ?? [] {
                    switch parte["type"] as? String {
                    case "tool_result":
                        respuestas = true
                        if let id = parte["tool_use_id"] as? String { respondidas.insert(id) }
                    case "text":
                        if let t = (parte["text"] as? String).flatMap(textoTuyo) { textos.append(t) }
                    case "image":
                        imagenes += 1
                    default:
                        break
                    }
                }
                if respuestas { continue }
                var t = textos.joined(separator: "\n")
                if imagenes > 0 {
                    t = (imagenes == 1 ? T("[imagen]", "[image]") : T("[\(imagenes) imágenes]", "[\(imagenes) images]"))
                        + (t.isEmpty ? "" : " " + t)
                }
                guard !t.isEmpty else { continue }
                cerrarPasos()
                alReves.append(MensajeClaude(de: "tu", texto: recortar(t, maxTuyo)))
                continue
            }

            for parte in (mensaje["content"] as? [[String: Any]] ?? []).reversed() {
                switch parte["type"] as? String {
                case "text":
                    let t = (parte["text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !t.isEmpty else { continue }
                    cerrarPasos()
                    alReves.append(MensajeClaude(de: "claude", texto: recortar(t, maxClaude)))
                case "tool_use":
                    let nombre = parte["name"] as? String ?? ""
                    let id = parte["id"] as? String ?? ""
                    // Lo último que pasó: una pregunta o un plan que esperan tu respuesta.
                    if alReves.isEmpty, pasos.isEmpty, pendiente == nil, !respondidas.contains(id) {
                        if nombre == "AskUserQuestion" {
                            pendiente = pregunta(parte["input"] as? [String: Any])
                            continue
                        }
                        if nombre == "ExitPlanMode" {
                            pendiente = MensajeClaude(de: "pregunta", texto: T("Quiere que apruebes un plan.",
                                                                               "It wants you to approve a plan."))
                            continue
                        }
                    }
                    // Una pregunta o un plan ya contestados no son pasos de trabajo.
                    if nombre == "AskUserQuestion" || nombre == "ExitPlanMode" { continue }
                    let clase = ActividadClaude.frases(nombre, archivo: "").2
                    if clase != "ordenar" { pasos[clase, default: 0] += 1 }
                default:
                    break
                }
            }
        }
        cerrarPasos()
        if let pendiente { alReves.insert(pendiente, at: 0) }
        let conversacion = ConversacionClaude(sesion: clave, mensajes: alReves.reversed(), antes: antes)
        return Lectura(conversacion: conversacion, limite: limite)
    }

    private static let etiquetas = try? NSRegularExpression(pattern: "<([A-Za-z_-]+)[^>]*>[\\s\\S]*?</\\1>")

    /// Lo que escribiste, sin lo que agrega la app entre <etiquetas> (avisos internos, comandos,
    /// lo que pegaste): nil si no queda nada tuyo.
    private static func textoTuyo(_ crudo: String) -> String? {
        var t = crudo
        var pegado = false
        if t.contains("<"), let etiquetas {
            pegado = t.contains("<pasted_content")
            t = etiquetas.stringByReplacingMatches(in: t, range: NSRange(t.startIndex..., in: t), withTemplate: "")
        }
        t = t.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.hasPrefix("[Request interrupted by user") { return T("(detuviste a Claude)", "(you stopped Claude)") }
        if pegado { return T("[texto pegado]", "[pasted text]") + (t.isEmpty ? "" : " " + t) }
        return t.isEmpty ? nil : t
    }

    private static func recortar(_ t: String, _ maximo: Int) -> String {
        t.count <= maximo ? t : String(t.prefix(maximo)).trimmingCharacters(in: .whitespacesAndNewlines) + "…"
    }

    /// La pregunta que hizo Claude, con sus opciones («A · B · C»).
    private static func pregunta(_ entrada: [String: Any]?) -> MensajeClaude {
        let primera = (entrada?["questions"] as? [[String: Any]])?.first
        var texto = (primera?["question"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if texto.isEmpty { texto = T("Te hizo una pregunta.", "It asked you a question.") }
        let opciones = (primera?["options"] as? [[String: Any]] ?? []).compactMap { $0["label"] as? String }
        if !opciones.isEmpty { texto += "\n" + opciones.joined(separator: " · ") }
        return MensajeClaude(de: "pregunta", texto: recortar(texto, maxClaude))
    }

    /// «5 pasos: 2 lecturas · 2 ediciones · 1 comando».
    private static func resumen(_ pasos: [String: Int]) -> String {
        let nombres: [(String, String, String)] = [
            ("leer", T("lectura", "read"), T("lecturas", "reads")),
            ("editar", T("edición", "edit"), T("ediciones", "edits")),
            ("comando", T("comando", "command"), T("comandos", "commands")),
            ("buscar", T("búsqueda", "search"), T("búsquedas", "searches")),
            ("navegar", T("acción en apps", "app action"), T("acciones en apps", "app actions")),
            ("agentes", T("agente", "agent"), T("agentes", "agents")),
            ("entregar", T("archivo enviado", "file sent"), T("archivos enviados", "files sent")),
        ]
        var resto = pasos
        var partes: [String] = []
        for (clase, uno, varios) in nombres {
            guard let n = resto.removeValue(forKey: clase), n > 0 else { continue }
            partes.append("\(n) \(n == 1 ? uno : varios)")
        }
        let otros = resto.values.reduce(0, +)
        if otros > 0 { partes.append(T("\(otros) más", "\(otros) more")) }
        let total = pasos.values.reduce(0, +)
        return (total == 1 ? T("1 paso: ", "1 step: ") : T("\(total) pasos: ", "\(total) steps: ")) + partes.joined(separator: " · ")
    }
}
