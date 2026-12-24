// Desbloquear el Mac desde el iPhone, con Face ID (13-12-2026).
//
// Historia: la primera versión (mediodía del 13-12) funcionó en macOS 27, pero el panel lo pedía
// solo al volver a verse, sin huella, porque el iPhone 6 (iOS 12) no puede pedir Face ID ni Touch ID
// a una página web. Se apagó hasta tener un iPhone con Face ID. Ahora el iPhone firma con su llave
// de acceso (WebAuthn, ver LlavesFaceID.swift) y recién con esa firma comprobada se escribe la
// contraseña. Lo aprendido en la primera versión sigue valiendo:
//  (1) el bloqueo debe ser ANTERIOR al gesto: un pedido automático desbloqueó el Mac 2 s después de
//      bloquearlo (ahora hace falta tocar «Desbloquear el Mac» y Face ID, y los desafíos pedidos
//      antes del bloqueo no sirven);
//  (2) la firma local no tiene team id, así que el llavero ata el ítem al cdhash exacto y después de
//      cada recompilación hay que volver a guardar la contraseña (revisarLlavero lo detecta sin
//      mostrar preguntas).

import AppKit
import IOKit.pwr_mgt
import OpenDirectory
import Security

/// Escribe tu contraseña en la pantalla de bloqueo, como hacen BLEUnlock y otras apps (por eso
/// necesita el permiso de Accesibilidad). Solo se llama después de comprobar la firma de Face ID.
///
/// La contraseña la escribes tú una vez en el Mac (opciones › Desbloquear el Mac) y queda en el
/// llavero de tu sesión: nunca va al registro, al panel ni a la red. Antes de escribirla se comprueba
/// que siga siendo la tuya, para no escribir una contraseña vieja en la pantalla de bloqueo.
///
/// La firma local no tiene «team id», así que el llavero entrega la contraseña solo a esta
/// compilación exacta: después de actualizar Escudero hay que volver a guardarla. Al abrirse,
/// Escudero lo revisa y lo avisa en las opciones (sin que el llavero pregunte nada).
/// En modo prueba no toca el llavero ni escribe nada: guarda la contraseña en memoria y finge el desbloqueo.
final class Desbloqueo {
    enum Respuesta {
        case enMarcha(String)
        case rechazo(String, estado: Int)
    }

    static let maxFallos = 3

    private let prueba: Bool
    private let servicio = "local.botonera.desbloqueo"
    private let cuenta = NSUserName()
    private let cola = DispatchQueue(label: "local.botonera.desbloqueo")
    private let candado = NSLock()
    private var _activo = false
    private var ocupado = false
    private var ultimo = Date.distantPast
    private var fallos = 0                  // intentos seguidos que no desbloquearon el Mac
    private var llaveroPide = false         // el llavero no entrega la contraseña sin preguntar
    private var clavePrueba: Data?          // solo en modo prueba: nunca va al llavero

    /// Avisa en el hilo principal cuando se activa, se apaga o cambia el aviso de las opciones.
    var alCambiar: (() -> Void)?
    /// ¿La pantalla está bloqueada? Se llama fuera del hilo principal. En prueba la cambia el Mando.
    var estaBloqueado: () -> Bool = { Desbloqueo.pantallaBloqueada() }
    /// Solo en prueba: «desbloquea» el Mac simulado.
    var fingirDesbloqueo: (() -> Void)?

    init(prueba: Bool) {
        self.prueba = prueba
        _activo = prueba ? false : hayContrasena()
    }

    /// Hay contraseña guardada.
    var activo: Bool {
        candado.lock()
        defer { candado.unlock() }
        return _activo
    }

    /// Después de actualizar Escudero, o tras tres intentos fallidos, hay que volver a guardarla.
    var hayQueGuardar: Bool {
        candado.lock()
        defer { candado.unlock() }
        return _activo && (llaveroPide || fallos >= Desbloqueo.maxFallos)
    }

