import AppKit
import AudioToolbox
import CoreAudio

/// Volumen y silencio de la salida de audio actual (no necesitan permisos).
enum Audio {
    private static func salida() -> AudioDeviceID? {
        var id = AudioDeviceID(0)
        var tam = UInt32(MemoryLayout<AudioDeviceID>.size)
        var dir = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        let r = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &dir, 0, nil, &tam, &id)
        return (r == noErr && id != 0) ? id : nil
    }

    private static func direccion(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioDevicePropertyScopeOutput,
                                   mElement: kAudioObjectPropertyElementMain)
    }

    private static func ajustable(_ disp: AudioDeviceID, _ dir: inout AudioObjectPropertyAddress) -> Bool {
        guard AudioObjectHasProperty(disp, &dir) else { return false }
        var si: DarwinBoolean = false
        return AudioObjectIsPropertySettable(disp, &dir, &si) == noErr && si.boolValue
    }

    static func volumen() -> Double? {
        guard let disp = salida() else { return nil }
        var dir = direccion(kAudioHardwareServiceDeviceProperty_VirtualMainVolume)
        guard AudioObjectHasProperty(disp, &dir) else { return nil }
        var valor = Float32(0)
        var tam = UInt32(MemoryLayout<Float32>.size)
        guard AudioObjectGetPropertyData(disp, &dir, 0, nil, &tam, &valor) == noErr else { return nil }
        return Double(valor)
    }

    static func ponerVolumen(_ nuevo: Double) -> Bool {
        guard let disp = salida() else { return false }
        var dir = direccion(kAudioHardwareServiceDeviceProperty_VirtualMainVolume)
        guard ajustable(disp, &dir) else { return false }
        var valor = Float32(max(0, min(1, nuevo)))
        let r = AudioObjectSetPropertyData(disp, &dir, 0, nil, UInt32(MemoryLayout<Float32>.size), &valor)
        // Como las teclas de volumen del Mac: subir el volumen quita el silencio.
        if r == noErr, nuevo > 0, silencio() == true { _ = ponerSilencio(false) }
        return r == noErr
    }

    static func sePuedeCambiarVolumen() -> Bool {
        guard let disp = salida() else { return false }
        var dir = direccion(kAudioHardwareServiceDeviceProperty_VirtualMainVolume)
        return ajustable(disp, &dir)
    }

    static func silencio() -> Bool? {
        guard let disp = salida() else { return nil }
        var dir = direccion(kAudioDevicePropertyMute)
        guard AudioObjectHasProperty(disp, &dir) else { return nil }
        var valor = UInt32(0)
        var tam = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(disp, &dir, 0, nil, &tam, &valor) == noErr else { return nil }
        return valor != 0
    }

    static func ponerSilencio(_ activo: Bool) -> Bool {
        guard let disp = salida() else { return false }
        var dir = direccion(kAudioDevicePropertyMute)
        guard ajustable(disp, &dir) else { return false }
        var valor = UInt32(activo ? 1 : 0)
        return AudioObjectSetPropertyData(disp, &dir, 0, nil, UInt32(MemoryLayout<UInt32>.size), &valor) == noErr
    }

    // MARK: Salidas de sonido

    /// Las salidas que macOS ofrece para el sonido (las mismas del Centro de control) y cuál está
    /// en uso. Solo lee: no cambia nada.
    static func salidas() -> [SalidaAudio] {
        let sistema = AudioObjectID(kAudioObjectSystemObject)
        var dir = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices,
                                             mScope: kAudioObjectPropertyScopeGlobal,
                                             mElement: kAudioObjectPropertyElementMain)
        var tam: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(sistema, &dir, 0, nil, &tam) == noErr, tam > 0 else { return [] }
        var ids = [AudioDeviceID](repeating: 0, count: Int(tam) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(sistema, &dir, 0, nil, &tam, &ids) == noErr else { return [] }
        let actual = salida()
        return ids.prefix(Int(tam) / MemoryLayout<AudioDeviceID>.size).prefix(40).compactMap { d in
            guard tieneSalida(d), entero(d, kAudioDevicePropertyDeviceCanBeDefaultDevice, salidaAudio) == 1,
                  entero(d, kAudioDevicePropertyIsHidden) != 1,
                  let uid = texto(d, kAudioDevicePropertyDeviceUID),
                  let nombre = texto(d, kAudioObjectPropertyName)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !nombre.isEmpty else { return nil }
            return SalidaAudio(id: d, uid: uid, nombre: String(nombre.prefix(60)), tipo: tipo(d, nombre: nombre),
                               actual: d == actual)
        }
    }

    /// Hace sonar el Mac por esa salida, como elegirla en el Centro de control. Si los sonidos del
    /// sistema iban por la salida anterior, también se cambian (macOS hace lo mismo).
    static func ponerSalida(_ id: AudioDeviceID) -> Bool {
        guard salidas().contains(where: { $0.id == id }) else { return false }
        let sistema = AudioObjectID(kAudioObjectSystemObject)
        let anterior = salida()
        var avisos = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultSystemOutputDevice,
                                                mScope: kAudioObjectPropertyScopeGlobal,
                                                mElement: kAudioObjectPropertyElementMain)
        var deAvisos = AudioDeviceID(0)
        var tam = UInt32(MemoryLayout<AudioDeviceID>.size)
        let avisosSeguian = AudioObjectGetPropertyData(sistema, &avisos, 0, nil, &tam, &deAvisos) == noErr
            && deAvisos == anterior
        var dir = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                             mScope: kAudioObjectPropertyScopeGlobal,
                                             mElement: kAudioObjectPropertyElementMain)
        var nuevo = id
        guard AudioObjectSetPropertyData(sistema, &dir, 0, nil, UInt32(MemoryLayout<AudioDeviceID>.size), &nuevo) == noErr
        else { return false }
        if avisosSeguian, entero(id, kAudioDevicePropertyDeviceCanBeDefaultSystemDevice, salidaAudio) == 1 {
            _ = AudioObjectSetPropertyData(sistema, &avisos, 0, nil, UInt32(MemoryLayout<AudioDeviceID>.size), &nuevo)
        }
        return true
    }

    private static let salidaAudio = kAudioDevicePropertyScopeOutput

    private static func tieneSalida(_ d: AudioDeviceID) -> Bool {
        var dir = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreams, mScope: salidaAudio,
                                             mElement: kAudioObjectPropertyElementMain)
        var tam: UInt32 = 0
        return AudioObjectGetPropertyDataSize(d, &dir, 0, nil, &tam) == noErr && tam > 0
    }

    private static func entero(_ d: AudioObjectID, _ selector: AudioObjectPropertySelector,
                               _ alcance: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> UInt32? {
        var dir = AudioObjectPropertyAddress(mSelector: selector, mScope: alcance, mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectHasProperty(d, &dir) else { return nil }
        var valor = UInt32(0)
        var tam = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(d, &dir, 0, nil, &tam, &valor) == noErr ? valor : nil
    }

    /// Textos de CoreAudio: vienen retenidos y hay que soltarlos (`takeRetainedValue`).
    private static func texto(_ d: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var dir = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                             mElement: kAudioObjectPropertyElementMain)
        var valor: Unmanaged<CFString>?
        var tam = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let r = withUnsafeMutablePointer(to: &valor) { AudioObjectGetPropertyData(d, &dir, 0, nil, &tam, $0) }
        guard r == noErr, let valor else { return nil }
        return valor.takeRetainedValue() as String
    }

    /// Qué dibujo le toca en el panel.
    private static func tipo(_ d: AudioDeviceID, nombre: String) -> String {
        let n = nombre.lowercased()
        let audifonos = ["airpods", "beats", "buds", "headphone", "headset", "earphone", "auricular", "audífono", "audifono"]
            .contains { n.contains($0) }
        switch entero(d, kAudioDevicePropertyTransportType) ?? 0 {
        case kAudioDeviceTransportTypeBuiltIn:
            // Los audífonos con cable salen como otra salida «integrada» con la fuente «hdpn».
            return audifonos || entero(d, kAudioDevicePropertyDataSource, salidaAudio) == 0x6864_706E ? "audifonos" : "mac"
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE:
            return audifonos ? "audifonos" : "bluetooth"
        case kAudioDeviceTransportTypeAirPlay:
            return "airplay"
        case kAudioDeviceTransportTypeHDMI, kAudioDeviceTransportTypeDisplayPort:
            return "pantalla"
        default:
            return audifonos ? "audifonos" : "otra"
        }
    }
}

