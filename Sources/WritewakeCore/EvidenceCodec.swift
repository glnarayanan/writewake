import Compression
import CryptoKit
import Foundation

/// Schema 6 leaves the small SQL projections readable. The original JSON bytes
/// (including unknown fields) are authoritative for export and rollback.
enum EvidenceCodec {
    private static let marker = Data(#"{"_ww":"#.utf8)
    private static let limit = 16_000_000
    private struct Projection: Codable, Equatable {
        let frames: Int?
        let start: Double?
        let end: Double?
        let collectorSession: String?
        let reason: String?
    }

    // Encoded at the top level so SQLite json_extract still sees each projection.
    private struct Envelope: Codable {
        let _ww: Int
        let length: Int
        let digest: Data
        let packed: Data
        let frames: Int?
        let start: Double?
        let end: Double?
        let collectorSession: String?
        let reason: String?
    }

    static func pack(_ raw: Data) throws -> Data {
        guard raw.count >= 512, raw.count <= limit else { return raw }
        let fields = try JSON.decoder().decode(Projection.self, from: raw)
        var encoded = Data(count: raw.count)
        let size = encoded.withUnsafeMutableBytes { output in
            raw.withUnsafeBytes { input in
                compression_encode_buffer(output.bindMemory(to: UInt8.self).baseAddress!, output.count,
                    input.bindMemory(to: UInt8.self).baseAddress!, input.count, nil, COMPRESSION_ZLIB)
            }
        }
        guard size > 0 else { return raw }
        encoded.count = size
        let envelope = Envelope(_ww: 1, length: raw.count, digest: Data(SHA256.hash(data: raw)), packed: encoded,
            frames: fields.frames, start: fields.start, end: fields.end,
            collectorSession: fields.collectorSession, reason: fields.reason)
        let data = try JSON.encoder().encode(envelope)
        guard data.starts(with: marker) else { throw WritewakeError("Unexpected evidence encoding") }
        return data.count < raw.count ? data : raw
    }

    static func unpack(_ data: Data) throws -> Data {
        guard data.starts(with: marker) else { return data }
        let invalid = WritewakeError("Invalid compact evidence. Verify the history backup.")
        guard data.count <= limit else { throw invalid }
        let row = try JSON.decoder().decode(Envelope.self, from: data)
        guard row._ww == 1, (512...limit).contains(row.length), !row.packed.isEmpty,
              row.packed.count < row.length else { throw invalid }
        // One extra byte detects a stream expanding beyond its declared size.
        var raw = Data(count: row.length + 1)
        let n = raw.withUnsafeMutableBytes { output in
            row.packed.withUnsafeBytes { input in
                compression_decode_buffer(output.bindMemory(to: UInt8.self).baseAddress!, output.count,
                    input.bindMemory(to: UInt8.self).baseAddress!, input.count, nil, COMPRESSION_ZLIB)
            }
        }
        guard n == row.length else { throw invalid }
        raw.count = n
        guard Data(SHA256.hash(data: raw)) == row.digest,
              try JSON.decoder().decode(Projection.self, from: raw) ==
                Projection(frames: row.frames, start: row.start, end: row.end,
                           collectorSession: row.collectorSession, reason: row.reason) else { throw invalid }
        return raw
    }
}