    /// Lo que las opciones muestran en naranjo ("" si nada).
    var aviso: String {
        guard activo else { return "" }
        if !prueba && !AXIsProcessTrusted() {
            return T("Necesita el permiso de Accesibilidad (más arriba) para escribir la contraseña.",
                     "It needs the Accessibility permission (above) to type the password.")
        }
        candado.lock()
        defer { candado.unlock() }
        if llaveroPide {
            return T("Se actualizó Escudero: vuelve a guardar la contraseña para seguir usándolo.",
                     "Escudero was updated: save the password again to keep using this.")
        }
        if fallos >= Desbloqueo.maxFallos {
            return T("En pausa: \(Desbloqueo.maxFallos) intentos seguidos no desbloquearon el Mac "
                        + "(¿cambiaste la contraseña?). Vuelve a guardarla para reanudar.",
                     "Paused: \(Desbloqueo.maxFallos) attempts in a row didn’t unlock the Mac "
                        + "(did you change your password?). Save it again to resume.")
        }
        return ""
    }

    // MARK: La contraseña (desde el hilo principal)

    /// Comprueba que sea la contraseña de tu sesión y la guarda en el llavero.
    /// Devuelve el problema para mostrar, o nil si quedó guardada.
    func activar(con clave: String) -> String? {
        guard !clave.isEmpty else { return T("No escribiste la contraseña.", "You didn’t type the password.") }
        if prueba {
            candado.lock()
            clavePrueba = Data(clave.utf8)
            candado.unlock()
            cambiar(true)
            return nil
        }
        switch Desbloqueo.comprobar(clave) {
        case .correcta: break
        case .incorrecta: 
            return T("Esa no es la contraseña de tu sesión en este Mac.", "That’s not your login password on this Mac.")
        case .noSe(let motivo): 
            return T("No pude comprobar la contraseña (\(motivo)).", "Couldn’t check the password (\(motivo)).")
        }
        SecItemDelete(consulta as CFDictionary)
        var q = consulta
        q[kSecValueData as String] = Data(clave.utf8)
        q[kSecAttrLabel as String] = T("Escudero: desbloquear el Mac", "Escudero: unlock the Mac")
        q[kSecAttrDescription as String] = T("contraseña de la sesión", "login password")
        q[kSecAttrComment as String] = T(
            "Escudero la escribe en la pantalla de bloqueo cuando el iPhone emparejado lo pide con Face ID.",
            "Escudero types it on the lock screen when the paired iPhone asks for it with Face ID.")
        let r = SecItemAdd(q as CFDictionary, nil)
        guard r == errSecSuccess else {
            return T("No pude guardarla en el llavero (\(Desbloqueo.texto(r))).",
                     "Couldn’t save it in the keychain (\(Desbloqueo.texto(r))).")
        }
        cambiar(true)
        return nil
    }

    /// Borra la contraseña del llavero.
    func desactivar() {
        if prueba {
            candado.lock()
            clavePrueba = nil
            candado.unlock()
        } else {
            SecItemDelete(consulta as CFDictionary)
        }
        cambiar(false)
    }

    private func cambiar(_ activo: Bool) {
        candado.lock()
        _activo = activo
        fallos = 0
        llaveroPide = false
        candado.unlock()
        alCambiar?()
    }

    /// Al abrir Escudero: ¿el llavero todavía le entrega la contraseña sin preguntar?
    /// (Después de actualizarlo, no.) Así el aviso sale en las opciones antes de que haga falta.
    func revisarLlavero() {
        guard activo, !prueba else { return }
        cola.asyncAfter(deadline: .now() + 3) {
            guard case .pidePermiso = self.leerContrasena() else { return }
            self.marcarLlaveroPide()
            Registro.anotar("Desbloquear con Face ID: después de actualizar Escudero hay que volver a guardar "
                + "la contraseña (opciones › Desbloquear el Mac).")
        }
    }

    private func marcarLlaveroPide() {
        candado.lock()
        llaveroPide = true
        candado.unlock()
        DispatchQueue.main.async { self.alCambiar?() }
    }

    // MARK: El pedido del iPhone (hilos del servidor, después de comprobar Face ID)

