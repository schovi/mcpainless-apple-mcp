import Foundation
import AMCPCore

public enum AttributedBodyDecoder {
    public static let maximumBytes = 8 * 1024 * 1024
    public static func decode(_ data: Data) throws -> String {
        guard !data.isEmpty, data.count <= maximumBytes else { throw AMCPError.unsupported("Invalid attributedBody size") }
        var reader = TypedStringReader(bytes: Array(data))
        return try reader.readText()
    }
}

// Only the leading NSString is decoded. Attribute objects never execute through NSUnarchiver.
private struct TypedStringReader {
    let bytes: [UInt8]
    var offset = 0
    mutating func byte() throws -> UInt8 {
        guard offset < bytes.count else { throw AMCPError.unsupported("Truncated typedstream") }
        defer { offset += 1 }
        return bytes[offset]
    }
    mutating func expect(_ value: UInt8) throws {
        guard try byte() == value else { throw AMCPError.unsupported("Unsupported typedstream structure") }
    }
    mutating func integer() throws -> Int {
        let tag = try byte()
        switch tag {
        case 0...127: return Int(tag)
        case 0x81: return Int(try byte()) | (Int(try byte()) << 8)
        case 0x82:
            var result = 0
            for shift in stride(from: 0, to: 32, by: 8) { result |= Int(try byte()) << shift }
            return result
        default: throw AMCPError.unsupported("Unsupported typedstream integer")
        }
    }
    mutating func string() throws -> String {
        let count = try integer()
        guard count <= bytes.count - offset,
              let value = String(bytes: bytes[offset..<(offset + count)], encoding: .utf8) else {
            throw AMCPError.unsupported("Invalid typedstream string")
        }
        offset += count
        return value
    }
    mutating func newClass(_ name: String, version: Int) throws {
        try expect(0x84); try expect(0x84)
        guard try string() == name, try integer() == version else {
            throw AMCPError.unsupported("Unsupported typedstream class")
        }
    }
    mutating func readText() throws -> String {
        try expect(4)
        guard try string() == "streamtyped", try integer() == 1000 else {
            throw AMCPError.unsupported("Unsupported typedstream header")
        }
        try expect(0x84)
        guard try string() == "@" else { throw AMCPError.unsupported("Expected typedstream object") }
        try expect(0x84)
        // Mutable strings add one class before the immutable superclass.
        try expect(0x84); try expect(0x84)
        let root = try string()
        guard try integer() == 0 else { throw AMCPError.unsupported("Unsupported attributed string version") }
        if root == "NSMutableAttributedString" { try newClass("NSAttributedString", version: 0) }
        else if root != "NSAttributedString" { throw AMCPError.unsupported("Expected attributed string") }
        try newClass("NSObject", version: 0)
        try expect(0x85)
        try expect(0x92)
        try expect(0x84)
        try expect(0x84); try expect(0x84)
        let stringClass = try string()
        let version = try integer()
        if stringClass == "NSMutableString" {
            guard version == 1 else { throw AMCPError.unsupported("Unsupported string version") }
            try newClass("NSString", version: 1)
        } else if stringClass != "NSString" || version != 1 {
            throw AMCPError.unsupported("Expected NSString")
        }
        let superclass = try byte()
        guard (0x92...0xff).contains(superclass) else { throw AMCPError.unsupported("Unsupported string superclass") }
        try expect(0x84)
        guard try string() == "+" else { throw AMCPError.unsupported("Expected UTF-8 string") }
        let text = try string()
        try expect(0x86)
        return text
    }
}
