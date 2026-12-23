import Foundation
import CZlib
import AMCPCore

public enum NoteDecoder {
    public static let maximumBytes = 16 * 1024 * 1024
    /// The plain text, for search. Attachments are U+FFFC.
    public static func text(_ compressed: Data) throws -> String { try text(in: note(compressed)) }
    /// `attachment` names an embedded object from its identifier and type, for example a hashtag or a link title.
    public static func markdown(_ compressed: Data, attachment: (_ identifier: String?, _ type: String) -> String? = { _, _ in nil }) throws -> String {
        let note = try note(compressed)
        return try MarkdownRenderer.render(try text(in: note), runs: try (note.fields[5] ?? []).map(AttributeRun.init), attachment: attachment)
    }
    private static func note(_ compressed: Data) throws -> ProtoFields {
        let root = try ProtoFields(gunzip(compressed))
        let document = try ProtoFields(root.requiredBytes(2))
        return try ProtoFields(document.requiredBytes(3))
    }
    private static func text(in note: ProtoFields) throws -> String {
        guard let text = String(data: try note.requiredBytes(2), encoding: .utf8) else { throw AMCPError.unsupported("Invalid note UTF-8") }
        return text
    }
    private static func gunzip(_ data: Data) throws -> Data {
        guard data.count >= 2, data.count <= maximumBytes, data.starts(with: [0x1f, 0x8b]) else {
            throw AMCPError.unsupported("Expected gzip note data")
        }
        var stream = z_stream()
        guard inflateInit2_(&stream, 15 + 16, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else {
            throw AMCPError.unavailable("Cannot start gzip decoder")
        }
        defer { inflateEnd(&stream) }
        return try data.withUnsafeBytes { input in
            stream.next_in = UnsafeMutablePointer(mutating: input.bindMemory(to: UInt8.self).baseAddress)
            stream.avail_in = UInt32(input.count)
            var output = Data()
            var buffer = [UInt8](repeating: 0, count: 32_768)
            while true {
                let status = buffer.withUnsafeMutableBufferPointer { pointer in
                    stream.next_out = pointer.baseAddress
                    stream.avail_out = UInt32(pointer.count)
                    return inflate(&stream, Z_NO_FLUSH)
                }
                let produced = buffer.count - Int(stream.avail_out)
                guard output.count + produced <= maximumBytes else { throw AMCPError.unsupported("Note exceeds decompression limit") }
                output.append(contentsOf: buffer.prefix(produced))
                if status == Z_STREAM_END {
                    guard stream.avail_in == 0 else { throw AMCPError.unsupported("Trailing gzip data") }
                    return output
                }
                guard status == Z_OK, produced > 0 else { throw AMCPError.unsupported("Invalid gzip note") }
            }
        }
    }
}

struct ProtoFields {
    var fields: [Int: [Data]] = [:]
    private var numbers: [Int: UInt64] = [:]
    init(_ data: Data) throws {
        let bytes = Array(data)
        var offset = 0
        func varint() throws -> UInt64 {
            var result: UInt64 = 0
            for shift in stride(from: 0, to: 70, by: 7) {
                guard offset < bytes.count else { throw AMCPError.unsupported("Truncated protobuf") }
                let byte = bytes[offset]; offset += 1
                guard shift != 63 || byte <= 1 else { throw AMCPError.unsupported("Protobuf overflow") }
                result |= UInt64(byte & 0x7f) << shift
                if byte < 128 { return result }
            }
            throw AMCPError.unsupported("Invalid protobuf varint")
        }
        while offset < bytes.count {
            let key = try varint()
            let number = key >> 3
            guard number > 0, number <= 536_870_911 else { throw AMCPError.unsupported("Invalid protobuf field") }
            var length: Int
            switch key & 7 {
            case 0: numbers[Int(number)] = try varint(); continue
            case 1: length = 8
            case 2:
                let count = try varint()
                guard count <= UInt64(bytes.count - offset) else { throw AMCPError.unsupported("Invalid protobuf length") }
                length = Int(count)
            case 5: length = 4
            default: throw AMCPError.unsupported("Unsupported protobuf wire type")
            }
            guard length <= bytes.count - offset else { throw AMCPError.unsupported("Truncated protobuf field") }
            if key & 7 == 2 { fields[Int(number), default: []].append(Data(bytes[offset..<(offset + length)])) }
            offset += length
        }
    }
    func integer(_ field: Int) -> Int? { numbers[field].map { Int(Int32(truncatingIfNeeded: $0)) } }
    func string(_ field: Int) -> String? { fields[field]?.last.flatMap { String(data: $0, encoding: .utf8) } }
    func message(_ field: Int) throws -> ProtoFields? { try fields[field]?.last.map(ProtoFields.init) }
    func requiredBytes(_ field: Int) throws -> Data {
        guard let values = fields[field], values.count == 1 else { throw AMCPError.unsupported("Unsupported note protobuf") }
        return values[0]
    }
}
