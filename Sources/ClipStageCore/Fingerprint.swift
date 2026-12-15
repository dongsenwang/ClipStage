import Foundation

#if canImport(CryptoKit)
    import CryptoKit
#else
    import Crypto
#endif

/// 跨进程稳定的落库指纹。
public enum Fingerprint {
    // Stream the original framed bytes so older database fingerprints remain valid.
    package static func digest(assets: [(String, Data)]) -> String {
        let sorted = assets.sorted { $0.0 < $1.0 }
        var hash = SHA256()
        hash.update(data: Data(sorted.map(\.0).joined(separator: "|").utf8))
        for (_, bytes) in sorted {
            withUnsafeBytes(of: UInt64(bytes.count).bigEndian) { hash.update(bufferPointer: $0) }
            hash.update(data: bytes)
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }
    public static func digest(types: [String], payload: Data) -> String {
        let typeBytes = Data(types.sorted().joined(separator: "|").utf8)
        let hash = SHA256.hash(data: typeBytes + payload)
        return hash.map { String(format: "%02x", $0) }.joined()
    }
}
