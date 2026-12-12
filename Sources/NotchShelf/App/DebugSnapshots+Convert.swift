import AppKit
import SwiftUI

extension DebugSnapshots {
    /// The Convert tab empty, with files and options, and the Data workspace.
    static func convertSnapshots(model: AppModel, dir: URL) async {
        func wait(_ seconds: Double) async { try? await Task.sleep(for: .seconds(seconds)) }
        let notch = model.notch
        let settings = AppSettings.shared
        let center = ToolCenter.shared
        let savedEnabled = settings.enabledTools
        settings.enabledTools = center.tools.map(\.id)
        center.sync()
        let tool = center.convert
        let samples = FileManager.default.temporaryDirectory.appendingPathComponent("NotchShelfConvertSnaps")
        try? FileManager.default.createDirectory(at: samples, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: samples) }

        notch.lockInteraction()
        tool.clear()
        notch.expand(tab: .convert, pin: true)
        await wait(1.2)
        snap(notch.debugContentView, to: dir, name: "40-convert-empty")

        let video = samples.appendingPathComponent("Holiday clip.mov")
        _ = await SelfTest.makeTestVideo(at: video, seconds: 1, fps: 30, withAudio: true)
        tool.add([video])
        tool.selectedID = "video.mp4"
        tool.options.videoHeight = 1080
        await wait(1.0)
        snap(notch.debugContentView, to: dir, name: "41-convert-video")

        let pdf = samples.appendingPathComponent("Contract.pdf")
        let doc = NSMutableAttributedString(string: "Contract\nSigned copy.\n")
        try? PDFPrinter.pdf(from: doc, to: pdf)
        tool.clear()
        tool.add([pdf])
        tool.selectedID = "pdf.lock"
        await wait(1.0)
        snap(notch.debugContentView, to: dir, name: "42-convert-pdf-password")

        let csv = samples.appendingPathComponent("Sales.csv")
        try? "region,amount\nEurope,120\nAsia,98\n".write(to: csv, atomically: true, encoding: .utf8)
        tool.clear()
        tool.add([csv])
        tool.selectedID = "table.json"
        ConvertQueue.shared.start(ConvertRegistry.conversion(id: "table.json")!, files: [csv],
                                  store: ShelfStore(label: "Snap", persistenceURL: nil), askForMissing: false)
        await wait(1.5)
        snap(notch.debugContentView, to: dir, name: "43-convert-job-done")
        ConvertQueue.shared.clearFinished()

        // Long choices in the narrowest notch (Convert the only tool tab): the cards must stay
        // inside it.
        settings.enabledTools = [tool.id]
        center.sync()
        let notes = samples.appendingPathComponent("CONVERSIONS.md")
        try? "# Notes\nSome text.\n".write(to: notes, atomically: true, encoding: .utf8)
        tool.clear()
        tool.add([notes])
        tool.selectedID = "text.crlf"
        await wait(1.0)
        snap(notch.debugContentView, to: dir, name: "47-convert-long-choice")
        tool.selectedID = "text.speech"
        await wait(0.8)
        snap(notch.debugContentView, to: dir, name: "48-convert-voice-option")
        tool.selectedID = "doc.docx"
        await wait(0.8)
        snap(notch.debugContentView, to: dir, name: "48b-convert-markdown-word")
        tool.selectedID = nil
        await wait(0.8)
        snap(notch.debugContentView, to: dir, name: "48c-convert-markdown-nothing-picked")
        // An image has the most formats: they wrap and, past two rows, scroll.
        let photo = samples.appendingPathComponent("Photo.png")
        if let image = NSImage(systemSymbolName: "photo", accessibilityDescription: nil),
           let tiff = image.tiffRepresentation, let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
            try? png.write(to: photo)
        }
        tool.clear()
        tool.add([photo])
        tool.selectedID = "image.jpeg"
        await wait(0.8)
        snap(notch.debugContentView, to: dir, name: "48d-convert-image-narrow")
        settings.enabledTools = center.tools.map(\.id)
        center.sync()

        tool.clear()
        notch.unlockInteraction()
        notch.collapse()

        // The closed notch while a file is dragged right of the camera: Convert's side is lit.
        await wait(0.8)
        notch.vm.dragTab = .convert
        notch.vm.incomingDrag = true
        notch.recomputeActivity()
        await wait(0.8)
        snap(notch.debugContentView, to: dir, name: "49-drag-hint-convert-side")
        notch.vm.incomingDrag = false
        notch.vm.dragTab = nil
        notch.recomputeActivity()

        DataWorkspace.shared.show(text: "{\n  // settings\n  name: 'NotchShelf',\n  tags: ['shelf', 'convert',],\n  version: 2\n}")
        DataWorkspace.shared.model.transformID = "to.yaml"
        await wait(1.2)
        snap(NSApp.windows.first { $0.title == "Data Workspace" }?.contentView, to: dir, name: "44-data-workspace")
        DataWorkspace.shared.model.input = "{\"a\": 1,\n \"b\": }"
        await wait(0.8)
        snap(NSApp.windows.first { $0.title == "Data Workspace" }?.contentView, to: dir, name: "45-data-workspace-error")
        DataWorkspace.shared.close()

        render(ToolsSettings().frame(width: 640, height: 2400), size: NSSize(width: 640, height: 2400), to: dir, name: "46-settings-convert")
        settings.enabledTools = savedEnabled
        center.sync()
    }
}
