import Foundation
import IOKit.ps

/// Mide cómo anda el Mac para la pestaña Mac: batería, procesador, memoria, red, disco,
/// temperatura y cuánto lleva encendido. Solo lee contadores del sistema (no abre ninguna app)
/// y se llama cada segundo, nada más mientras alguien mira esa pestaña. Hilo principal.
final class MedidorMac {
    private let anfitrion = mach_host_self()
    private var cpuAntes: (usado: UInt64, total: UInt64, cuando: Date)?
    private var redAntes: (porInterfaz: [String: (bajada: UInt32, subida: UInt32)], cuando: Date)?
    private var disco: (libre: Double, total: Double, cuando: Date)?

    func medir() -> MedidasMac {
        var m = MedidasMac()
        m.leido = true
        bateria(&m)
        m.cpu = procesador()
        memoria(&m)
        red(&m)
        if disco == nil || Date().timeIntervalSince(disco!.cuando) > 30 { leerDisco() }
        m.discoLibre = disco?.libre ?? 0
        m.discoTotal = disco?.total ?? 0
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: m.temperatura = "normal"
        case .fair: m.temperatura = "tibio"
        case .serious: m.temperatura = "alto"
        case .critical: m.temperatura = "critico"
        @unknown default: m.temperatura = "normal"
        }
        m.encendido = minutosEncendido()
        return m
    }

    private func bateria(_ m: inout MedidasMac) {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let fuentes = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return }
        for fuente in fuentes {
            guard let d = IOPSGetPowerSourceDescription(info, fuente)?.takeUnretainedValue() as? [String: Any],
                  d[kIOPSTypeKey] as? String == kIOPSInternalBatteryType else { continue }
            let actual = (d[kIOPSCurrentCapacityKey] as? NSNumber)?.doubleValue ?? 0
            let maximo = (d[kIOPSMaxCapacityKey] as? NSNumber)?.doubleValue ?? 100
            if maximo > 0 { m.bateria = Int((actual * 100 / maximo).rounded()) }
            m.cargando = (d[kIOPSIsChargingKey] as? Bool) ?? false
            m.enchufado = (d[kIOPSPowerSourceStateKey] as? String) == kIOPSACPowerValue
            // -1: macOS aún lo está calculando.
            let minutos = (d[m.cargando ? kIOPSTimeToFullChargeKey : kIOPSTimeToEmptyKey] as? NSNumber)?.intValue ?? -1
            if minutos > 0, m.cargando || !m.enchufado { m.minutos = minutos }
            return
        }
    }

    /// Uso del procesador desde la medida anterior (nil la primera vez o si pasó mucho rato).
    private func procesador() -> Int? {
        var info = host_cpu_load_info()
        var cuenta = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info_data_t>.size / MemoryLayout<integer_t>.size)
        let r = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(cuenta)) {
                host_statistics(anfitrion, HOST_CPU_LOAD_INFO, $0, &cuenta)
            }
        }
        guard r == KERN_SUCCESS else { return nil }
        let t = info.cpu_ticks      // usuario, sistema, en reposo, nice
        let usado = UInt64(t.0) + UInt64(t.1) + UInt64(t.3)
        let total = usado + UInt64(t.2)
        defer { cpuAntes = (usado, total, Date()) }
        guard let a = cpuAntes, Date().timeIntervalSince(a.cuando) < 5, total > a.total, usado >= a.usado else { return nil }
        return Int((Double(usado - a.usado) * 100 / Double(total - a.total)).rounded())
    }

    /// Como el Monitor de Actividad: memoria de apps + fija + comprimida.
    private func memoria(_ m: inout MedidasMac) {
        var vm = vm_statistics64()
        var cuenta = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.size / MemoryLayout<integer_t>.size)
        let r = withUnsafeMutablePointer(to: &vm) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(cuenta)) {
                host_statistics64(anfitrion, HOST_VM_INFO64, $0, &cuenta)
            }
        }
        let total = Double(ProcessInfo.processInfo.physicalMemory)
        guard r == KERN_SUCCESS, total > 0 else { return }
        let pagina = Double(getpagesize())
        let apps = Double(vm.internal_page_count) - Double(vm.purgeable_count)
        let usada = max(0, apps + Double(vm.wire_count) + Double(vm.compressor_page_count)) * pagina
        m.memoriaTotal = total / 1_073_741_824
        m.memoriaUsada = min(usada, total) / 1_073_741_824
        m.memoria = Int((min(usada, total) * 100 / total).rounded())
        var nivel: Int32 = 1
        var tam = MemoryLayout<Int32>.size
        if sysctlbyname("kern.memorystatus_vm_pressure_level", &nivel, &tam, nil, 0) == 0 {
            m.presion = nivel >= 4 ? "critica" : nivel >= 2 ? "alta" : "normal"
        }
    }

    /// Bytes por segundo de Wi-Fi y cable (interfaces «en»). Los contadores son de 32 bits:
    /// la resta con desborde sirve mientras no pasen 4 GB entre dos medidas.
    private func red(_ m: inout MedidasMac) {
        var lista: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&lista) == 0, let primera = lista else { return }
        defer { freeifaddrs(lista) }
        var ahora: [String: (bajada: UInt32, subida: UInt32)] = [:]
        for p in sequence(first: primera, next: { $0.pointee.ifa_next }) {
            let i = p.pointee
            guard let dir = i.ifa_addr, dir.pointee.sa_family == UInt8(AF_LINK), let datos = i.ifa_data else { continue }
            let nombre = String(cString: i.ifa_name)
            guard nombre.hasPrefix("en") else { continue }
            let d = datos.assumingMemoryBound(to: if_data.self).pointee
            ahora[nombre] = (d.ifi_ibytes, d.ifi_obytes)
        }
        let cuando = Date()
        defer { redAntes = (ahora, cuando) }
        guard let a = redAntes else { return }
        let segundos = cuando.timeIntervalSince(a.cuando)
        guard segundos > 0.2, segundos < 5 else { return }
        var bajada = 0.0, subida = 0.0
        for (nombre, n) in ahora {
            guard let v = a.porInterfaz[nombre] else { continue }
            bajada += Double(n.bajada &- v.bajada)
            subida += Double(n.subida &- v.subida)
        }
        m.bajada = bajada / segundos
        m.subida = subida / segundos
    }

    private func leerDisco() {
        let claves: Set<URLResourceKey> = [.volumeAvailableCapacityForImportantUsageKey, .volumeTotalCapacityKey]
        guard let v = try? URL(fileURLWithPath: "/").resourceValues(forKeys: claves) else { return }
        disco = (Double(v.volumeAvailableCapacityForImportantUsage ?? 0) / 1e9,
                 Double(v.volumeTotalCapacity ?? 0) / 1e9, Date())
    }

    /// Desde que se encendió (contando el tiempo dormido).
    private func minutosEncendido() -> Int {
        var inicio = timeval()
        var tam = MemoryLayout<timeval>.size
        var mib: [Int32] = [CTL_KERN, KERN_BOOTTIME]
        guard sysctl(&mib, 2, &inicio, &tam, nil, 0) == 0, inicio.tv_sec > 0 else { return 0 }
        return max(0, Int((Date().timeIntervalSince1970 - Double(inicio.tv_sec)) / 60))
    }
}
