import AppKit
import ClipStageKit
import ClipStageStore
import UniformTypeIdentifiers

@MainActor enum PNGFileSave {
  typealias Handler = (Data, NSWindow) throws -> Void

  static func data(from assets: PasteboardWriter.Assets) throws -> Data {
    let image = try StoredImage(assets: assets)
    if image.isPNG { return image.data }
    guard let bitmap = NSBitmapImageRep(data: image.data),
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
