import AppKit
import ClipStageKit
import UniformTypeIdentifiers

@MainActor enum PNGFileSave {
  typealias Handler = (Data, NSWindow) throws -> Void

  static func data(from assets: PasteboardWriter.Assets) throws -> Data {
    if let png = assets.first(where: { $0.0.split(separator: ":").last == "public.png" })?.1,
       !png.isEmpty { return png }
    guard let tiff = assets.first(where: { $0.0.split(separator: ":").last == "public.tiff" })?.1,
          let bitmap = NSBitmapImageRep(data: tiff),
          let png = bitmap.representation(using: .png, properties: [:]) else {
      throw CocoaError(.fileReadCorruptFile)
    }
    return png
  }

  static func chooseDestination(_ data: Data, on window: NSWindow) throws {
    let picker = NSSavePanel()
    picker.allowedContentTypes = [.png]
    picker.nameFieldStringValue = "ClipStage.png"
    picker.beginSheetModal(for: window) { response in
      guard response == .OK, let url = picker.url else { return }
      do { try data.write(to: url, options: .atomic) }
      catch { report(error) }
    }
  }
}
