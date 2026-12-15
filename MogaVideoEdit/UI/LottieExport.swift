import AppKit
import UniformTypeIdentifiers

/// MOGA: File > Export Lottie… (ver `Engine/LottieExporter.swift`).
@MainActor
extension EditorModel {
    func exportLottie() {
        let result: LottieExporter.Result
        do {
            result = try LottieExporter.export(project)
        } catch {
            let alert = NSAlert()
            alert.messageText = "No se puede exportar a Lottie"
            alert.informativeText = error.localizedDescription
            alert.runModal()
            return
        }

        let panel = NSSavePanel()
        panel.title = "Export Lottie"
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = ((project.exportName ?? "Moga Video Edit") as NSString).deletingPathExtension + ".json"
        if let dir = project.exportDir { panel.directoryURL = URL(fileURLWithPath: dir) }
        guard panel.runModal() == .OK, let url = panel.url else { return }

        do {
            try result.json.write(to: url, options: .atomic)
        } catch {
            let alert = NSAlert(error: error)
            alert.runModal()
            return
        }

        let alert = NSAlert()
        alert.messageText = "Lottie exportado (\(result.layers) capas)"
        alert.informativeText = result.warnings.isEmpty
            ? url.lastPathComponent
            : url.lastPathComponent + "\n\nNo se pudo expresar en Lottie:\n• " + result.warnings.joined(separator: "\n• ")
        alert.runModal()
    }
}
