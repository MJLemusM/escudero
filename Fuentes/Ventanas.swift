import AppKit
import ApplicationServices

/// Acomoda la ventana de la app que está al frente desde la pestaña Mac: mitades, cuartos,
/// llenar, centrar, otra pantalla, minimizar y pantalla completa. Usa el permiso de
/// Accesibilidad (no envía teclas) y recuerda cómo estaba cada ventana para «Deshacer».
/// Todo en el hilo principal.
final class Ventanas {
    /// Lo que hace cada botón (`ventana.<nombre>`), para el aviso del panel.
    static func lugar(_ accion: String) -> String? {
        switch accion {
        case "izquierda": return T("a la mitad izquierda", "on the left half")
        case "derecha": return T("a la mitad derecha", "on the right half")
        case "llenar": return T("llenando la pantalla", "filling the screen")
        case "arriba_izq": return T("arriba a la izquierda", "at the top left")
        case "arriba_der": return T("arriba a la derecha", "at the top right")
        case "abajo_izq": return T("abajo a la izquierda", "at the bottom left")
        case "abajo_der": return T("abajo a la derecha", "at the bottom right")
        case "centrar": return T("al centro", "in the center")
        case "pantalla": return T("en la otra pantalla", "on the other display")
        case "minimizar": return T("minimizada", "minimized")
        case "completa": return T("en pantalla completa", "in full screen")
        case "deshacer": return T("como estaba", "as it was")
        default: return nil
        }
    }

    private struct Antes {
        let ventana: AXUIElement
        let nombre: String
        var marco: CGRect?          // dónde estaba
        var completa: Bool?         // si estaba en pantalla completa (cuando se cambió eso)
        // sin marco ni completa: la Botonera la minimizó
    }
    private var historial: [Antes] = []
    private let completa = "AXFullScreen" as CFString

    func ejecutar(_ accion: String, pid: pid_t, nombre: String) -> (ok: Bool, mensaje: String) {
        guard AXIsProcessTrusted() else { return (false, Textos.sinAccesibilidad) }
        if accion == "deshacer" { return deshacer() }
        guard pid > 0 else {
            return (false, T("No hay ninguna app al frente en el Mac.", "There’s no app in front on the Mac."))
        }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 1.0)
        guard let ventana = elemento(app, kAXFocusedWindowAttribute) ?? elemento(app, kAXMainWindowAttribute) else {
            return (false, T("\(nombre) no tiene una ventana abierta al frente.", "\(nombre) has no open window in front."))
        }
        AXUIElementSetMessagingTimeout(ventana, 1.0)
        let enCompleta = booleano(ventana, completa) == true
        let primeroSal = T("Primero sal de la pantalla completa.", "First exit full screen.")

        if accion == "minimizar" {
            guard AXUIElementSetAttributeValue(ventana, kAXMinimizedAttribute as CFString, kCFBooleanTrue) == .success else {
                return (false, enCompleta ? primeroSal
                    : T("No pude minimizar la ventana de \(nombre).", "Couldn’t minimize the \(nombre) window."))
            }
            recordar(Antes(ventana: ventana, nombre: nombre))
            return (true, T("\(nombre): ventana minimizada", "\(nombre): window minimized"))
        }
        if accion == "completa" {
            var cambiable: DarwinBoolean = false
            guard AXUIElementIsAttributeSettable(ventana, completa, &cambiable) == .success, cambiable.boolValue else {
                return (false, T("Esa ventana de \(nombre) no tiene pantalla completa.",
                                 "That \(nombre) window has no full screen mode."))
            }
            guard AXUIElementSetAttributeValue(ventana, completa, (enCompleta ? kCFBooleanFalse : kCFBooleanTrue)!) == .success else {
                return (false, T("No pude cambiar la pantalla completa de \(nombre).",
                                 "Couldn’t change full screen for \(nombre)."))
            }
            recordar(Antes(ventana: ventana, nombre: nombre, completa: enCompleta))
            return (true, enCompleta ? T("\(nombre) salió de la pantalla completa", "\(nombre) left full screen")
                                     : T("\(nombre) en pantalla completa", "\(nombre) in full screen"))
        }

