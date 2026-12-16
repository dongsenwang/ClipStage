import CryptoKit
import Darwin
import Foundation

@MainActor package enum PNGExport {
    // Recent files get a grace period to cover asynchronous consumption by the destination.
    static let retainedFiles = 128
    private static let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("ClipStage-media-\(getuid())", isDirectory: true)
    private static var sequence = 0

    package static func materialize(_ data: Data) throws -> URL {
        let manager = FileManager.default
        do {
            try manager.createDirectory(at: folder, withIntermediateDirectories: false,
                                        attributes: [.posixPermissions: 0o700])
        } catch let error as CocoaError where error.code == .fileWriteFileExists {}
        var metadata = stat()
        guard lstat(folder.path, &metadata) == 0, metadata.st_uid == getuid(),
              metadata.st_mode & S_IFMT == S_IFDIR, metadata.st_mode & 0o777 == 0o700
        else { throw CocoaError(.fileWriteNoPermission) }

        sequence += 1
        let hash = SHA256.hash(data: data).prefix(10).map { String(format: "%02x", $0) }.joined()
        let file = folder.appendingPathComponent("\(hash)-\(getpid())-\(sequence)-\(UUID().uuidString.prefix(8)).png")
        let descriptor = open(file.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard descriptor >= 0 else { throw CocoaError(.fileWriteUnknown) }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        do {
            try handle.write(contentsOf: data)
            try handle.close()
        } catch {
            try? handle.close()
            try? manager.removeItem(at: file)
            throw error
        }

        let files = (try? manager.contentsOfDirectory(at: folder,
            includingPropertiesForKeys: [.isRegularFileKey, .contentModificationDateKey])) ?? []
        let oldest = files.compactMap { url -> (URL, Date)? in
            guard url != file, url.pathExtension == "png",
                  let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .contentModificationDateKey]),
                  values.isRegularFile == true else { return nil }
            return (url, values.contentModificationDate ?? .distantPast)
        }.sorted { $0.1 < $1.1 }
        let cutoff = Date().addingTimeInterval(-300)
        for (url, date) in oldest.prefix(max(0, oldest.count - retainedFiles + 1)) where date < cutoff {
            try? manager.removeItem(at: url)
        }
        return file
    }
}
