import AppKit

/// Ventana con las mismas opciones del menú de la hojita. Aparece cuando abres Escudero
/// desde Spotlight o el Finder, por si macOS no muestra la hojita en la barra de menús.
final class VentanaOpciones: NSObject, NSWindowDelegate {
    private static let ancho: CGFloat = 460
    private let ventana: NSWindow
    private let pila = NSStackView()
    private let emparejados = NSTextField(labelWithString: "")
    private let olvidar = NSButton(title: T("Olvidar los iPhones emparejados…", "Forget the Paired iPhones…"), target: nil, action: nil)
    private let permisoIcono = NSImageView()
    private let permiso = NSTextField(labelWithString: "")
    private let darPermiso = NSButton(title: T("Dar permiso de Accesibilidad…", "Allow Accessibility…"), target: nil, action: nil)
    private let copiar = NSButton(title: T("Copiar", "Copy"), target: nil, action: nil)
    private let enlace = NSTextField(labelWithString: "")
    private let cifradoIcono = NSImageView()
    private let cifradoTexto = NSTextField(wrappingLabelWithString: "")
    private let huellaNota = NSTextField(labelWithString: T(
        "Huella del certificado (SHA-256), para compararla en el iPhone:",
        "Certificate fingerprint (SHA-256), to compare on the iPhone:"))
    private let huella = NSTextField(labelWithString: "")
    private let inicio = NSButton(checkboxWithTitle: T("Abrir Escudero al iniciar sesión en el Mac",
                                                       "Open Escudero when you log in to the Mac"),
                                  target: nil, action: nil)
    private let inicioAviso = NSTextField(wrappingLabelWithString: "")
    private let idioma = NSPopUpButton(frame: .zero, pullsDown: false)
    private let desbIcono = NSImageView()
    private let desbTexto = NSTextField(wrappingLabelWithString: "")
    private let desbAviso = NSTextField(wrappingLabelWithString: "")
    private let desbGuardar = NSButton(title: T("Volver a guardar la contraseña…", "Save the Password Again…"), target: nil, action: nil)
    private let desbActivar = NSButton(title: T("Activar…", "Turn On…"), target: nil, action: nil)
    private let desbAgregar = NSButton(title: T("Agregar un iPhone…", "Add an iPhone…"), target: nil, action: nil)
    private let desbEsperar = NSButton(title: T("Dejar de esperar", "Stop Waiting"), target: nil, action: nil)
    private let desbApagar = NSButton(title: T("Apagar…", "Turn Off…"), target: nil, action: nil)
    private var ultimo: (iphones: Int, acceso: Bool, cifrado: Cifrado, desbloqueo: Desbloqueo)?

    /// Lo que muestra la sección «Desbloquear el Mac».
    struct Desbloqueo: Equatable {
        var activo = false          // la contraseña está guardada
        var esperando = false       // el Mac espera que un iPhone cree su llave
        var iphones: [String] = []  // los que tienen llave
        var aviso = ""              // lo que falta (en naranjo)
        var hayQueGuardar = false   // volver a guardar la contraseña (después de actualizar, o de la pausa)
    }

    /// Lo que muestra la sección «Conexión cifrada».
    struct Cifrado: Equatable {
        var listo = false       // el servidor cifrado está abierto
        var solo = false        // un iPhone ya se emparejó por ella: el panel sin cifrar está apagado
        var huella = ""         // SHA-256 del certificado raíz («3F A2 91 …»)
        var error = ""
        var direccion = ""      // la dirección del panel que hay que usar en el iPhone
    }
    private var centrada = false
    var alCopiar: (() -> Void)?
    var alEmparejar: (() -> Void)?
    var alOlvidar: (() -> Void)?
    var alDarPermiso: (() -> Void)?
    var alCambiarInicio: ((Bool) -> Void)?
    var alSalir: (() -> Void)?
    /// Los textos se arman al crear la ventana: al cambiar el idioma, el delegado la cierra y la crea otra vez.
    var alCambiarIdioma: ((Idioma.Eleccion) -> Void)?
    var alActivarDesbloqueo: (() -> Void)?      // «Activar…» y «Volver a guardar la contraseña…»
    var alAgregarIphone: (() -> Void)?
    var alDejarDeEsperar: (() -> Void)?
    var alApagarDesbloqueo: (() -> Void)?

