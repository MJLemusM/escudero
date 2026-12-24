import CoreGraphics
import Foundation

/// Un atajo de teclado ya interpretado, por ejemplo "cmd+shift+z".
struct Atajo {
    let tecla: CGKeyCode
    let banderas: CGEventFlags
    let texto: String       // para mostrar, por ejemplo "⇧⌘Z"
}

enum Teclado {
    /// Códigos físicos de tecla (posición en el teclado). Para letras, números,
    /// coma y punto coinciden en el teclado latinoamericano y en el de EE. UU.
    /// No se usan símbolos que cambian de lugar entre teclados ([ ] / ; etc.).
    static let teclas: [String: CGKeyCode] = [
        "a": 0x00, "s": 0x01, "d": 0x02, "f": 0x03, "h": 0x04, "g": 0x05, "z": 0x06, "x": 0x07,
        "c": 0x08, "v": 0x09, "b": 0x0B, "q": 0x0C, "w": 0x0D, "e": 0x0E, "r": 0x0F, "y": 0x10,
        "t": 0x11, "1": 0x12, "2": 0x13, "3": 0x14, "4": 0x15, "6": 0x16, "5": 0x17, "9": 0x19,
        "7": 0x1A, "8": 0x1C, "0": 0x1D, "o": 0x1F, "u": 0x20, "i": 0x22, "p": 0x23, "l": 0x25,
        "j": 0x26, "k": 0x28, "n": 0x2D, "m": 0x2E, ",": 0x2B, ".": 0x2F,
        "return": 0x24, "enter": 0x4C, "tab": 0x30, "space": 0x31, "delete": 0x33, "esc": 0x35,
        "left": 0x7B, "right": 0x7C, "down": 0x7D, "up": 0x7E,
        "home": 0x73, "end": 0x77, "pageup": 0x74, "pagedown": 0x79,
    ]

    private static let simbolos: [String: String] = [
        "return": "↩", "enter": "⌤", "tab": "⇥", "delete": "⌫", "esc": "Esc",
        "left": "←", "right": "→", "down": "↓", "up": "↑", "home": "↖", "end": "↘",
        "pageup": "⇞", "pagedown": "⇟",
    ]

    static func interpretar(_ texto: String) -> Atajo? {
        var banderas: CGEventFlags = []
        var tecla: CGKeyCode?
        var nombreTecla = ""
        let partes = texto.lowercased().split(separator: "+").map { $0.trimmingCharacters(in: .whitespaces) }
        for parte in partes {
            switch parte {
            case "cmd", "command": banderas.insert(.maskCommand)
            case "shift": banderas.insert(.maskShift)
            case "opt", "option", "alt": banderas.insert(.maskAlternate)
            case "ctrl", "control": banderas.insert(.maskControl)
            default:
                guard tecla == nil, let codigo = teclas[parte] else { return nil }
                tecla = codigo
                nombreTecla = parte == "space" ? T("Espacio", "Space") : simbolos[parte] ?? parte.uppercased()
            }
        }
        guard let tecla else { return nil }
        var prefijo = ""
        if banderas.contains(.maskControl) { prefijo += "⌃" }
        if banderas.contains(.maskAlternate) { prefijo += "⌥" }
        if banderas.contains(.maskShift) { prefijo += "⇧" }
        if banderas.contains(.maskCommand) { prefijo += "⌘" }
        if (0x7B...0x7E).contains(tecla) {
            // Las flechas reales llevan estas dos marcas.
            banderas.insert(.maskNumericPad)
            banderas.insert(.maskSecondaryFn)
        }
        return Atajo(tecla: tecla, banderas: banderas, texto: prefijo + nombreTecla)
    }

    /// Envía el atajo a la app que está al frente (necesita el permiso de Accesibilidad).
    static func enviar(_ atajo: Atajo) {
        let fuente = CGEventSource(stateID: .hidSystemState)
        for abajo in [true, false] {
            if let evento = CGEvent(keyboardEventSource: fuente, virtualKey: atajo.tecla, keyDown: abajo) {
                evento.flags = atajo.banderas
                evento.post(tap: .cghidEventTap)
            }
        }
    }
}
