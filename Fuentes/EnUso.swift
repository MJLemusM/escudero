import AppKit

/// ¿Estás usando el Mac? Sí, mientras tu sesión esté al frente, sin bloquear, con la pantalla
/// encendida y sin el protector de pantalla. El panel lo usa para mantener encendida la pantalla
/// del iPhone mientras trabajas y dejar que se apague sola cuando te vas.
/// Se usa desde el hilo principal.
final class MacEnUso {
    /// nil mientras lo usas; si no, por qué no (para el registro).
    private(set) var motivo: String?
    var enUso: Bool { motivo == nil }
    /// La pantalla está bloqueada (el motivo más fuerte: se revisa antes que los demás).
    var bloqueado: Bool { motivo == MacEnUso.bloqueo }
    var alCambiar: ((_ enUso: Bool, _ motivo: String?) -> Void)?
    /// Solo en modo prueba: un valor inventado en vez del real.
    enum Simulado { case enUso, sinUso, bloqueado }
    var simulado: Simulado? {
        didSet { revisar() }
    }
    static let bloqueo = "bloqueado"
    private var protector = false

    init() {
        let espacio = NSWorkspace.shared.notificationCenter
        for nombre in [NSWorkspace.screensDidSleepNotification, NSWorkspace.screensDidWakeNotification,
                       NSWorkspace.sessionDidResignActiveNotification, NSWorkspace.sessionDidBecomeActiveNotification,
                       NSWorkspace.didWakeNotification] {
            espacio.addObserver(self, selector: #selector(aviso(_:)), name: nombre, object: nil)
        }
        let sistema = DistributedNotificationCenter.default()
        sistema.addObserver(self, selector: #selector(aviso(_:)),
                            name: Notification.Name("com.apple.screenIsLocked"), object: nil)
        sistema.addObserver(self, selector: #selector(desbloqueado(_:)),
                            name: Notification.Name("com.apple.screenIsUnlocked"), object: nil)
        sistema.addObserver(self, selector: #selector(protectorEmpieza(_:)),
                            name: Notification.Name("com.apple.screensaver.didstart"), object: nil)
        sistema.addObserver(self, selector: #selector(protectorTermina(_:)),
                            name: Notification.Name("com.apple.screensaver.didstop"), object: nil)
        motivo = calcular()
    }

    @objc private func aviso(_ n: Notification) { revisar() }
    @objc private func protectorEmpieza(_ n: Notification) { protector = true; revisar() }
    @objc private func protectorTermina(_ n: Notification) { protector = false; revisar() }

    /// Al desbloquear, el protector de pantalla ya terminó (por si se perdió ese aviso).
    @objc private func desbloqueado(_ n: Notification) {
        protector = false
        revisar()
    }

    /// Los avisos de macOS llegan al momento; además se revisa cada segundo, por si se pierde uno.
    func revisar() {
        let nuevo = calcular()
        guard nuevo != motivo else { return }
        motivo = nuevo
        alCambiar?(nuevo == nil, nuevo)
    }

    private func calcular() -> String? {
        switch simulado {
        case .enUso?: return nil
        case .sinUso?: return "simulado en la prueba"
        case .bloqueado?: return MacEnUso.bloqueo
        case nil: break
        }
        let sesion = CGSessionCopyCurrentDictionary() as? [String: Any] ?? [:]
        // macOS agrega la marca de bloqueo solo mientras la pantalla está bloqueada.
        if (sesion["CGSSessionScreenIsLocked"] as? NSNumber)?.boolValue == true { return MacEnUso.bloqueo }
        if (sesion["kCGSSessionOnConsoleKey"] as? NSNumber)?.boolValue == false { return "otra sesión al frente" }
        if CGDisplayIsAsleep(CGMainDisplayID()) != 0 { return "pantalla apagada" }
        if protector { return "protector de pantalla" }
        return nil
    }
}