    var visible: Bool { ventana.isVisible }
    var esquina: NSPoint { NSPoint(x: ventana.frame.minX, y: ventana.frame.maxY) }

    static func cuantos(_ n: Int) -> String {
        n == 0 ? T("Ningún iPhone emparejado", "No paired iPhones")
            : n == 1 ? T("1 iPhone emparejado", "1 paired iPhone") : T("\(n) iPhones emparejados", "\(n) paired iPhones")
    }

    init(direccion: String) {
        ventana = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 460, height: 340),
                           styleMask: [.titled, .closable], backing: .buffered, defer: false)
        super.init()
        ventana.title = "Escudero"
        ventana.isReleasedWhenClosed = false
        ventana.delegate = self

        // Cabecera: el ícono de la app, el mismo que se ve en Spotlight.
        let hoja = NSImageView()
        hoja.image = NSApplication.shared.applicationIconImage
        hoja.imageScaling = .scaleProportionallyUpOrDown
        hoja.widthAnchor.constraint(equalToConstant: 44).isActive = true
        hoja.heightAnchor.constraint(equalToConstant: 44).isActive = true
        let nombre = NSTextField(labelWithString: "Escudero")
        nombre.font = .boldSystemFont(ofSize: 17)
        let donde = NSTextField(labelWithString: T("El panel del iPhone está en:", "The iPhone panel is at:"))
        donde.textColor = .secondaryLabelColor
        enlace.stringValue = direccion
        enlace.font = .monospacedSystemFont(ofSize: 13, weight: .medium)
        enlace.isSelectable = true
        copiar.target = self
        copiar.action = #selector(tocarCopiar)
        copiar.controlSize = .small
        let cabecera = fila([hoja, columna([nombre, donde, fila([enlace, copiar], 8)], 3)], 14)

        olvidar.target = self
        olvidar.action = #selector(tocarOlvidar)
        let emparejar = NSButton(title: T("Emparejar un iPhone…", "Pair an iPhone…"), target: self, action: #selector(tocarEmparejar))
        let iphone = columna([titulo("iPhone"), emparejados, fila([emparejar, olvidar], 8)], 6)

        darPermiso.target = self
        darPermiso.action = #selector(tocarDarPermiso)
        let acceso = columna([titulo(T("Accesibilidad", "Accessibility")), fila([permisoIcono, permiso], 6), darPermiso], 6)

        inicio.target = self
        inicio.action = #selector(tocarInicio)
        inicioAviso.font = .systemFont(ofSize: 11)
        inicioAviso.textColor = .systemOrange
        inicioAviso.preferredMaxLayoutWidth = VentanaOpciones.ancho - 48
        inicioAviso.isHidden = true
        let arranque = columna([titulo(T("Al encender el Mac", "When the Mac starts")), inicio, inicioAviso], 6)

        for e in Idioma.Eleccion.allCases { idioma.addItem(withTitle: e.nombre) }
        idioma.selectItem(at: Idioma.Eleccion.allCases.firstIndex(of: Idioma.eleccion) ?? 0)
        idioma.target = self
        idioma.action = #selector(tocarIdioma)
        // En los dos idiomas: así se encuentra aunque no entiendas el que está puesto.
        let lengua = columna([titulo("Idioma · Language"), idioma], 6)

        cifradoTexto.preferredMaxLayoutWidth = VentanaOpciones.ancho - 48 - 22
        cifradoIcono.setContentHuggingPriority(.required, for: .horizontal)
        huellaNota.font = .systemFont(ofSize: 11)
        huellaNota.textColor = .secondaryLabelColor
        huella.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        huella.textColor = .secondaryLabelColor
        huella.isSelectable = true
        let filaCifrado = fila([cifradoIcono, cifradoTexto], 6)
        filaCifrado.alignment = .top
        let conexion = columna([titulo(T("Conexión cifrada", "Encrypted connection")), filaCifrado, columna([huellaNota, huella], 2)], 6)

        desbTexto.preferredMaxLayoutWidth = VentanaOpciones.ancho - 48 - 22
        desbIcono.setContentHuggingPriority(.required, for: .horizontal)
        desbAviso.font = .systemFont(ofSize: 11)
        desbAviso.textColor = .systemOrange
        desbAviso.preferredMaxLayoutWidth = VentanaOpciones.ancho - 48
        for (boton, accion) in [(desbGuardar, #selector(tocarActivarDesbloqueo)),
                                (desbActivar, #selector(tocarActivarDesbloqueo)),
                                (desbAgregar, #selector(tocarAgregarIphone)),
                                (desbEsperar, #selector(tocarDejarDeEsperar)),
                                (desbApagar, #selector(tocarApagarDesbloqueo))] {
            boton.target = self
            boton.action = accion
        }
        let filaDesb = fila([desbIcono, desbTexto], 6)
        filaDesb.alignment = .top
        let desbloquear = columna([titulo(T("Desbloquear el Mac", "Unlock the Mac")), filaDesb, desbAviso, desbGuardar,
                                   fila([desbActivar, desbAgregar, desbEsperar, desbApagar], 8)], 6)

        let nota = NSTextField(wrappingLabelWithString: T(
            "¿No ves la hojita en la barra de menús? Revisa Configuración del Sistema › Barra de menús › "
                + "«Permitir en la barra de menús». Esta ventana vuelve cada vez que abres Escudero desde Spotlight.",
            "Can’t see the leaf in the menu bar? Check System Settings › Menu Bar › “Allow in the Menu Bar”. "
                + "This window comes back every time you open Escudero from Spotlight."))
        nota.font = .systemFont(ofSize: 11)
        nota.textColor = .secondaryLabelColor
        nota.preferredMaxLayoutWidth = VentanaOpciones.ancho - 48

        let salir = NSButton(title: T("Salir de Escudero", "Quit Escudero"), target: self, action: #selector(tocarSalir))
        let cerrar = NSButton(title: T("Cerrar", "Close"), target: self, action: #selector(tocarCerrar))
        cerrar.keyEquivalent = "\r"
        let relleno = NSView()
        relleno.setContentHuggingPriority(NSLayoutConstraint.Priority(1), for: .horizontal)
        let pie = fila([salir, relleno, cerrar], 8)

        let raya1 = NSBox()
        raya1.boxType = .separator
        let raya2 = NSBox()
        raya2.boxType = .separator
        pila.orientation = .vertical
        pila.alignment = .leading
        pila.spacing = 14
        pila.edgeInsets = NSEdgeInsets(top: 20, left: 24, bottom: 20, right: 24)
        for v in [cabecera, raya1, iphone, acceso, arranque, lengua, conexion, desbloquear, raya2, nota, pie] {
            pila.addArrangedSubview(v)
        }
        // Ancho fijo: el NSStackView solo, al calcular su tamaño, dejaba filas pasadas del margen.
        pila.widthAnchor.constraint(equalToConstant: VentanaOpciones.ancho).isActive = true
        for v in [raya1, raya2, pie] {
            v.widthAnchor.constraint(equalTo: pila.widthAnchor, constant: -48).isActive = true
        }
        ventana.contentView = pila
    }

    /// Pone al día los iPhones emparejados, el permiso, la apertura al iniciar sesión, la conexión
    /// cifrada y el desbloqueo con Face ID. Si nada cambió, no toca la ventana.
    func refrescar(emparejados n: Int, accesibilidad: Bool, cifrado c: Cifrado,
                   inicioActivo: Bool = false, avisoInicio: String = "", desbloqueo d: Desbloqueo = Desbloqueo()) {
        // La casilla va siempre al día: si macOS no aceptó el cambio, vuelve a como está de verdad.
        inicio.state = inicioActivo ? .on : .off
        if inicioAviso.stringValue != avisoInicio {
            inicioAviso.stringValue = avisoInicio
            inicioAviso.isHidden = avisoInicio.isEmpty
            ajustarTamano()
        }
        if let u = ultimo, u.iphones == n, u.acceso == accesibilidad, u.cifrado == c, u.desbloqueo == d { return }
        ultimo = (n, accesibilidad, c, d)
        pintarDesbloqueo(d, cifrada: c.listo)
        if !c.direccion.isEmpty { enlace.stringValue = c.direccion }
        let (simbolo, color, texto): (String, NSColor, String) = {
            switch (c.listo, c.solo) {
            case (true, true):
                return ("lock.fill", .systemGreen,
                        T("Activa: el iPhone usa la conexión cifrada y el panel sin cifrar quedó apagado.",
                          "On: the iPhone uses the encrypted connection and the unencrypted panel is turned off."))
            case (true, false):
                return ("lock.open.fill", .systemOrange,
                        T("Lista en el Mac, pero el iPhone aún no la usa. En el panel del iPhone abre los ajustes "
                            + "(toca a Clawd o la chispa, arriba a la izquierda) › «Cifrar la conexión».",
                          "Ready on the Mac, but the iPhone isn’t using it yet. In the iPhone panel, open the settings "
                            + "(tap Clawd or the spark, at the top left) › “Encrypt the connection”."))
            case (false, true):
                return ("exclamationmark.triangle.fill", .systemRed,
                        T("El iPhone usa la conexión cifrada, pero no pude abrirla",
                          "The iPhone uses the encrypted connection, but it couldn’t be opened")
                        + (c.error.isEmpty ? "" : " (\(c.error))")
                        + T(". Sal de Escudero y vuelve a abrirlo.", ". Quit Escudero and open it again."))
            case (false, false):
                return c.error.isEmpty
                    ? ("hourglass", .secondaryLabelColor, T("Preparando el certificado…", "Preparing the certificate…"))
                    : ("exclamationmark.triangle.fill", .systemOrange, T("No está disponible", "Not available") + ": \(c.error).")
            }
        }()
        cifradoIcono.image = NSImage(systemSymbolName: simbolo, accessibilityDescription: nil)
        cifradoIcono.contentTintColor = color
        cifradoTexto.stringValue = texto
        huella.stringValue = c.huella.split(separator: " ").prefix(16).joined(separator: " ") + " …"
        huella.isHidden = c.huella.isEmpty
        huellaNota.isHidden = c.huella.isEmpty
        emparejados.stringValue = VentanaOpciones.cuantos(n)
        olvidar.isHidden = n == 0
        permisoIcono.image = NSImage(systemSymbolName: accesibilidad ? "checkmark.circle.fill"
                                                                     : "exclamationmark.triangle.fill",
                                     accessibilityDescription: nil)
        permisoIcono.contentTintColor = accesibilidad ? .systemGreen : .systemOrange
        permiso.stringValue = accesibilidad
            ? T("Permiso activo.", "Allowed.")
            : T("Falta el permiso: los atajos y los títulos aún no funcionan.",
                "Not allowed yet: shortcuts and window titles won’t work.")
        darPermiso.isHidden = accesibilidad
        ajustarTamano()
    }

    private func pintarDesbloqueo(_ d: Desbloqueo, cifrada: Bool) {
        let nombres = d.iphones.joined(separator: ", ")
        let (simbolo, color, texto): (String, NSColor, String) = {
            if !d.activo {
                return ("faceid", .secondaryLabelColor,
                        T("Desbloquea el Mac desde el iPhone con Face ID. Escudero guarda tu contraseña en el llavero "
                            + "de este Mac y la escribe en la pantalla de bloqueo solo después de que el iPhone confirma "
                            + "tu cara.",
                          "Unlock the Mac from the iPhone with Face ID. Escudero keeps your password in this Mac’s "
                            + "keychain and types it on the lock screen only after the iPhone recognizes your face.")
                        + (cifrada ? "" : T(" Necesita la conexión cifrada.", " It needs the encrypted connection.")))
            }
            if d.esperando {
                return ("hourglass", .systemBlue,
                        T("Ahora, en el iPhone: abre Escudero y toca «Activar el desbloqueo con Face ID» (abajo, en el "
                            + "panel). También está en los ajustes del panel (toca a Clawd). Espero 5 minutos.",
                          "Now, on the iPhone: open Escudero and tap “Turn on Face ID unlock” (at the bottom of the "
                            + "panel). It’s also in the panel’s settings (tap Clawd). Waiting for 5 minutes."))
            }
            if d.iphones.isEmpty {
                return ("exclamationmark.triangle.fill", .systemOrange,
                        T("Falta crear la llave en el iPhone: toca «Agregar un iPhone…» y sigue los pasos en el iPhone.",
                          "The iPhone still needs its key: click “Add an iPhone…” and follow the steps on the iPhone."))
            }
            return d.aviso.isEmpty
                ? ("checkmark.circle.fill", .systemGreen,
                   T("Activo para \(nombres). Con el Mac bloqueado, el panel muestra «Desbloquear el Mac».",
                     "On for \(nombres). When the Mac is locked, the panel shows “Unlock the Mac”."))
                : ("exclamationmark.triangle.fill", .systemOrange,
                   T("Activo para \(nombres), pero falta algo:", "On for \(nombres), but something is missing:"))
        }()
        desbIcono.image = NSImage(systemSymbolName: simbolo, accessibilityDescription: nil)
        desbIcono.contentTintColor = color
        desbTexto.stringValue = texto
        desbAviso.stringValue = d.aviso
        desbAviso.isHidden = !d.activo || d.aviso.isEmpty
        desbGuardar.isHidden = !(d.activo && d.hayQueGuardar)
        desbActivar.isHidden = d.activo
        desbAgregar.isHidden = !d.activo || d.esperando
        desbAgregar.title = d.iphones.isEmpty ? T("Agregar un iPhone…", "Add an iPhone…")
                                              : T("Agregar otro iPhone…", "Add Another iPhone…")
        desbEsperar.isHidden = !(d.activo && d.esperando)
        desbApagar.isHidden = !d.activo
    }

    func mostrar(en esquina: NSPoint? = nil) {
        ajustarTamano()
        if let esquina {
            ventana.setFrameTopLeftPoint(esquina)
            centrada = true
        }
        if !centrada {
            ventana.center()
            centrada = true
        }
        NSApp.activate()
        ventana.makeKeyAndOrderFront(nil)
    }

    /// Ajusta la ventana a lo que muestra, sin mover su borde de arriba.
    private func ajustarTamano() {
        let marco = ventana.frameRect(forContentRect: NSRect(origin: .zero, size: pila.fittingSize))
        guard marco.size != ventana.frame.size else { return }
        ventana.setFrame(NSRect(x: ventana.frame.minX, y: ventana.frame.maxY - marco.height,
                                width: marco.width, height: marco.height), display: ventana.isVisible)
    }

    /// Dibuja la ventana en un PNG sin mostrarla (para revisar cómo se ve).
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

    private func fila(_ vistas: [NSView], _ espacio: CGFloat) -> NSStackView {
        let s = NSStackView(views: vistas)
        s.orientation = .horizontal
        s.alignment = .centerY
        s.spacing = espacio
        return s
    }

    private func columna(_ vistas: [NSView], _ espacio: CGFloat) -> NSStackView {
        let s = NSStackView(views: vistas)
        s.orientation = .vertical
        s.alignment = .leading
        s.spacing = espacio
        return s
    }

    private func titulo(_ texto: String) -> NSTextField {
        let t = NSTextField(labelWithString: texto.uppercased())
        t.font = .systemFont(ofSize: 11, weight: .semibold)
        t.textColor = .secondaryLabelColor
        return t
    }

    @objc private func tocarCopiar() {
        alCopiar?()
        copiar.title = T("Copiada", "Copied")
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in self?.copiar.title = T("Copiar", "Copy") }
    }

    @objc private func tocarEmparejar() { alEmparejar?() }
    @objc private func tocarOlvidar() { alOlvidar?() }
    @objc private func tocarDarPermiso() { alDarPermiso?() }
    @objc private func tocarInicio() { alCambiarInicio?(inicio.state == .on) }
    @objc private func tocarSalir() { alSalir?() }
    @objc private func tocarActivarDesbloqueo() { alActivarDesbloqueo?() }
    @objc private func tocarAgregarIphone() { alAgregarIphone?() }
    @objc private func tocarDejarDeEsperar() { alDejarDeEsperar?() }
    @objc private func tocarApagarDesbloqueo() { alApagarDesbloqueo?() }
    @objc private func tocarCerrar() { cerrar() }
    @objc private func tocarIdioma() {
        let i = idioma.indexOfSelectedItem
        if Idioma.Eleccion.allCases.indices.contains(i) { alCambiarIdioma?(Idioma.Eleccion.allCases[i]) }
    }

    func cerrar() { ventana.close() }
}
