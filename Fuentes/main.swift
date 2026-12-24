import AppKit
import SystemConfiguration

// Opción vieja de la línea de estado de Claude Code (se quitó el 13-12-2026 junto con las barras de
// uso). Si algo todavía la llama, salir callado en vez de abrir una segunda Botonera.
if CommandLine.arguments.contains("--uso-claude") { exit(0) }

let opciones = Opciones(argumentos: CommandLine.arguments)
Idioma.preparar(dirDatos: opciones.datos, forzado: opciones.idioma)

// Abrir la Botonera sola al iniciar sesión en el Mac (ítem de inicio de macOS). Hay que correrlo
// desde la app instalada: macOS registra la app desde la que se llama.
//   ~/Applications/Botonera.app/Contents/MacOS/Botonera --iniciar-sesion si|no|estado
if let i = CommandLine.arguments.firstIndex(of: "--iniciar-sesion") {
    exit(InicioSesion.desdeTerminal(i + 1 < CommandLine.arguments.count ? CommandLine.arguments[i + 1] : "estado"))
}

// Revisión sin abrir nada: dice qué direcciones atendería el servidor.
//   Botonera --revisar-red 192.168.1.50 8.8.8.8
if let i = CommandLine.arguments.firstIndex(of: "--revisar-red") {
    for texto in CommandLine.arguments[(i + 1)...] {
        var direccion = in_addr()
        guard inet_pton(AF_INET, texto, &direccion) == 1 else {
            print("\(texto): no es una dirección IPv4")
            continue
        }
        print("\(texto): \(RedLocal.permitida(direccion) ? "atiende" : "rechaza")")
    }
    exit(0)
}

// Revisa que los guiones de AppleScript compilan. No envía nada a las apps.
if CommandLine.arguments.contains("--revisar-guiones") {
    var fallas = 0
    for (nombre, fuente) in Guiones.todos() {
        var error: NSDictionary?
        if let guion = NSAppleScript(source: fuente), guion.compileAndReturnError(&error) {
            print("\(nombre): compila")
        } else {
            fallas += 1
            print("\(nombre): NO COMPILA: \(error?[NSAppleScript.errorMessage] ?? "?")")
        }
    }
    exit(fallas == 0 ? 0 : 1)
}

// Dibuja la ventana de emparejar en PNG y lee su QR de vuelta (para revisar que la cámara lo entienda).
//   Botonera --captura-emparejar /carpeta [--idioma es|en]
if let i = CommandLine.arguments.firstIndex(of: "--captura-emparejar"), i + 1 < CommandLine.arguments.count {
    _ = NSApplication.shared
    let carpeta = URL(fileURLWithPath: CommandLine.arguments[i + 1], isDirectory: true)
    let anfitrion = (SCDynamicStoreCopyLocalHostName(nil) as String?) ?? "Mac"
    let http = "http://\(anfitrion).local:8090"
    var fallas = 0
    for (nombre, oscura, listo) in [("emparejar", false, false), ("emparejar-oscura", true, false),
                                    ("emparejar-listo", false, true)] {
        let v = VentanaEmparejar(manual: http + "/cifrado", enlaceQR: { "\(http)/cifrado#c=\($0)" })
        v.actualizar(codigo: "482913")
        if listo { v.mostrarListo() }
        let url = carpeta.appendingPathComponent(nombre + ".png")
        if v.guardarImagen(en: url, oscura: oscura) {
            print(url.path + " · QR: " + (CodigoQR.leer(url).first ?? "(no se lee)"))
        } else {
            fallas += 1
            print("\(nombre): no se pudo dibujar")
        }
    }
    exit(fallas == 0 ? 0 : 1)
}

// Dibuja la ventana de opciones en PNG, sin mostrar nada en pantalla (para revisar cómo se ve).
//   Botonera --captura-opciones /carpeta [--idioma es|en]
if let i = CommandLine.arguments.firstIndex(of: "--captura-opciones"), i + 1 < CommandLine.arguments.count {
    _ = NSApplication.shared
    let carpeta = URL(fileURLWithPath: CommandLine.arguments[i + 1], isDirectory: true)
    let anfitrion = (SCDynamicStoreCopyLocalHostName(nil) as String?) ?? "Mac"
    let huella = "3F A2 91 0C 55 E7 12 9B 4D 08 C1 7A 2E 90 B3 66 11 F4 5C 88 0A 9D E2 37 41 6B CC 02 98 5E A7 13"
    let http = "http://\(anfitrion).local:8090", https = "https://\(anfitrion).local:8443"
    let iphone13 = ["iPhone (iOS 26.1)"]
    let ocupado = T("el puerto 8443 está ocupado", "port 8443 is in use")
    let casos: [(nombre: String, iphones: Int, acceso: Bool, oscura: Bool, cifrado: VentanaOpciones.Cifrado,
                 desbloqueo: VentanaOpciones.Desbloqueo)] = [
        ("opciones", 1, true, false, .init(listo: true, solo: false, huella: huella, direccion: http), .init()),
        ("opciones-cifrada", 1, true, false, .init(listo: true, solo: true, huella: huella, direccion: https),
         .init(activo: true, iphones: iphone13)),
        ("opciones-esperando", 1, true, false, .init(listo: true, solo: true, huella: huella, direccion: https),
         .init(activo: true, esperando: true)),
        ("opciones-sinllave", 1, true, false, .init(listo: true, solo: true, huella: huella, direccion: https),
         .init(activo: true)),
        ("opciones-sinpermiso", 0, false, false, .init(listo: false, error: ocupado, direccion: http),
         .init()),
        ("opciones-oscura", 2, false, true, .init(listo: false, solo: true, huella: huella, error: ocupado, direccion: https),
         .init(activo: true, iphones: iphone13 + ["iPad (iOS 26.1)"],
               aviso: T("Se actualizó Escudero: vuelve a guardar la contraseña para seguir usándolo.",
                        "Escudero was updated: save the password again to keep using this."), hayQueGuardar: true))]
    var fallas = 0
    for c in casos {
        let v = VentanaOpciones(direccion: http)
        v.refrescar(emparejados: c.iphones, accesibilidad: c.acceso, cifrado: c.cifrado,
                    inicioActivo: c.nombre == "opciones" || c.nombre == "opciones-cifrada",
                    avisoInicio: c.oscura ? Textos.faltaAprobarInicio : "",
                    desbloqueo: c.desbloqueo)
        let url = carpeta.appendingPathComponent(c.nombre + ".png")
        if v.guardarImagen(en: url, oscura: c.oscura) {
            print(url.path)
        } else {
            fallas += 1
            print("\(c.nombre): no se pudo dibujar")
        }
    }
    exit(fallas == 0 ? 0 : 1)
}

let aplicacion = NSApplication.shared
let delegado = Delegado(opciones: opciones)
aplicacion.delegate = delegado
aplicacion.setActivationPolicy(.accessory)
aplicacion.run()