        guard !enCompleta else { return (false, primeroSal) }
        guard let marco = marco(ventana) else {
            return (false, T("No pude leer la ventana de \(nombre).", "Couldn’t read the \(nombre) window."))
        }
        let pantallas = Ventanas.pantallas()
        guard !pantallas.isEmpty else {
            return (false, T("No encontré la pantalla del Mac.", "Couldn’t find the Mac’s display."))
        }
        let i = Ventanas.indice(de: marco, en: pantallas)
        let v = pantallas[i].util
        let medio = CGSize(width: (v.width / 2).rounded(.down), height: (v.height / 2).rounded(.down))
        var destino: CGRect
        switch accion {
        case "izquierda": destino = CGRect(x: v.minX, y: v.minY, width: medio.width, height: v.height)
        case "derecha": destino = CGRect(x: v.maxX - medio.width, y: v.minY, width: medio.width, height: v.height)
        case "llenar": destino = v
        case "arriba_izq": destino = CGRect(origin: v.origin, size: medio)
        case "arriba_der": destino = CGRect(origin: CGPoint(x: v.maxX - medio.width, y: v.minY), size: medio)
        case "abajo_izq": destino = CGRect(origin: CGPoint(x: v.minX, y: v.maxY - medio.height), size: medio)
        case "abajo_der": destino = CGRect(origin: CGPoint(x: v.maxX - medio.width, y: v.maxY - medio.height), size: medio)
        case "centrar":
            let tam = CGSize(width: min(marco.width, v.width), height: min(marco.height, v.height))
            destino = CGRect(origin: CGPoint(x: v.midX - tam.width / 2, y: v.midY - tam.height / 2), size: tam)
        case "pantalla":
            guard pantallas.count > 1 else {
                return (false, T("El Mac tiene una sola pantalla.", "The Mac has only one display."))
            }
            // Mismo lugar y tamaño, en proporción a la otra pantalla.
            let o = pantallas[(i + 1) % pantallas.count].util
            let ex = o.width / v.width, ey = o.height / v.height
            let tam = CGSize(width: min(marco.width * ex, o.width), height: min(marco.height * ey, o.height))
            let x = min(max(o.minX + (marco.minX - v.minX) * ex, o.minX), o.maxX - tam.width)
            let y = min(max(o.minY + (marco.minY - v.minY) * ey, o.minY), o.maxY - tam.height)
            destino = CGRect(origin: CGPoint(x: x, y: y), size: tam)
        default:
            return (false, Textos.botonNoExiste)
        }
        destino = CGRect(x: destino.minX.rounded(), y: destino.minY.rounded(),
                         width: destino.width.rounded(), height: destino.height.rounded())
        poner(ventana, destino)
        recordar(Antes(ventana: ventana, nombre: nombre, marco: marco))
        return (true, "\(nombre) \(Ventanas.lugar(accion) ?? "")")
    }

    private func deshacer() -> (ok: Bool, mensaje: String) {
        guard let a = historial.popLast() else {
            return (false, T("No hay nada que deshacer.", "There’s nothing to undo."))
        }
        AXUIElementSetMessagingTimeout(a.ventana, 1.0)
        let r: AXError
        if let c = a.completa {
            r = AXUIElementSetAttributeValue(a.ventana, completa, (c ? kCFBooleanTrue : kCFBooleanFalse)!)
        } else if let m = a.marco {
            r = poner(a.ventana, m)
        } else {
            r = AXUIElementSetAttributeValue(a.ventana, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
            if r == .success { AXUIElementPerformAction(a.ventana, kAXRaiseAction as CFString) }
        }
        if r == .invalidUIElement {
            return (false, T("Esa ventana de \(a.nombre) ya no está.", "That \(a.nombre) window is gone."))
        }
        return r == .success
            ? (true, T("\(a.nombre): ventana como estaba", "\(a.nombre): window back as it was"))
            : (false, T("No pude devolver la ventana de \(a.nombre).", "Couldn’t put the \(a.nombre) window back."))
    }

    private func recordar(_ a: Antes) {
        historial.append(a)
        if historial.count > 20 { historial.removeFirst(historial.count - 20) }
    }

    // MARK: Accesibilidad

    private func elemento(_ e: AXUIElement, _ atributo: String) -> AXUIElement? {
        var valor: CFTypeRef?
        guard AXUIElementCopyAttributeValue(e, atributo as CFString, &valor) == .success, let valor,
              CFGetTypeID(valor) == AXUIElementGetTypeID() else { return nil }
        return (valor as! AXUIElement)
    }

    private func booleano(_ e: AXUIElement, _ atributo: CFString) -> Bool? {
        var valor: CFTypeRef?
        guard AXUIElementCopyAttributeValue(e, atributo, &valor) == .success else { return nil }
        return (valor as? NSNumber)?.boolValue
    }

    /// Dónde está la ventana, en coordenadas de Accesibilidad (origen arriba a la izquierda).
    private func marco(_ v: AXUIElement) -> CGRect? {
        var p: CFTypeRef?, t: CFTypeRef?
        guard AXUIElementCopyAttributeValue(v, kAXPositionAttribute as CFString, &p) == .success,
              AXUIElementCopyAttributeValue(v, kAXSizeAttribute as CFString, &t) == .success,
              let p, let t, CFGetTypeID(p) == AXValueGetTypeID(), CFGetTypeID(t) == AXValueGetTypeID()
        else { return nil }
        var origen = CGPoint.zero, tam = CGSize.zero
        guard AXValueGetValue(p as! AXValue, .cgPoint, &origen), AXValueGetValue(t as! AXValue, .cgSize, &tam) else { return nil }
        return CGRect(origin: origen, size: tam)
    }

    /// Tamaño, lugar y otra vez tamaño: hay apps que ajustan el tamaño según dónde queda la ventana.
    @discardableResult
    private func poner(_ v: AXUIElement, _ r: CGRect) -> AXError {
        var tam = r.size, origen = r.origin
        guard let t = AXValueCreate(.cgSize, &tam), let p = AXValueCreate(.cgPoint, &origen) else { return .failure }
        AXUIElementSetAttributeValue(v, kAXSizeAttribute as CFString, t)
        let resultado = AXUIElementSetAttributeValue(v, kAXPositionAttribute as CFString, p)
        AXUIElementSetAttributeValue(v, kAXSizeAttribute as CFString, t)
        return resultado
    }

    // MARK: Pantallas

    /// Las pantallas de izquierda a derecha, en coordenadas de Accesibilidad: el marco entero y
    /// el útil (sin la barra de menús ni el Dock).
    private static func pantallas() -> [(marco: CGRect, util: CGRect)] {
        let lista = NSScreen.screens
        guard let principal = lista.first else { return [] }
        let alto = principal.frame.maxY
        func voltear(_ r: CGRect) -> CGRect { CGRect(x: r.minX, y: alto - r.maxY, width: r.width, height: r.height) }
        return lista.map { (voltear($0.frame), voltear($0.visibleFrame)) }
            .sorted { $0.marco.minX != $1.marco.minX ? $0.marco.minX < $1.marco.minX : $0.marco.minY < $1.marco.minY }
    }

    /// La pantalla donde está la mayor parte de la ventana.
    private static func indice(de marco: CGRect, en pantallas: [(marco: CGRect, util: CGRect)]) -> Int {
        var mejor = 0, area: CGFloat = -1
        for (i, p) in pantallas.enumerated() {
            let c = p.marco.intersection(marco)
            let a = c.isNull ? 0 : c.width * c.height
            if a > area { mejor = i; area = a }
        }
        if area <= 0, let i = pantallas.firstIndex(where: { $0.marco.contains(CGPoint(x: marco.midX, y: marco.midY)) }) {
            return i
        }
        return mejor
    }
}
