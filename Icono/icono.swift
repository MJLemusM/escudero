import AppKit

// Ícono de Escudero: el brote con cara y cuerpo de botón (propuesta C, elegida el 13-12-2026).
//
//   icono <carpeta.iconset> <icono-iphone.png>
//
// Lo corre `./construir.sh icono`, que después arma Recursos/AppIcon.icns con iconutil.
// El dibujo está en un espacio de 1024 × 1024 con el eje y hacia abajo.

func c(_ hex: UInt32, _ a: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: a)
}

func degradado(_ p: NSBezierPath, _ arriba: UInt32, _ abajo: UInt32) {
    NSGradient(starting: c(arriba), ending: c(abajo))!.draw(in: p, angle: 90)
}

/// La sombra se mide en píxeles reales (no la escala el dibujo), por eso se multiplica por k.
func sombra(_ k: CGFloat, _ dy: CGFloat, _ blur: CGFloat, _ alfa: CGFloat, _ dibujo: () -> Void) {
    NSGraphicsContext.saveGraphicsState()
    let s = NSShadow()
    s.shadowOffset = NSSize(width: 0, height: -dy * k)
    s.shadowBlurRadius = blur * k
    s.shadowColor = NSColor(white: 0, alpha: alfa)
    s.set()
    dibujo()
    NSGraphicsContext.restoreGraphicsState()
}

func rr(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ r: CGFloat) -> NSBezierPath {
    NSBezierPath(roundedRect: NSRect(x: x, y: y, width: w, height: h), xRadius: r, yRadius: r)
}

func hoja(_ b: NSPoint, _ p: NSPoint, _ ancho: CGFloat) -> NSBezierPath {
    let dx = p.x - b.x, dy = p.y - b.y
    let l = hypot(dx, dy)
    let nx = -dy / l, ny = dx / l
    let h = NSBezierPath()
    h.move(to: b)
    h.curve(to: p,
            controlPoint1: NSPoint(x: b.x + dx * 0.2 + nx * ancho, y: b.y + dy * 0.2 + ny * ancho),
            controlPoint2: NSPoint(x: b.x + dx * 0.7 + nx * ancho * 0.8, y: b.y + dy * 0.7 + ny * ancho * 0.8))
    h.curve(to: b,
            controlPoint1: NSPoint(x: b.x + dx * 0.7 - nx * ancho * 0.8, y: b.y + dy * 0.7 - ny * ancho * 0.8),
            controlPoint2: NSPoint(x: b.x + dx * 0.2 - nx * ancho, y: b.y + dy * 0.2 - ny * ancho))
    h.close()
    return h
}