/// Brillo de la pantalla del MacBook, con DisplayServices (lo mismo que usan las teclas de brillo).
enum Brillo {
    private typealias FnLeer = @convention(c) (UInt32, UnsafeMutablePointer<Float>) -> Int32
    private typealias FnPoner = @convention(c) (UInt32, Float) -> Int32
    private static let biblioteca = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_LAZY)
    private static let fnLeer: FnLeer? = {
        guard let b = biblioteca, let s = dlsym(b, "DisplayServicesGetBrightness") else { return nil }
        return unsafeBitCast(s, to: FnLeer.self)
    }()
    private static let fnPoner: FnPoner? = {
        guard let b = biblioteca, let s = dlsym(b, "DisplayServicesSetBrightness") else { return nil }
        return unsafeBitCast(s, to: FnPoner.self)
    }()

    /// La pantalla integrada si existe; si no, la principal.
    private static func pantalla() -> CGDirectDisplayID {
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        var n: UInt32 = 0
        if CGGetOnlineDisplayList(16, &ids, &n) == .success {
            for i in 0..<Int(n) where CGDisplayIsBuiltin(ids[i]) != 0 { return ids[i] }
        }
        return CGMainDisplayID()
    }

    static func leer() -> Double? {
        guard let fnLeer else { return nil }
        var b: Float = 0
        guard fnLeer(pantalla(), &b) == 0 else { return nil }
        return Double(b)
    }

    static func poner(_ valor: Double) -> Bool {
        guard let fnPoner else { return false }
        return fnPoner(pantalla(), Float(max(0, min(1, valor)))) == 0
    }
}

