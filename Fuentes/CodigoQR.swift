import AppKit
import CoreImage

/// Código QR (negro sobre blanco) para la ventana «Emparejar un iPhone»: lo lee la cámara del iPhone.
enum CodigoQR {
    /// `lado`: tamaño máximo en puntos. Se dibuja al doble de píxeles y sin suavizar, para que se vea nítido.
    static func imagen(_ texto: String, lado: CGFloat) -> NSImage? {
        guard let filtro = CIFilter(name: "CIQRCodeGenerator") else { return nil }
        filtro.setValue(Data(texto.utf8), forKey: "inputMessage")
        filtro.setValue("M", forKey: "inputCorrectionLevel")
        guard let qr = filtro.outputImage, qr.extent.width > 0 else { return nil }
        let escala = max(1, (lado * 2 / qr.extent.width).rounded(.down))
        let grande = qr.transformed(by: CGAffineTransform(scaleX: escala, y: escala))
        guard let cg = CIContext().createCGImage(grande, from: grande.extent) else { return nil }
        return NSImage(cgImage: cg, size: NSSize(width: CGFloat(cg.width) / 2, height: CGFloat(cg.height) / 2))
    }

    /// Lee los QR de una imagen (para revisar la ventana en las pruebas).
    static func leer(_ url: URL) -> [String] {
        guard let imagen = CIImage(contentsOf: url),
              let detector = CIDetector(ofType: CIDetectorTypeQRCode, context: nil,
                                        options: [CIDetectorAccuracy: CIDetectorAccuracyHigh]) else { return [] }
        return detector.features(in: imagen).compactMap { ($0 as? CIQRCodeFeature)?.messageString }
    }
}
