import Foundation
import ServiceManagement

/// Abrir Escudero solo al iniciar sesión en el Mac. Es un ítem de inicio de macOS (aparece en
/// Configuración del Sistema › General › Ítems de inicio) y se maneja con SMAppService. Se activa
/// o se quita desde el menú de la hojita, la ventana de opciones o, en la Terminal, con
/// `Botonera --iniciar-sesion si|no|estado` (desde la app instalada, no desde una copia).
enum InicioSesion {
    static var activo: Bool { SMAppService.mainApp.status == .enabled }

    /// Si está activo y, si macOS espera tu aprobación, qué hacer (de una sola consulta).
    static func leer() -> (activo: Bool, aviso: String) {
        let estado = SMAppService.mainApp.status
        return (estado == .enabled,
                estado == .requiresApproval
                    ? "Falta aprobarla en Configuración del Sistema › General › Ítems de inicio." : "")
    }

    static var descripcion: String {
        switch SMAppService.mainApp.status {
        case .enabled: return "Escudero se abre solo al iniciar sesión en el Mac."
        case .requiresApproval: return "Falta aprobarla en Configuración del Sistema › General › Ítems de inicio."
        // .notFound también es lo que dice macOS de una app que nunca se ha registrado.
        case .notRegistered, .notFound: return "Escudero no se abre solo al iniciar sesión."
        @unknown default: return "No sé si Escudero se abre solo al iniciar sesión."
        }
    }

    /// Activa o quita el ítem de inicio. Devuelve el error, si hubo.
    static func cambiar(a activar: Bool) -> String? {
        let servicio = SMAppService.mainApp
        switch (activar, servicio.status) {
        case (true, .enabled), (false, .notRegistered), (false, .notFound): return nil
        default: break
        }
        do {
            if activar { try servicio.register() } else { try servicio.unregister() }
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    /// `Botonera --iniciar-sesion si|no|estado`. Devuelve el código de salida.
    static func desdeTerminal(_ pedido: String) -> Int32 {
        let activar: Bool?
        switch pedido.lowercased() {
        case "si", "sí": activar = true
        case "no": activar = false
        case "estado": activar = nil
        default:
            print("Uso: Botonera --iniciar-sesion si|no|estado")
            return 2
        }
        if let activar, let error = cambiar(a: activar) {
            print("No pude \(activar ? "activarlo" : "quitarlo"): \(error)")
            return 1
        }
        print(descripcion)
        return 0
    }

    /// Cuándo entraste al Mac: la sesión de la pantalla («console»), según utmpx. nil si no se sabe.
    static func inicioDeLaSesion() -> Date? {
        setutxent()
        defer { endutxent() }
        var ultima: Date?
        while let registro = getutxent() {
            let r = registro.pointee
            guard Int32(r.ut_type) == USER_PROCESS else { continue }
            let linea = withUnsafeBytes(of: r.ut_line) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
            guard linea == "console" else { continue }
            let fecha = Date(timeIntervalSince1970: TimeInterval(r.ut_tv.tv_sec))
            if ultima.map({ fecha > $0 }) ?? true { ultima = fecha }
        }
        return ultima
    }
}