/// Bloquear la pantalla, como ⌃⌘Q pero sin enviar teclas.
enum Pantalla {
    static func bloquear() -> Bool {
        typealias Fn = @convention(c) () -> Int32
        guard let b = dlopen("/System/Library/PrivateFrameworks/login.framework/Versions/Current/login", RTLD_LAZY),
              let s = dlsym(b, "SACLockScreenImmediate") else { return false }
        _ = unsafeBitCast(s, to: Fn.self)()
        return true
    }
}

/// Teclas de música y de sistema (como las de la fila de arriba del teclado).
enum Multimedia {
    static let subirVolumen: Int32 = 0
    static let bajarVolumen: Int32 = 1
    static let subirBrillo: Int32 = 2
    static let bajarBrillo: Int32 = 3
    static let silencio: Int32 = 7
    static let subirLuzTeclado: Int32 = 21
    static let bajarLuzTeclado: Int32 = 22
    static let reproducir: Int32 = 16
    static let siguiente: Int32 = 17
    static let anterior: Int32 = 18

    static func pulsar(_ tecla: Int32) {
        for abajo in [true, false] {
            let banderas = NSEvent.ModifierFlags(rawValue: abajo ? 0xa00 : 0xb00)
            let dato = Int((tecla << 16) | ((abajo ? 0xa : 0xb) << 8))
            let evento = NSEvent.otherEvent(with: .systemDefined, location: .zero, modifierFlags: banderas,
                                            timestamp: 0, windowNumber: 0, context: nil, subtype: 8,
                                            data1: dato, data2: -1)
            evento?.cgEvent?.post(tap: .cghidEventTap)
        }
    }

    /// Adónde llega una tecla de brillo o de volumen: macOS usa 16 pasos y salta al siguiente
    /// en esa dirección (medido el 12-12: 88 % → 93,75 % → 87,5 %).
    static func paso(desde x: Double, subir: Bool) -> Double {
        let n = x * 16
        let destino = subir ? (n + 1e-6).rounded(.down) + 1 : (n - 1e-6).rounded(.up) - 1
        return max(0, min(16, destino)) / 16
    }
}

/// Pone el volumen en un valor exacto mostrando el aviso de volumen de macOS, como la barra del
/// panel. Las teclas de volumen solo avanzan de a 1/16, así que deja el volumen un paso antes
/// del más cercano al pedido, pulsa la tecla (macOS lo cambia y muestra su aviso) y al final
/// pone el valor exacto. Al arrastrar llegan pedidos seguidos: se atienden de a uno y, si
/// llegan varios mientras tanto, solo cuenta el último.
final class VolumenConAviso {
    private var pendiente: Double?
    private var ocupado = false

    func pedir(_ valor: Double) {
        pendiente = max(0, min(1, valor))
        if !ocupado { siguiente() }
    }

    private func siguiente() {
        guard let objetivo = pendiente else {
            ocupado = false
            return
        }
        pendiente = nil
        ocupado = true
        let actual = Audio.volumen() ?? objetivo
        let cercano = Int((objetivo * 16).rounded())
        let subir = cercano == 16 || (cercano > 0 && objetivo >= actual)
        _ = Audio.ponerVolumen(Double(subir ? cercano - 1 : cercano + 1) / 16)
        Multimedia.pulsar(subir ? Multimedia.subirVolumen : Multimedia.bajarVolumen)
        esperar(Double(cercano) / 16, objetivo, intentos: 15)
    }

    /// Espera (hasta 0,3 s) a que macOS aplique la tecla y luego deja el valor exacto.
    private func esperar(_ paso: Double, _ objetivo: Double, intentos: Int) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) { [weak self] in
            guard let self else { return }
            let ahora = Audio.volumen() ?? objetivo
            if abs(ahora - paso) > 0.002, intentos > 0 {
                self.esperar(paso, objetivo, intentos: intentos - 1)
                return
            }
            if abs(ahora - objetivo) > 0.001 { _ = Audio.ponerVolumen(objetivo) }
            self.siguiente()
        }
    }
}

/// Pide (una vez) el permiso de Accesibilidad: macOS muestra su propio aviso.
func pedirAccesibilidad() {
    _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
}