    /// Por qué no se podría desbloquear ahora (nil si se puede). No cambia nada. Con `alPedir`
    /// además revisa que no haya un desbloqueo en marcha ni uno recién hecho (para pedir el desafío
    /// eso no importa: el iPhone lo prepara antes de que lo toques).
    func problema(alPedir: Bool = true) -> (texto: String, estado: Int)? {
        guard activo else {
            return (T("El desbloqueo con Face ID está apagado: se activa en Escudero, en el Mac.",
                      "Unlocking with Face ID is off: turn it on in Escudero, on the Mac."), 403)
        }
        guard prueba || AXIsProcessTrusted() else { return (Textos.sinAccesibilidad, 409) }
        guard estaBloqueado() else { return (T("El Mac no está bloqueado.", "The Mac isn’t locked."), 409) }
        candado.lock()
        defer { candado.unlock() }
        if llaveroPide {
            return (T("Se actualizó Escudero: en el Mac, vuelve a guardar la contraseña (opciones › Desbloquear el Mac).",
                      "Escudero was updated: on the Mac, save the password again (options › Unlock the Mac)."), 409)
        }
        if fallos >= Desbloqueo.maxFallos {
            return (T("Desbloqueo en pausa: \(Desbloqueo.maxFallos) intentos seguidos no funcionaron. Revisa Escudero en el Mac.",
                      "Unlocking is paused: \(Desbloqueo.maxFallos) attempts in a row didn’t work. Check Escudero on the Mac."), 409)
        }
        guard alPedir else { return nil }
        if ocupado { return (T("Ya lo estoy desbloqueando.", "Already unlocking it."), 409) }
        if Date().timeIntervalSince(ultimo) < 8 { return (T("Espera unos segundos.", "Wait a few seconds."), 429) }
        return nil
    }

    func pedir(desde quien: String) -> Respuesta {
        if let p = problema() { return .rechazo(p.texto, estado: p.estado) }
        candado.lock()
        defer { candado.unlock() }
        // Otro pedido pudo ganar entre problema() y aquí.
        if ocupado || Date().timeIntervalSince(ultimo) < 8 {
            return .rechazo(T("Ya lo estoy desbloqueando.", "Already unlocking it."), estado: 409)
        }
        ocupado = true
        ultimo = Date()
        cola.async { self.desbloquear(quien: quien) }
        return .enMarcha(T("Desbloqueando el Mac…", "Unlocking the Mac…"))
    }

    private func desbloquear(quien: String) {
        defer {
            candado.lock()
            ocupado = false
            candado.unlock()
        }
        let datos: Data
        switch leerContrasena() {
        case .bien(let d):
            datos = d
        case .pidePermiso:
            marcarLlaveroPide()
            Registro.anotar("Desbloqueo pedido desde \(quien), pero el llavero no entrega la contraseña sin preguntar "
                + "(¿se actualizó Escudero?). Vuelve a guardarla en las opciones.")
            return
        case .noEsta where !hayContrasena():
            Registro.anotar("Desbloqueo pedido desde \(quien), pero la contraseña ya no está en el llavero: lo apagué.")
            DispatchQueue.main.async { self.desactivar() }
            return
        case .noEsta:
            Registro.anotar("Desbloqueo pedido desde \(quien), pero no pude leer la contraseña del llavero.")
            return
        case .falla(let motivo):
            Registro.anotar("Desbloqueo pedido desde \(quien), pero no pude leer la contraseña del llavero (\(motivo)).")
            return
        }
        var asercion: IOPMAssertionID = 0
        if prueba {
            Registro.anotar("Desbloqueo pedido desde \(quien) (prueba: no escribo nada).")
            fingirDesbloqueo?()
        } else {
            let clave = String(decoding: datos, as: UTF8.self)
            guard case .correcta = Desbloqueo.comprobar(clave) else {
                Registro.anotar("Desbloqueo pedido desde \(quien), pero la contraseña guardada ya no es la de tu sesión "
                    + "(¿la cambiaste?): lo apagué. Vuelve a activarlo en las opciones.")
                DispatchQueue.main.async { self.desactivar() }
                return
            }
            asercion = Desbloqueo.despertarPantalla()
            // Mientras se encendía la pantalla pudiste desbloquearlo a mano: entonces no se escribe nada.
            guard estaBloqueado() else {
                if asercion != 0 { IOPMAssertionRelease(asercion) }
                Registro.anotar("Desbloqueo pedido desde \(quien): el Mac ya estaba desbloqueado, no escribí nada.")
                return
            }
            Registro.anotar("Desbloqueo pedido desde \(quien): escribo la contraseña en la pantalla de bloqueo.")
            if !escribir(clave) {
                Registro.anotar("Dejé de escribir: el Mac se desbloqueó por otro lado a mitad de camino.")
            }
        }
        // Se da por desbloqueado cuando macOS quita la marca de bloqueo (hasta 8 segundos).
        var abierto = false
        for _ in 0..<40 {
            if !estaBloqueado() { abierto = true; break }
            Thread.sleep(forTimeInterval: 0.2)
        }
        if asercion != 0 { IOPMAssertionRelease(asercion) }
        candado.lock()
        fallos = abierto ? 0 : fallos + 1
        let n = fallos
        candado.unlock()
        if abierto {
            Registro.anotar("Mac desbloqueado desde el iPhone (\(quien))" + (prueba ? ", simulado." : "."))
        } else {
            Registro.anotar("El Mac no se desbloqueó (intento \(n) de \(Desbloqueo.maxFallos))"
                + (n >= Desbloqueo.maxFallos ? ": queda en pausa hasta que vuelvas a guardar la contraseña." : "."))
            DispatchQueue.main.async { self.alCambiar?() }
        }
    }

