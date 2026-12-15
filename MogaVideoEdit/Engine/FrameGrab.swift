import AVFoundation
import Foundation

/// MOGA: sacar cuadros exactos de un archivo.
///
/// Al pasar de un `Double` de segundos a un `CMTime`, el redondeo puede dejar el tiempo un tic antes del cuadro
/// pedido: con `22.0/30.0` en 1/600 sale 439/600 en vez de 440/600, y el generador devuelve el cuadro anterior.
/// Por eso el tiempo se redondea al tic y se pide una tolerancia de un tic: el cuadro que sale es el pedido.
enum FrameGrab {
    /// Las TICs por segundo con las que se redondean los tiempos.
    static let ticks: Int64 = 600

    /// El tiempo del archivo, redondeado al tic.
    static func time(_ seconds: Double) -> CMTime {
        CMTime(value: CMTimeValue((max(seconds, 0) * Double(ticks)).rounded()), timescale: CMTimeScale(ticks))
    }

    /// El generador, con el tamaño máximo pedido y sin inventarse el cuadro vecino.
    static func generator(for asset: AVAsset, maxSize: CGSize) -> AVAssetImageGenerator {
        let gen = AVAssetImageGenerator(asset: asset)
        gen.appliesPreferredTrackTransform = true
        gen.maximumSize = maxSize
        let tick = CMTime(value: 1, timescale: CMTimeScale(ticks))
        gen.requestedTimeToleranceBefore = tick
        gen.requestedTimeToleranceAfter = tick
        return gen
    }
}
