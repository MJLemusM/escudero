import AppKit
import SystemConfiguration

/// La app de la barra de menús: arranca el servidor, vigila la app al frente, el sonido,
/// el brillo y las sesiones de Claude, y muestra el menú de la hoja (y la ventana de opciones,
/// por si la hoja no se ve).
final class Delegado: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let opciones: Opciones
    private let almacen = Almacen()
    private var recursos: Recursos!
    private var emparejamiento: Emparejamiento!
    private var mando: Mando!
    private var desbloqueo: Desbloqueo!
    private var llaves: LlavesFaceID!
    private var servidor: ServidorHTTP?
    private var servidorCifrado: ServidorHTTPS?
    private var cifrado: InfoCifrado!
    private var huellaRaiz = ""             // SHA-256 del certificado raíz, para compararla en el iPhone
    private var cifradoAbierto: Bool?       // para anotar en el registro solo los cambios
    private var item: NSStatusItem?
    private var ventana: VentanaEmparejar?
    private var opcionesVentana: VentanaOpciones?
    private let colaClaude = DispatchQueue(label: "botonera.claude")
    private var direccion = ""              // el panel sin cifrar (http)
    private var temporizadores: [Timer] = []

    /// La dirección que hay que usar en el iPhone: la cifrada, si algún iPhone ya se emparejó por ella.
    private var direccionActual: String {
        emparejamiento.soloCifrado && !opciones.prueba ? cifrado.direccion : direccion
    }

    init(opciones: Opciones) {
        self.opciones = opciones
        super.init()
    }

    func applicationDidFinishLaunching(_ aviso: Notification) {
        let fm = FileManager.default
        try? fm.createDirectory(at: opciones.datos, withIntermediateDirectories: true,
                                attributes: [.posixPermissions: 0o700])
        if !opciones.prueba {
            Registro.configurar(archivoEn: fm.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Logs/Botonera.log"))
        }
        let anfitrion = (SCDynamicStoreCopyLocalHostName(nil) as String?) ?? "Mac"
        direccion = opciones.prueba ? "http://127.0.0.1:\(opciones.puerto)"
                                    : "http://\(anfitrion).local:\(opciones.puerto)"
        let nombreMac = (SCDynamicStoreCopyComputerName(nil, nil) as String?) ?? anfitrion
        almacen.modificar { $0.mac.nombre = nombreMac }

        let recursos = Recursos(dirDatos: opciones.datos)
        recursos.prepararIcono()
        recursos.cargarChispa()
        let emparejamiento = Emparejamiento(dirDatos: opciones.datos)
        let mando = Mando(almacen: almacen, recursos: recursos, lector: LectorContexto(), iconos: IconosApps(),
                          prueba: opciones.prueba)
        mando.simulado = opciones.simular
        // El certificado lleva el nombre .local del Mac (solo letras, números y guiones).
        let cifrado = InfoCifrado(anfitrion: opciones.anfitrionPrueba ?? "\(Cifrado.limpio(anfitrion)).local",
                                  puerto: opciones.puertoCifrado)
        // Desbloquear con Face ID: la llave vale para la dirección cifrada (el nombre .local del Mac).
        let desbloqueo = Desbloqueo(prueba: opciones.prueba)
        let llaves = LlavesFaceID(dirDatos: opciones.datos, anfitrion: cifrado.anfitrion, origen: cifrado.direccion,
                                  nombreMac: nombreMac)
        if opciones.prueba {
            // En prueba no se escribe nada: el bloqueo es el simulado (/api/simular) y «desbloquear» lo quita.
            let almacen = self.almacen
            desbloqueo.estaBloqueado = { almacen.leer().1.mac.bloqueado }
            desbloqueo.fingirDesbloqueo = { [weak mando] in
                DispatchQueue.main.async { mando?.macEnUso.simulado = .enUso }
            }
        }
        let puente = Puente(almacen: almacen, emparejamiento: emparejamiento, recursos: recursos, mando: mando,
                            cifrado: cifrado, nombreLocal: "\(anfitrion).local", puertoSinCifrar: opciones.puerto,
                            desbloqueo: desbloqueo, llaves: llaves)
        self.cifrado = cifrado
        self.recursos = recursos
        self.emparejamiento = emparejamiento
        self.mando = mando
        self.desbloqueo = desbloqueo
        self.llaves = llaves
        emparejamiento.alCambiar = { [weak self] emparejado in self?.cambioEmparejamiento(emparejado) }
        desbloqueo.alCambiar = { [weak self] in self?.cambioDesbloqueo() }
        llaves.alCambiar = { [weak self] _ in self?.cambioDesbloqueo() }
        // Un desafío pedido antes de bloquear (o en otro bloqueo) no sirve para desbloquear.
        mando.alCambiarBloqueo = { [weak llaves] _ in llaves?.olvidarRetosDeDesbloqueo() }
        publicarDesbloqueo()
        desbloqueo.revisarLlavero()

        mando.actualizarApp()
        mando.actualizarDock()
        mando.actualizarSistema()
        mando.revisarAtajos(forzar: true)
        actualizarClaude()

        let servidor = ServidorHTTP(puerto: opciones.puerto, soloEsteMac: opciones.prueba) { puente.manejar($0) }
        do {
            try servidor.iniciar()
            self.servidor = servidor
        } catch {
            Registro.anotar("No pude abrir el servidor: \(error)")
            if opciones.prueba { exit(1) }
            let alerta = NSAlert()
            alerta.messageText = T("Escudero no pudo abrir el puerto \(opciones.puerto)",
                                   "Escudero couldn’t open port \(opciones.puerto)")
            alerta.informativeText = T("\(error). Cierra el programa que lo está usando y vuelve a abrir Escudero.",
                                       "\(error). Quit the program that’s using it and open Escudero again.")
            NSApp.activate()
            alerta.runModal()
            NSApp.terminate(nil)
            return
        }
        Registro.anotar("Botonera lista en \(direccion)" + (opciones.prueba ? " (modo prueba: no ejecuta nada)" : ""))
        Registro.anotar("Accesibilidad: " + (AXIsProcessTrusted() ? "con permiso" : "sin permiso"))
        prepararCifrado(anfitrion: opciones.anfitrionPrueba ?? anfitrion, puente: puente)

        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(appActivada(_:)),
            name: NSWorkspace.didActivateApplicationNotification, object: nil)
        for aviso in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification,
                      NSWorkspace.didHideApplicationNotification, NSWorkspace.didUnhideApplicationNotification] {
            NSWorkspace.shared.notificationCenter.addObserver(
                self, selector: #selector(cambioDock(_:)), name: aviso, object: nil)
        }
        temporizadores.append(Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            self?.mando.actualizarSistema()
            self?.mando.revisarBotones()
            self?.mando.refrescarContexto()
            self?.mando.revisarAvisosDock()
            self?.mando.revisarAtajos()
            self?.mando.actualizarMedidas()
            self?.mando.macEnUso.revisar()
            self?.publicarDesbloqueo()      // el permiso y la espera del alta cambian sin avisar
            if self?.opcionesVentana?.visible == true { self?.refrescarOpciones() }
        })
        temporizadores.append(Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            self?.actualizarClaude()
        })

        if opciones.prueba {
            emparejamiento.abrir()      // el código queda anotado en el registro
            return
        }
        crearMenu()
        if emparejamiento.cantidad == 0 {
            mostrarEmparejar()
        } else {
            // Abierta a mano (Spotlight, el Finder): muestra las opciones, por si la hojita
            // no se ve en la barra. Al iniciar sesión, no.
            if !abiertaAlIniciarSesion() { mostrarOpciones(motivo: "al abrir la Botonera") }
            if !AXIsProcessTrusted() { pedirAccesibilidad() }
        }
    }

    /// Abrir la Botonera otra vez (Spotlight, el Finder) con ella ya abierta muestra las opciones.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !opciones.prueba { mostrarOpciones(motivo: "al volver a abrir la Botonera") }
        return false
    }

    private func abiertaAlIniciarSesion() -> Bool {
        if let evento = NSAppleEventManager.shared().currentAppleEvent,
           evento.eventID == AEEventID(kAEOpenApplication),
           evento.paramDescriptor(forKeyword: AEKeyword(keyAEPropData))?.enumCodeValue
               == OSType(keyAELaunchedAsLogInItem) {
            return true
        }
        // Por si macOS no la marca como ítem de inicio: abierta en los primeros 3 minutos de la sesión.
        if let entrada = InicioSesion.inicioDeLaSesion() { return Date().timeIntervalSince(entrada) < 180 }
        return ProcessInfo.processInfo.systemUptime < 180
    }

    /// `esquina`: dónde ponerla (la de arriba a la izquierda), para que no salte al cambiar el idioma.
    private func mostrarOpciones(motivo: String, en esquina: NSPoint? = nil) {
        if opcionesVentana == nil {
            let v = VentanaOpciones(direccion: direccion)
            v.alCopiar = { [weak self] in self?.copiarDireccion() }
            v.alEmparejar = { [weak self] in self?.mostrarEmparejar() }
            v.alOlvidar = { [weak self] in
                self?.olvidar()
                self?.refrescarOpciones()
            }
            v.alDarPermiso = { [weak self] in self?.abrirAccesibilidad() }
            v.alCambiarInicio = { [weak self] activar in self?.ponerInicioSesion(activar) }
            v.alSalir = { [weak self] in self?.salir() }
            v.alCambiarIdioma = { [weak self] e in
                DispatchQueue.main.async { self?.cambiarIdioma(e) }     // cierra esta misma ventana
            }
            v.alActivarDesbloqueo = { [weak self] in self?.activarDesbloqueo() }
            v.alAgregarIphone = { [weak self] in
                self?.llaves.abrirAlta()
                Registro.anotar("Desbloquear con Face ID: esperando la llave de un iPhone (5 minutos).")
            }
            v.alDejarDeEsperar = { [weak self] in self?.llaves.cerrarAlta() }
            v.alApagarDesbloqueo = { [weak self] in self?.apagarDesbloqueo() }
            opcionesVentana = v
        }
        refrescarOpciones()
        opcionesVentana?.mostrar(en: esquina)
        Registro.anotar("Ventana de opciones abierta " + motivo + ".")
    }

    private func refrescarOpciones() {
        guard let opcionesVentana else { return }
        let inicio = InicioSesion.leer()
        opcionesVentana.refrescar(emparejados: emparejamiento.cantidad, accesibilidad: AXIsProcessTrusted(),
                                  cifrado: VentanaOpciones.Cifrado(listo: cifrado.listo,
                                                                   solo: emparejamiento.soloCifrado,
                                                                   huella: huellaRaiz, error: cifrado.error,
                                                                   direccion: direccionActual),
                                  inicioActivo: inicio.activo, avisoInicio: inicio.aviso,
                                  desbloqueo: VentanaOpciones.Desbloqueo(activo: desbloqueo.activo,
                                                                         esperando: llaves.altaAbierta,
                                                                         iphones: llaves.nombres,
                                                                         aviso: desbloqueo.aviso,
                                                                         hayQueGuardar: desbloqueo.hayQueGuardar))
    }

    // MARK: Idioma

    @objc private func elegirIdioma(_ it: NSMenuItem) {
        if let e = (it.representedObject as? String).flatMap({ Idioma.Eleccion(rawValue: $0) }) { cambiarIdioma(e) }
    }

    /// Guarda el idioma y vuelve a armar lo que ya se ve: los botones, el panel del iPhone (se recarga
    /// solo) y las ventanas abiertas.
    private func cambiarIdioma(_ e: Idioma.Eleccion) {
        guard e != Idioma.eleccion else { return }
        Idioma.elegir(e)
        Registro.anotar("Idioma elegido: \(e.rawValue) (se ve en «\(Idioma.actual.rawValue)»).")
        mando.cambioIdioma()
        actualizarClaude()
        if let v = opcionesVentana {
            let esquina = v.visible ? v.esquina : nil
            v.cerrar()
            opcionesVentana = nil
            if let esquina { mostrarOpciones(motivo: "al cambiar el idioma", en: esquina) }
        }
        // Si ya dice «Listo», se cierra sola en unos segundos: volver a abrirla empezaría otro emparejamiento.
        if ventana != nil, emparejamiento.esperando {
            ventana?.cerrar()
            mostrarEmparejar()
        }
    }

    // MARK: Desbloquear el Mac con Face ID

    /// Lo que el panel necesita saber: si está activo (o falta algo), si el Mac espera la llave de
    /// un iPhone y qué llaves acepta.
    private func publicarDesbloqueo() {
        let estado = !desbloqueo.activo ? "" : desbloqueo.aviso.isEmpty ? "listo" : "revisar"
        let alta = desbloqueo.activo && llaves.altaAbierta
        let ids = llaves.ids
        almacen.modificar {
            $0.mac.desbloqueo = estado
            $0.mac.altaFaceID = alta
            $0.mac.llaves = ids
        }
    }

    private func cambioDesbloqueo() {
        publicarDesbloqueo()
        refrescarOpciones()
    }

    /// Pide la contraseña de tu sesión (la escribes tú, aquí en el Mac) y la guarda en el llavero.
    /// Si ningún iPhone tiene llave todavía, abre la espera para crearla.
    private func activarDesbloqueo() {
        let otraVez = desbloqueo.activo
        let alerta = NSAlert()
        alerta.messageText = otraVez ? T("Vuelve a guardar la contraseña", "Save the password again")
                                     : T("Desbloquear el Mac con Face ID", "Unlock the Mac with Face ID")
        alerta.informativeText = T("Escribe la contraseña de tu sesión en este Mac. Escudero la guarda en tu llavero y "
                + "la escribe en la pantalla de bloqueo solo cuando un iPhone emparejado lo pide con Face ID. "
                + "La contraseña no sale del Mac.",
            "Type your login password for this Mac. Escudero keeps it in your keychain and types it on the lock "
                + "screen only when a paired iPhone asks for it with Face ID. The password never leaves the Mac.")
        let campo = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        campo.placeholderString = T("Contraseña de \(NSUserName())", "Password for \(NSUserName())")
        alerta.accessoryView = campo
        alerta.addButton(withTitle: T("Guardar", "Save"))
        alerta.addButton(withTitle: T("Cancelar", "Cancel"))
        alerta.window.initialFirstResponder = campo
        NSApp.activate()
        let respuesta = alerta.runModal()
        let clave = campo.stringValue
        campo.stringValue = ""
        guard respuesta == .alertFirstButtonReturn else { return }
        if let problema = desbloqueo.activar(con: clave) {
            let aviso = NSAlert()
            aviso.messageText = T("La contraseña no quedó guardada", "The password wasn’t saved")
            aviso.informativeText = problema
            NSApp.activate()
            aviso.runModal()
            return
        }
        if llaves.cantidad == 0 {
            llaves.abrirAlta()
            Registro.anotar("Desbloquear con Face ID: activado; esperando la llave del iPhone (5 minutos).")
        } else {
            Registro.anotar("Desbloquear con Face ID: contraseña guardada otra vez.")
        }
        if !AXIsProcessTrusted() { pedirAccesibilidad() }
        mostrarOpciones(motivo: "al activar el desbloqueo con Face ID")
    }

    private func apagarDesbloqueo() {
        let alerta = NSAlert()
        alerta.messageText = T("¿Apagar el desbloqueo con Face ID?", "Turn off unlocking with Face ID?")
        alerta.informativeText = T("Escudero borra tu contraseña del llavero y olvida las llaves de los iPhones. "
                + "En el iPhone queda una llave de acceso que ya no sirve: si quieres, se borra en la app Contraseñas.",
            "Escudero deletes your password from the keychain and forgets the iPhones’ keys. A passkey that no longer "
                + "works stays on the iPhone: you can delete it in the Passwords app.")
        alerta.addButton(withTitle: T("Apagar", "Turn Off"))
        alerta.addButton(withTitle: T("Cancelar", "Cancel"))
        NSApp.activate()
        guard alerta.runModal() == .alertFirstButtonReturn else { return }
        desbloqueo.desactivar()
        llaves.olvidarTodas()
        Registro.anotar("Desbloquear con Face ID: apagado (contraseña borrada del llavero y llaves olvidadas).")
    }

    @objc private func abrirOpcionesDesbloqueo() {
        mostrarOpciones(motivo: "desde el menú (desbloquear con Face ID)")
    }

    // MARK: Abrir al iniciar sesión

    @objc private func alternarInicioSesion() {
        ponerInicioSesion(!InicioSesion.activo)
    }

    private func ponerInicioSesion(_ activar: Bool) {
        if let error = InicioSesion.cambiar(a: activar) {
            Registro.anotar("No pude \(activar ? "activar" : "quitar") la apertura al iniciar sesión: \(error)")
            let alerta = NSAlert()
            alerta.messageText = activar
                ? T("No pude hacer que Escudero se abra solo", "Couldn’t make Escudero open by itself")
                : T("No pude quitar la apertura al iniciar sesión", "Couldn’t turn off opening at login")
            alerta.informativeText = error + "\n\n"
                + T("También se puede cambiar en Configuración del Sistema › General › Ítems de inicio.",
                    "You can also change it in System Settings › General › Login Items & Extensions.")
            NSApp.activate()
            alerta.runModal()
        } else {
            Registro.anotar(activar ? "Abrir al iniciar sesión: activado." : "Abrir al iniciar sesión: desactivado.")
        }
        refrescarOpciones()
    }

    // MARK: Conexión cifrada

    /// Prepara el certificado (fuera del hilo principal: crearlo tarda un poco) y abre el servidor cifrado.
    private func prepararCifrado(anfitrion: String, puente: Puente) {
        let dir = opciones.datos.appendingPathComponent("cifrado", isDirectory: true)
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let resultado = Cifrado.preparar(dir: dir, anfitrion: anfitrion)
            DispatchQueue.main.async { self?.abrirCifrado(resultado, puente: puente) }
        }
    }

    private func abrirCifrado(_ resultado: Result<Cifrado.Listo, Cifrado.Falla>, puente: Puente) {
        let listo: Cifrado.Listo
        switch resultado {
        case .failure(let falla):
            cifrado.marcarError(falla.description)
            Registro.anotar("Conexión cifrada no disponible: \(falla)")
            return
        case .success(let l):
            listo = l
        }
        huellaRaiz = Cifrado.huella(listo.certificadoRaiz)
        if listo.raizNuevo {
            Registro.anotar("Certificado nuevo para la conexión cifrada: «\(listo.nombreRaiz)» "
                            + "(hay que instalarlo en el iPhone).")
        }
        let servidor = ServidorHTTPS(puerto: opciones.puertoCifrado, soloEsteMac: opciones.prueba,
                                     identidad: listo.identidad) { puente.manejar($0) }
        servidor.alCambiar = { [weak self] abierto, error in
            guard let self else { return }
            if abierto {
                self.cifrado.marcarListo(raiz: listo.certificadoRaiz, nombre: listo.nombreRaiz)
            } else {
                self.cifrado.marcarError(error ?? T("no se pudo abrir", "it couldn’t be opened"))
            }
            guard self.cifradoAbierto != abierto else { return }
            self.cifradoAbierto = abierto
            if abierto {
                let f = DateFormatter()
                f.locale = Locale(identifier: "es_CL")
                f.dateFormat = "d 'de' MMMM 'de' yyyy"
                Registro.anotar("Conexión cifrada lista en \(self.cifrado.direccion) (certificado «\(listo.nombreRaiz)»"
                                + (listo.vence.map { ", vence el \(f.string(from: $0))" } ?? "") + ")")
                if self.emparejamiento.soloCifrado { Registro.anotar("El panel sin cifrar está apagado: el iPhone usa la conexión cifrada.") }
            } else {
                Registro.anotar("La conexión cifrada no está disponible en el puerto \(self.opciones.puertoCifrado): "
                                + (error ?? "?"))
            }
        }
        do {
            try servidor.iniciar()
            servidorCifrado = servidor
        } catch {
            cifrado.marcarError("\(error)")
            Registro.anotar("No pude abrir la conexión cifrada: \(error)")
        }
    }

    @objc private func appActivada(_ aviso: Notification) {
        mando.actualizarApp()
        mando.actualizarDock()
    }

    /// Se abrió, se cerró, se ocultó o se volvió a mostrar una app: la pestaña Dock cambia.
    @objc private func cambioDock(_ aviso: Notification) {
        mando.actualizarDock()
    }

    private func actualizarClaude() {
        let almacen = self.almacen
        colaClaude.async {
            // La conversación se lee solo mientras alguien mira la pestaña Claude.
            let elegida: String? = almacen.mira("cl") ? almacen.sesionElegida : nil
            let claude = SesionesClaude.leer(conversacion: elegida)
            almacen.modificar { $0.claude = claude }
        }
    }

    // MARK: Menú de la hoja

    private func crearMenu() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let boton = item.button {
            boton.image = NSImage(systemSymbolName: "leaf", accessibilityDescription: "Escudero")
            boton.image?.isTemplate = true
            boton.toolTip = "Escudero"
        }
        let menu = NSMenu()
        menu.delegate = self
        menu.autoenablesItems = false
        item.menu = menu
        self.item = item
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        func agregar(_ titulo: String, _ accion: Selector?, tecla: String = "") {
            let it = NSMenuItem(title: titulo, action: accion, keyEquivalent: tecla)
            it.target = self
            it.isEnabled = accion != nil
            menu.addItem(it)
        }
        agregar("Escudero", nil)
        agregar(T("Copiar la dirección del panel", "Copy the Panel’s Address"), #selector(copiarDireccion))
        menu.addItem(.separator())
        agregar(T("Emparejar un iPhone…", "Pair an iPhone…"), #selector(mostrarEmparejar))
        let n = emparejamiento.cantidad
        agregar(VentanaOpciones.cuantos(n), nil)
        if n > 0 { agregar(T("Olvidar los iPhones emparejados…", "Forget the Paired iPhones…"), #selector(olvidar)) }
        menu.addItem(.separator())
        if AXIsProcessTrusted() {
            agregar(T("Accesibilidad: permiso activo", "Accessibility: Allowed"), nil)
        } else {
            agregar(T("Dar permiso de Accesibilidad…", "Allow Accessibility…"), #selector(abrirAccesibilidad))
        }
        agregar(desbloqueo.activo ? T("Desbloquear con Face ID: activo…", "Unlock with Face ID: On…")
                                  : T("Desbloquear el Mac con Face ID…", "Unlock the Mac with Face ID…"),
                #selector(abrirOpcionesDesbloqueo))
        menu.addItem(.separator())
        let inicio = NSMenuItem(title: T("Abrir al iniciar sesión en el Mac", "Open When You Log In to the Mac"),
                                action: #selector(alternarInicioSesion), keyEquivalent: "")
        inicio.target = self
        inicio.state = InicioSesion.activo ? .on : .off
        menu.addItem(inicio)
        // El título va en los dos idiomas: así se encuentra aunque no entiendas el que está puesto.
        let idioma = NSMenuItem(title: "Idioma · Language", action: nil, keyEquivalent: "")
        let submenu = NSMenu()
        submenu.autoenablesItems = false
        for e in Idioma.Eleccion.allCases {
            let it = NSMenuItem(title: e.nombre, action: #selector(elegirIdioma(_:)), keyEquivalent: "")
            it.target = self
            it.representedObject = e.rawValue
            it.state = e == Idioma.eleccion ? .on : .off
            submenu.addItem(it)
        }
        idioma.submenu = submenu
        menu.addItem(idioma)
        menu.addItem(.separator())
        agregar(T("Salir de Escudero", "Quit Escudero"), #selector(salir), tecla: "q")
    }

    @objc private func copiarDireccion() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(direccionActual, forType: .string)
    }

    @objc private func mostrarEmparejar() {
        if ventana == nil {
            // Sin cámara: con la conexión cifrada activa, un iPhone nuevo primero necesita el certificado.
            let manual = cifrado.listo ? "\(direccion)/cifrado" : direccionActual
            let v = VentanaEmparejar(manual: manual, enlaceQR: { [weak self] c in self?.enlaceQR(c) ?? "" })
            v.alCerrar = { [weak self] in
                self?.emparejamiento.cerrar()
                self?.ventana = nil
            }
            v.alPedirNuevo = { [weak self] in self?.emparejamiento.nuevoCodigo() }
            ventana = v
        }
        emparejamiento.abrir()
        ventana?.mostrar(codigo: emparejamiento.codigo)
    }

    /// Lo que abre el QR: la página de pasos, que revisa el certificado y abre Escudero con el código.
    /// El código va después de «#»: Safari no lo manda por la conexión sin cifrar.
    private func enlaceQR(_ codigo: String) -> String {
        let base = opciones.prueba ? "http://\(cifrado.anfitrion):\(opciones.puerto)" : direccion
        return cifrado.listo ? "\(base)/cifrado#c=\(codigo)" : "\(base)/#c=\(codigo)"
    }

    private func cambioEmparejamiento(_ emparejado: Bool) {
        if opciones.prueba {
            // En prueba no hay ventana: el código (y el enlace del QR) van al registro y se puede volver a emparejar.
            if emparejado {
                emparejamiento.abrir()
            } else {
                let c = emparejamiento.codigo
                Registro.anotar("Código para emparejar: \(c) · QR: \(enlaceQR(c))")
            }
            return
        }
        guard let ventana else { return }
        if emparejado {
            ventana.mostrarListo()
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak self] in
                self?.ventana?.cerrar()
                if !AXIsProcessTrusted() { pedirAccesibilidad() }
            }
        } else {
            ventana.actualizar(codigo: emparejamiento.codigo)
        }
    }

    @objc private func olvidar() {
        let alerta = NSAlert()
        alerta.messageText = T("¿Olvidar los iPhones emparejados?", "Forget the paired iPhones?")
        alerta.informativeText = T("Dejarán de poder usar Escudero hasta que los vuelvas a emparejar.",
                                   "They won’t be able to use Escudero until you pair them again.")
            + (emparejamiento.soloCifrado
               ? T(" El panel sin cifrar vuelve a funcionar hasta que un iPhone se empareje por la conexión cifrada.",
                   " The unencrypted panel works again until an iPhone pairs over the encrypted connection.")
               : "")
            + (llaves.cantidad > 0 ? T(" También olvida sus llaves para desbloquear con Face ID.",
                                       " Their keys for unlocking with Face ID are forgotten too.") : "")
        alerta.addButton(withTitle: T("Olvidar", "Forget"))
        alerta.addButton(withTitle: T("Cancelar", "Cancel"))
        NSApp.activate()
        if alerta.runModal() == .alertFirstButtonReturn {
            emparejamiento.olvidarTodos()
            llaves.olvidarTodas()
        }
    }

    @objc private func abrirAccesibilidad() {
        pedirAccesibilidad()
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    @objc private func salir() {
        NSApp.terminate(nil)
    }
}

/// Ventana para emparejar un iPhone. El código QR abre en Safari la página de pasos: instala el
/// certificado si falta y después abre Escudero, que se empareja solo (ver cifrado.html y panel.html).
/// El código de 6 cifras sirve para escribirlo a mano. Ambos sirven una vez y mientras la ventana esté abierta.
final class VentanaEmparejar: NSObject, NSWindowDelegate {
    private let ventana: NSWindow
    private let qr = NSImageView()
    private let codigo = NSTextField(labelWithString: "")
    private let nota = NSTextField(wrappingLabelWithString: "")
    private let enlaceQR: (String) -> String
    private var cierre: Timer?
    var alCerrar: (() -> Void)?
    var alPedirNuevo: (() -> Void)?

    /// `manual`: la dirección para escribir en Safari sin cámara. `enlaceQR`: lo que lleva el QR para un código.
    init(manual: String, enlaceQR: @escaping (String) -> String) {
        self.enlaceQR = enlaceQR
        ventana = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 300),
                           styleMask: [.titled, .closable], backing: .buffered, defer: false)
        super.init()
        ventana.title = T("Emparejar un iPhone", "Pair an iPhone")
        ventana.isReleasedWhenClosed = false
        ventana.delegate = self
        ventana.level = .floating

        // El QR va sobre blanco y con margen: así la cámara lo lee bien también en modo oscuro.
        let fondo = NSView()
        fondo.wantsLayer = true
        fondo.layer?.backgroundColor = NSColor.white.cgColor
        fondo.layer?.cornerRadius = 14
        qr.imageScaling = .scaleProportionallyDown
        qr.contentTintColor = .systemGreen
        for v in [fondo, qr] { v.translatesAutoresizingMaskIntoConstraints = false }
        fondo.addSubview(qr)
        NSLayoutConstraint.activate([
            fondo.widthAnchor.constraint(equalToConstant: 232), fondo.heightAnchor.constraint(equalToConstant: 232),
            qr.centerXAnchor.constraint(equalTo: fondo.centerXAnchor), qr.centerYAnchor.constraint(equalTo: fondo.centerYAnchor),
            qr.widthAnchor.constraint(equalToConstant: 204), qr.heightAnchor.constraint(equalToConstant: 204)])

        let ancho: CGFloat = 300
        let titulo = NSTextField(labelWithString: T("Escanéalo con la cámara del iPhone", "Scan it with the iPhone’s camera"))
        titulo.font = .systemFont(ofSize: 16, weight: .semibold)
        let explica = NSTextField(wrappingLabelWithString: T(
            "Toca el aviso de la cámara para abrirlo en Safari. Si al iPhone le falta el certificado de "
                + "Escudero, la página te guía para instalarlo. Después se abre Escudero y, desde su ícono, se empareja solo.",
            "Tap the camera’s notification to open it in Safari. If the iPhone doesn’t have Escudero’s certificate "
                + "yet, the page helps you install it. Then Escudero opens and, from its icon, pairs by itself."))
        let raya = NSBox()
        raya.boxType = .separator
        let otro = NSTextField(wrappingLabelWithString: T("¿Sin cámara? En Safari entra a \(manual) y escribe este código:",
                                                           "No camera? In Safari, go to \(manual) and type this code:"))
        otro.isSelectable = true
        for l in [explica, otro, nota] {
            l.font = .systemFont(ofSize: 12)
            l.preferredMaxLayoutWidth = ancho
        }
        explica.textColor = .secondaryLabelColor
        nota.textColor = .secondaryLabelColor
        codigo.font = .monospacedDigitSystemFont(ofSize: 40, weight: .semibold)
        let nuevo = NSButton(title: T("Nuevo código", "New Code"), target: self, action: #selector(pedirNuevo))
        let derecha = NSStackView(views: [titulo, explica, raya, otro, codigo, nota, nuevo])
        derecha.orientation = .vertical
        derecha.alignment = .leading
        derecha.spacing = 8
        derecha.setCustomSpacing(14, after: explica)
        derecha.setCustomSpacing(14, after: raya)
        derecha.setCustomSpacing(12, after: nota)
        derecha.translatesAutoresizingMaskIntoConstraints = false
        derecha.widthAnchor.constraint(equalToConstant: ancho).isActive = true
        raya.widthAnchor.constraint(equalTo: derecha.widthAnchor).isActive = true

        let fila = NSStackView(views: [fondo, derecha])
        fila.orientation = .horizontal
        fila.alignment = .centerY
        fila.spacing = 24
        // Con márgenes fijos alrededor, la ventana toma el alto que piden los textos.
        let contenedor = NSView()
        fila.translatesAutoresizingMaskIntoConstraints = false
        contenedor.addSubview(fila)
        NSLayoutConstraint.activate([
            fila.topAnchor.constraint(equalTo: contenedor.topAnchor, constant: 20),
            fila.bottomAnchor.constraint(equalTo: contenedor.bottomAnchor, constant: -20),
            fila.leadingAnchor.constraint(equalTo: contenedor.leadingAnchor, constant: 24),
            fila.trailingAnchor.constraint(equalTo: contenedor.trailingAnchor, constant: -26)])
        ventana.contentView = contenedor
    }

    private func ajustarTamano() {
        guard let vista = ventana.contentView else { return }
        vista.layoutSubtreeIfNeeded()
        ventana.setContentSize(vista.fittingSize)
    }

    func mostrar(codigo texto: String) {
        actualizar(codigo: texto)
        ajustarTamano()
        ventana.center()
        NSApp.activate()
        ventana.makeKeyAndOrderFront(nil)
        cierre?.invalidate()
        cierre = Timer.scheduledTimer(withTimeInterval: Emparejamiento.vigencia, repeats: false) { [weak self] _ in
            self?.cerrar()
        }
    }

    func actualizar(codigo texto: String) {
        codigo.textColor = .labelColor
        codigo.stringValue = texto.count == 6 ? "\(texto.prefix(3)) \(texto.suffix(3))" : texto
        qr.image = CodigoQR.imagen(enlaceQR(texto), lado: 204)
        let minutos = Int(Emparejamiento.vigencia / 60)
        nota.stringValue = T("El QR y el código sirven una sola vez. Deja esta ventana abierta hasta que el iPhone "
                + "quede emparejado: se cierra sola en \(minutos) minutos.",
            "The QR code and the number work only once. Keep this window open until the iPhone is paired: "
                + "it closes by itself in \(minutos) minutes.")
    }

    func mostrarListo() {
        codigo.textColor = .systemGreen
        codigo.stringValue = T("Listo", "Done")
        qr.image = NSImage(systemSymbolName: "checkmark.circle.fill", accessibilityDescription: T("Listo", "Done"))?
            .withSymbolConfiguration(.init(pointSize: 120, weight: .regular))
        nota.stringValue = T("El iPhone quedó emparejado.", "The iPhone is paired.")
    }

    func cerrar() {
        ventana.close()
    }

    /// Para revisar cómo se ve, sin mostrarla en pantalla (ver --captura-emparejar).
    func guardarImagen(en url: URL, oscura: Bool) -> Bool {
        ventana.appearance = NSAppearance(named: oscura ? .darkAqua : .aqua)
        ajustarTamano()
        guard let marco = ventana.contentView?.superview else { return false }
        marco.layoutSubtreeIfNeeded()
        guard let rep = marco.bitmapImageRepForCachingDisplay(in: marco.bounds) else { return false }
        marco.cacheDisplay(in: marco.bounds, to: rep)
        guard let datos = rep.representation(using: .png, properties: [:]) else { return false }
        return (try? datos.write(to: url)) != nil
    }

    @objc private func pedirNuevo() {
        alPedirNuevo?()
    }

    func windowWillClose(_ notification: Notification) {
        cierre?.invalidate()
        alCerrar?()
    }
}