    // MARK: Pantalla y teclado

    /// macOS agrega esta marca a la sesión solo mientras la pantalla está bloqueada.
    static func pantallaBloqueada() -> Bool {
        let sesion = CGSessionCopyCurrentDictionary() as? [String: Any] ?? [:]
        return (sesion["CGSSessionScreenIsLocked"] as? NSNumber)?.boolValue == true
    }

    /// Enciende la pantalla (como si tocaras el teclado) y espera a que la de bloqueo esté lista.
    private static func despertarPantalla() -> IOPMAssertionID {
        let pantalla = CGMainDisplayID()
        let dormida = CGDisplayIsAsleep(pantalla) != 0
        var asercion: IOPMAssertionID = 0
        IOPMAssertionDeclareUserActivity("Escudero: desbloquear el Mac" as CFString, kIOPMUserActiveLocal, &asercion)
        var espera = 0
        while CGDisplayIsAsleep(pantalla) != 0 && espera < 40 {
            Thread.sleep(forTimeInterval: 0.1)
            espera += 1
        }
        // Recién encendida, la pantalla de bloqueo tarda un poco en estar lista para escribir.
        Thread.sleep(forTimeInterval: dormida ? 1.5 : 0.5)
        // Una tecla que no escribe nada (mayúsculas) quita el protector de pantalla, si está,
        // y deja a la vista el campo de la contraseña.
        let fuente = CGEventSource(stateID: .hidSystemState)
        for abajo in [true, false] {
            CGEvent(keyboardEventSource: fuente, virtualKey: 0x38, keyDown: abajo)?.post(tap: .cghidEventTap)
        }
        Thread.sleep(forTimeInterval: 0.7)
        return asercion
    }

    /// Escribe la contraseña letra por letra (sin depender de la distribución del teclado) y pulsa ↩.
    /// Antes de cada letra revisa que el Mac siga bloqueado: si no, para sin pulsar ↩, para no
    /// escribir la contraseña en otra app. Devuelve false si paró.
    private func escribir(_ clave: String) -> Bool {
        let fuente = CGEventSource(stateID: .hidSystemState)
        for escalar in clave.unicodeScalars {
            guard estaBloqueado() else { return false }
            var unidades = Array(String(escalar).utf16)
            if let e = CGEvent(keyboardEventSource: fuente, virtualKey: 0, keyDown: true) {
                e.flags = []
                e.keyboardSetUnicodeString(stringLength: unidades.count, unicodeString: unidades)
                e.post(tap: .cghidEventTap)
            }
            if let e = CGEvent(keyboardEventSource: fuente, virtualKey: 0, keyDown: false) {
                e.flags = []
                e.post(tap: .cghidEventTap)
            }
            for i in unidades.indices { unidades[i] = 0 }
            Thread.sleep(forTimeInterval: 0.015)
        }
        Thread.sleep(forTimeInterval: 0.1)
        guard estaBloqueado() else { return false }
        for abajo in [true, false] {
            CGEvent(keyboardEventSource: fuente, virtualKey: 0x24, keyDown: abajo)?.post(tap: .cghidEventTap)
        }
        return true
    }