func arte(_ k: CGFloat) {
    degradado(NSBezierPath(rect: NSRect(x: 0, y: 0, width: 1024, height: 1024)), 0x2D3532, 0x121615)
    NSGradient(starting: c(0x5DCAA5, 0.24), ending: c(0x5DCAA5, 0))!
        .draw(fromCenter: NSPoint(x: 512, y: 610), radius: 0, toCenter: NSPoint(x: 512, y: 610), radius: 470, options: [])
    // Tallo y hojas, detrás de la cabeza.
    let tallo = NSBezierPath()
    tallo.move(to: NSPoint(x: 512, y: 430))
    tallo.line(to: NSPoint(x: 512, y: 336))
    tallo.lineWidth = 34
    tallo.lineCapStyle = .round
    c(0x7DB23D).setStroke()
    tallo.stroke()
    for (b, t, a) in [(NSPoint(x: 506, y: 356), NSPoint(x: 288, y: 210), CGFloat(84)),
                      (NSPoint(x: 518, y: 342), NSPoint(x: 746, y: 186), CGFloat(88))] {
        let h = hoja(b, t, a)
        sombra(k, 8, 22, 0.28) { c(0x7DB33C).setFill(); h.fill() }
        degradado(h, 0xC6EA7E, 0x79AF38)
        let vena = NSBezierPath()
        vena.move(to: b)
        vena.line(to: NSPoint(x: b.x + (t.x - b.x) * 0.8, y: b.y + (t.y - b.y) * 0.8))
        vena.lineWidth = 9
        vena.lineCapStyle = .round
        c(0x5E8F2A, 0.55).setStroke()
        vena.stroke()
    }
    // Cuerpo de botón: el borde de abajo, más oscuro, y la cara.
    let base = NSBezierPath(roundedRect: NSRect(x: 242, y: 444, width: 540, height: 458), xRadius: 240, yRadius: 220)
    sombra(k, 30, 60, 0.45) { c(0x2E8A6A).setFill(); base.fill() }
    let cara = NSBezierPath(roundedRect: NSRect(x: 242, y: 406, width: 540, height: 452), xRadius: 240, yRadius: 216)
    degradado(cara, 0x9BEBCD, 0x46B48D)
    NSGradient(starting: c(0xFFFFFF, 0.34), ending: c(0xFFFFFF, 0))!
        .draw(in: NSBezierPath(ovalIn: NSRect(x: 322, y: 432, width: 300, height: 120)), angle: 90)
    // Ojos, mejillas y sonrisa.
    for x in [CGFloat(428), CGFloat(596)] {
        c(0x10291F).setFill()
        rr(x - 30, 586, 60, 100, 30).fill()
        c(0xFFFFFF, 0.9).setFill()
        NSBezierPath(ovalIn: NSRect(x: x - 14, y: 600, width: 20, height: 20)).fill()
    }
    c(0xF49B8C, 0.45).setFill()
    NSBezierPath(ovalIn: NSRect(x: 326, y: 700, width: 84, height: 40)).fill()
    NSBezierPath(ovalIn: NSRect(x: 614, y: 700, width: 84, height: 40)).fill()
    let boca = NSBezierPath()
    boca.move(to: NSPoint(x: 486, y: 716))
    boca.curve(to: NSPoint(x: 538, y: 716), controlPoint1: NSPoint(x: 496, y: 744), controlPoint2: NSPoint(x: 528, y: 744))
    boca.lineWidth = 12
    boca.lineCapStyle = .round
    c(0x10291F).setStroke()
    boca.stroke()
}

func png(_ lado: Int, _ dibujo: () -> Void) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: lado, pixelsHigh: lado, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)!
    dibujo()
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

/// Pone el dibujo (1024 × 1024, y hacia abajo) dentro del cuadro r del lienzo.
func dibujarEn(_ r: NSRect) {
    let t = NSAffineTransform()
    t.translateX(by: r.minX, yBy: r.maxY)
    t.scaleX(by: r.width / 1024, yBy: -r.height / 1024)
    t.concat()
    arte(r.width / 1024)
}

/// Mac: el cuadrado redondeado de macOS (824 de 1024, con margen y una sombra suave).
func iconoMac(_ lado: Int) -> Data {
    png(lado) {
        let e = CGFloat(lado) / 1024
        let r = NSRect(x: 100 * e, y: 100 * e, width: 824 * e, height: 824 * e)
        let forma = NSBezierPath(roundedRect: r, xRadius: 185 * e, yRadius: 185 * e)
        NSGraphicsContext.saveGraphicsState()
        let s = NSShadow()
        s.shadowOffset = NSSize(width: 0, height: -10 * e)
        s.shadowBlurRadius = 20 * e
        s.shadowColor = NSColor(white: 0, alpha: 0.3)
        s.set()
        NSColor.black.setFill()
        forma.fill()
        NSGraphicsContext.restoreGraphicsState()
        NSGraphicsContext.saveGraphicsState()
        forma.addClip()
        dibujarEn(r)
        NSGraphicsContext.restoreGraphicsState()
    }
}

/// iPhone: el cuadrado entero, sin transparencias (iOS le redondea las esquinas).
func iconoIPhone(_ lado: Int) -> Data {
    png(lado) { dibujarEn(NSRect(x: 0, y: 0, width: lado, height: lado)) }
}

let args = CommandLine.arguments
guard args.count == 3 else {
    print("Uso: icono <carpeta.iconset> <icono-iphone.png>")
    exit(2)
}
let carpeta = URL(fileURLWithPath: args[1], isDirectory: true)
try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
let tamanos: [(String, Int)] = [("16x16", 16), ("16x16@2x", 32), ("32x32", 32), ("32x32@2x", 64),
                                ("128x128", 128), ("128x128@2x", 256), ("256x256", 256), ("256x256@2x", 512),
                                ("512x512", 512), ("512x512@2x", 1024)]
for (nombre, lado) in tamanos {
    try iconoMac(lado).write(to: carpeta.appendingPathComponent("icon_\(nombre).png"))
}
try iconoIPhone(180).write(to: URL(fileURLWithPath: args[2]))
