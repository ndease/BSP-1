import Foundation

public enum WadError: Error, LocalizedError {
    case tooSmall
    case badMagic(String)
    case corruptDirectory
    case unsupportedMapFormat(String)
    case mapNotFound(String)

    public var errorDescription: String? {
        switch self {
        case .tooSmall: return "File is too small to be a WAD."
        case .badMagic(let m): return "Not a WAD file (magic “\(m)”)."
        case .corruptDirectory: return "The WAD directory is corrupt."
        case .unsupportedMapFormat(let f): return "Unsupported map format: \(f)."
        case .mapNotFound(let n): return "Map \(n) was not found."
        }
    }
}

/// A single named lump inside a WAD.
public struct Lump: Hashable, Sendable {
    public var name: String
    public var data: Data

    public init(name: String, data: Data = Data()) {
        self.name = Lump.normalize(name)
        self.data = data
    }

    public static func normalize(_ name: String) -> String {
        String(name.uppercased().prefix(8))
    }
}

public enum WadKind: String, Sendable {
    case iwad = "IWAD"
    case pwad = "PWAD"
}

/// An in-memory WAD archive. Lump order is significant (markers, map lumps).
public struct WadFile: Sendable {
    public var kind: WadKind
    public var lumps: [Lump]

    public init(kind: WadKind = .pwad, lumps: [Lump] = []) {
        self.kind = kind
        self.lumps = lumps
    }

    // MARK: Reading

    public init(contentsOf url: URL) throws {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        try self.init(data: data)
    }

    public init(data: Data) throws {
        guard data.count >= 12 else { throw WadError.tooSmall }
        let r = ByteReader(data)
        let magic = r.string(at: 0, length: 4)
        guard let kind = WadKind(rawValue: magic) else { throw WadError.badMagic(magic) }
        let count = Int(r.i32(at: 4))
        let dirOffset = Int(r.i32(at: 8))
        guard count >= 0, dirOffset >= 0, dirOffset + count * 16 <= data.count else {
            throw WadError.corruptDirectory
        }
        var lumps: [Lump] = []
        lumps.reserveCapacity(count)
        for i in 0..<count {
            let e = dirOffset + i * 16
            let pos = Int(r.i32(at: e))
            let size = Int(r.i32(at: e + 4))
            let name = r.string(at: e + 8, length: 8)
            var lumpData = Data()
            if size > 0, pos >= 0, pos + size <= data.count {
                lumpData = data.subdata(in: (data.startIndex + pos)..<(data.startIndex + pos + size))
            }
            lumps.append(Lump(name: name, data: lumpData))
        }
        self.kind = kind
        self.lumps = lumps
    }

    // MARK: Writing

    public func serialized() -> Data {
        var w = ByteWriter()
        w.string(kind.rawValue, length: 4)
        w.i32(Int32(lumps.count))
        w.i32(0) // patched below
        var positions: [(Int, Int)] = []
        for lump in lumps {
            positions.append((w.data.count, lump.data.count))
            w.data.append(lump.data)
        }
        let dirOffset = w.data.count
        for (i, lump) in lumps.enumerated() {
            w.i32(Int32(lump.data.isEmpty ? 0 : positions[i].0))
            w.i32(Int32(positions[i].1))
            w.string(lump.name, length: 8)
        }
        w.patchI32(at: 8, Int32(dirOffset))
        return w.data
    }

    public func write(to url: URL) throws {
#if os(WASI)
        try serialized().write(to: url)   // WASI has no temporary files for an atomic write
#else
        try serialized().write(to: url, options: .atomic)
#endif
    }

    // MARK: Lookup

    /// Last lump with the given name (PWAD override semantics).
    public func lump(named name: String) -> Lump? {
        let n = Lump.normalize(name)
        return lumps.last(where: { $0.name == n })
    }

    public func index(of name: String, from start: Int = 0) -> Int? {
        let n = Lump.normalize(name)
        guard start < lumps.count else { return nil }
        return lumps[start...].firstIndex(where: { $0.name == n })
    }

    /// Lumps between start/end markers, e.g. F_START/F_END (also accepts FF_START etc.).
    public func lumps(between startNames: [String], and endNames: [String]) -> [Lump] {
        var result: [Lump] = []
        var inside = false
        for lump in lumps {
            if startNames.contains(lump.name) { inside = true; continue }
            if endNames.contains(lump.name) { inside = false; continue }
            if inside && !lump.data.isEmpty { result.append(lump) }
        }
        return result
    }
}

// MARK: - Byte helpers

public struct ByteReader {
    public let data: Data
    private let base: Int

    public init(_ data: Data) {
        self.data = data
        self.base = data.startIndex
    }

    @inline(__always) public func u8(at o: Int) -> UInt8 { data[base + o] }

    @inline(__always) public func i16(at o: Int) -> Int16 {
        Int16(bitPattern: UInt16(data[base + o]) | (UInt16(data[base + o + 1]) << 8))
    }

    @inline(__always) public func u16(at o: Int) -> UInt16 {
        UInt16(data[base + o]) | (UInt16(data[base + o + 1]) << 8)
    }

    @inline(__always) public func i32(at o: Int) -> Int32 {
        let b0 = UInt32(data[base + o]), b1 = UInt32(data[base + o + 1])
        let b2 = UInt32(data[base + o + 2]), b3 = UInt32(data[base + o + 3])
        return Int32(bitPattern: b0 | (b1 << 8) | (b2 << 16) | (b3 << 24))
    }

    public func string(at o: Int, length: Int) -> String {
        var bytes: [UInt8] = []
        for i in 0..<length {
            let b = data[base + o + i]
            if b == 0 { break }
            bytes.append(b)
        }
        return String(decoding: bytes, as: UTF8.self).uppercased()
    }
}

public struct ByteWriter {
    public var data = Data()
    public init() {}

    public mutating func u8(_ v: UInt8) { data.append(v) }
    public mutating func i16(_ v: Int16) { u16(UInt16(bitPattern: v)) }
    public mutating func u16(_ v: UInt16) {
        data.append(UInt8(v & 0xFF)); data.append(UInt8(v >> 8))
    }
    public mutating func i32(_ v: Int32) {
        let u = UInt32(bitPattern: v)
        data.append(UInt8(u & 0xFF)); data.append(UInt8((u >> 8) & 0xFF))
        data.append(UInt8((u >> 16) & 0xFF)); data.append(UInt8(u >> 24))
    }
    public mutating func string(_ s: String, length: Int) {
        var bytes = Array(s.uppercased().utf8.prefix(length))
        while bytes.count < length { bytes.append(0) }
        data.append(contentsOf: bytes)
    }
    public mutating func patchI32(at offset: Int, _ v: Int32) {
        let u = UInt32(bitPattern: v)
        data[offset] = UInt8(u & 0xFF); data[offset + 1] = UInt8((u >> 8) & 0xFF)
        data[offset + 2] = UInt8((u >> 16) & 0xFF); data[offset + 3] = UInt8(u >> 24)
    }
}