    // MARK: Comprobar la contraseña (Open Directory, sin abrir nada)

    enum Comprobacion { case correcta, incorrecta, noSe(String) }

    static func comprobar(_ clave: String) -> Comprobacion {
        let registro: ODRecord
        do {
            let nodo = try ODNode(session: ODSession.default(), type: ODNodeType(kODNodeTypeLocalNodes))
            registro = try nodo.record(withRecordType: kODRecordTypeUsers, name: NSUserName(), attributes: nil)
        } catch {
            return .noSe(T("no encontré tu cuenta", "couldn’t find your account") + ": \(error.localizedDescription)")
        }
        do {
            try registro.verifyPassword(clave)
            return .correcta
        } catch {
            return .incorrecta
        }
    }

    // MARK: Llavero (en prueba, la memoria)

    private var consulta: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: servicio,
         kSecAttrAccount as String: cuenta]
    }

    /// Solo mira si el ítem existe (no lee la contraseña, así que el llavero nunca pregunta).
    private func hayContrasena() -> Bool {
        if prueba {
            candado.lock()
            defer { candado.unlock() }
            return clavePrueba != nil
        }
        var q = consulta
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        q[kSecReturnAttributes as String] = true
        return SecItemCopyMatching(q as CFDictionary, nil) == errSecSuccess
    }

    private enum Lectura { case bien(Data), noEsta, pidePermiso, falla(String) }

    /// Lee la contraseña sin que el llavero muestre nada: con el Mac bloqueado nadie podría
    /// contestarle. Si igual se quedara esperando, a los 4 segundos se da por perdida.
    private func leerContrasena() -> Lectura {
        if prueba {
            candado.lock()
            defer { candado.unlock() }
            return clavePrueba.map { .bien($0) } ?? .noEsta
        }
        final class Caja: @unchecked Sendable { var lectura = Lectura.pidePermiso }
        let caja = Caja()
        let listo = DispatchSemaphore(value: 0)
        var q = consulta
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        q[kSecReturnData as String] = true
        let pedido = q
        DispatchQueue.global(qos: .userInitiated).async {
            var r: CFTypeRef?
            let estado = Desbloqueo.sinPreguntar { SecItemCopyMatching(pedido as CFDictionary, &r) }
            switch estado {
            case errSecSuccess:
                caja.lectura = (r as? Data).map { .bien($0) } ?? .falla("vino vacía")
            case errSecItemNotFound:
                caja.lectura = .noEsta
            case errSecInteractionNotAllowed, errSecAuthFailed, errSecInteractionRequired:
                caja.lectura = .pidePermiso
            default:
                caja.lectura = .falla(Desbloqueo.texto(estado))
            }
            listo.signal()
        }
        guard listo.wait(timeout: .now() + 4) == .success else { return .pidePermiso }
        return caja.lectura
    }

    /// Mientras corre `hacer`, el llavero no puede mostrar preguntas: si necesitara una, falla con
    /// errSecInteractionNotAllowed. La opción vale para todo el proceso (es la forma que tiene el
    /// llavero de la sesión), por eso se cuenta quién la pidió y se devuelve al terminar el último.
    private static let candadoPreguntas = NSLock()
    private static var sinPreguntas = 0

    private static func sinPreguntar(_ hacer: () -> OSStatus) -> OSStatus {
        candadoPreguntas.lock()
        sinPreguntas += 1
        if sinPreguntas == 1 { SecKeychainSetUserInteractionAllowed(false) }
        candadoPreguntas.unlock()
        defer {
            candadoPreguntas.lock()
            sinPreguntas -= 1
            if sinPreguntas == 0 { SecKeychainSetUserInteractionAllowed(true) }
            candadoPreguntas.unlock()
        }
        return hacer()
    }

    private static func texto(_ estado: OSStatus) -> String {
        (SecCopyErrorMessageString(estado, nil) as String?) ?? "error \(estado)"
    }
}
