import Foundation

/// Decoded output from a single compressed Oura `ExtGetEvent` (`0x2f 0x43`) wire-format envelope.
public struct WireFormatEnvelopeResult: Equatable, Sendable {
    public let frames: [Data]
    public let lastRingTimeMs: UInt64?
    public let crcFailures: Int
    public let malformedEvents: Int

    public init(
        frames: [Data],
        lastRingTimeMs: UInt64?,
        crcFailures: Int,
        malformedEvents: Int
    ) {
        self.frames = frames
        self.lastRingTimeMs = lastRingTimeMs
        self.crcFailures = crcFailures
        self.malformedEvents = malformedEvents
    }
}

/// Pure Swift decoder for Oura Gen 4 wire-format compressed envelopes (`0x2f <len> 0x43 ...`),
/// unpacking discrete long-event frames (`[0xfd, crc8, tag, payloadLen+8, ts8_le_ms, payload...]`).
public enum WireFormatDecoder {
    /// 4-bit nibble CRC-8 lookup table (`0x31` polynomial, MSB-first, init `0xFF`).
    private static let crc8Table: [UInt8] = [
        0x00, 0x31, 0x62, 0x53, 0xC4, 0xF5, 0xA6, 0x97,
        0xB9, 0x88, 0xDB, 0xEA, 0x7D, 0x4C, 0x1F, 0x2E,
    ]

    /// Computes Oura's wire-format CRC-8 over `bytes` starting from seed `0xFF`.
    public static func computeCRC8(_ bytes: Data) -> UInt8 {
        var crc: UInt8 = 0xFF
        for byte in bytes {
            let t1 = byte ^ crc
            let hi = crc8Table[Int((t1 >> 4) & 0x0F)]
            let t2 = hi ^ (t1 << 4)
            let lo = crc8Table[Int((t2 >> 4) & 0x0F)]
            crc = lo ^ (hi << 4)
        }
        return crc
    }

    /// Decodes a ULEB128 timestamp delta inside `envelope[start..<end]` (max 10 bytes, `read_wire_format_event`).
    public static func decodeULEB128(_ data: Data, start: Int, end: Int) -> (value: UInt64, consumed: Int)? {
        guard start < end else { return nil }
        var result: UInt64 = 0
        var shift: UInt64 = 0
        var consumed = 0

        for idx in start..<end {
            let byte = data[idx]
            consumed += 1
            if consumed == 10 {
                // 10th byte contributes only bit 0 to bits 63 and must terminate.
                if (byte & 0x80) != 0 || byte > 0x01 { return nil }
                result |= UInt64(byte & 0x01) << 63
                return (result, consumed)
            }
            result |= UInt64(byte & 0x7F) << shift
            if (byte & 0x80) == 0 {
                return (result, consumed)
            }
            shift += 7
        }
        return nil
    }

    /// Unpacks one length-stripped wire-format envelope into verified `0xFD` long-event frames.
    public static func decodeEnvelope(_ envelopeData: Data) -> WireFormatEnvelopeResult {
        guard !envelopeData.isEmpty else {
            return WireFormatEnvelopeResult(frames: [], lastRingTimeMs: nil, crcFailures: 0, malformedEvents: 0)
        }

        let base = envelopeData.startIndex
        let count = envelopeData.count
        var offset = 0
        var runningTsMs: UInt64 = 0
        var lastTsMs: UInt64?
        var frames: [Data] = []
        var crcFailures = 0
        var malformedEvents = 0

        while offset < count {
            guard offset + 3 <= count else {
                malformedEvents += 1
                break
            }
            let crcExpected = envelopeData[base + offset]
            let tag = envelopeData[base + offset + 1]
            let bodyLen = Int(envelopeData[base + offset + 2])

            // `read_wire_format_event`: bodyLen <= 0xfd, bodyLen > 0, fits within envelope.
            guard bodyLen > 0, bodyLen <= 0xFD, offset + 3 + bodyLen <= count else {
                malformedEvents += 1
                break
            }

            let bodyStart = base + offset + 3
            let bodyEnd = bodyStart + bodyLen
            guard let (deltaMs, varintLen) = decodeULEB128(envelopeData, start: bodyStart, end: bodyEnd) else {
                malformedEvents += 1
                break
            }

            let payloadLen = bodyLen - varintLen
            guard payloadLen >= 0, payloadLen <= 0xF3 else {
                malformedEvents += 1
                break
            }

            runningTsMs &+= deltaMs
            lastTsMs = runningTsMs

            let payloadStart = bodyStart + varintLen
            var frame = Data()
            frame.reserveCapacity(12 + payloadLen)
            frame.append(0xFD)
            frame.append(crcExpected)
            frame.append(tag)
            frame.append(UInt8(payloadLen + 8))
            var tsLE = runningTsMs.littleEndian
            withUnsafeBytes(of: &tsLE) { frame.append(contentsOf: $0) }
            if payloadLen > 0 {
                frame.append(envelopeData[payloadStart..<bodyEnd])
            }

            let computedCrc = computeCRC8(Data(frame.dropFirst(2)))
            if computedCrc == crcExpected {
                frames.append(frame)
            } else {
                crcFailures += 1
            }

            offset += 3 + bodyLen
        }

        return WireFormatEnvelopeResult(
            frames: frames,
            lastRingTimeMs: lastTsMs,
            crcFailures: crcFailures,
            malformedEvents: malformedEvents
        )
    }
}

/// Utilities for reassembling `ExtGetEvent` (`0x2f 0x43`) chunked envelopes and unpacking compressed events into discrete `0xFD` ring event frames.
public struct ExtEventFrameAccumulator: Sendable {
    private var buffer = Data()
    public private(set) var lastBatchEnvelopeCount: Int = 0
    public private(set) var lastBatchEventCount: Int = 0
    public private(set) var lastBatchCrcFailureCount: Int = 0
    public private(set) var lastBatchMalformedCount: Int = 0

    public init() {}

    public mutating func reset() {
        buffer.removeAll(keepingCapacity: true)
        lastBatchEnvelopeCount = 0
        lastBatchEventCount = 0
        lastBatchCrcFailureCount = 0
        lastBatchMalformedCount = 0
    }

    public var bufferedByteCount: Int {
        buffer.count
    }

    /// Appends an `ExtGetEvent` (`0x2f <len> 0x43 <chunk...>`) packet's payload slice (`packet[3...]`)
    /// and returns any complete unpacked `0xFD` ring event frames.
    public mutating func appendEnvelopeChunk(_ chunk: Data) -> [Data] {
        guard !chunk.isEmpty else { return [] }
        buffer.append(chunk)
        return drainCompleteFrames()
    }

    /// Reassembles `[u16_le envelopeLen][envelopeBytes]` boundaries and unpacks every completed envelope into `0xFD` event frames.
    public mutating func drainCompleteFrames() -> [Data] {
        var frames: [Data] = []
        for rawEnvelope in drainRawEnvelopes() {
            let decoded = WireFormatDecoder.decodeEnvelope(rawEnvelope)
            lastBatchEnvelopeCount += 1
            lastBatchEventCount += decoded.frames.count
            lastBatchCrcFailureCount += decoded.crcFailures
            lastBatchMalformedCount += decoded.malformedEvents
            frames.append(contentsOf: decoded.frames)
        }
        return frames
    }

    /// Drains complete `[u16_le envelopeLen][envelopeBytes]` payloads without unpacking inner wire-format events.
    public mutating func drainRawEnvelopes() -> [Data] {
        var envelopes: [Data] = []
        var offset = 0

        while offset + 2 <= buffer.count {
            let b0 = Int(buffer[buffer.startIndex + offset])
            let b1 = Int(buffer[buffer.startIndex + offset + 1])
            let envLen = b0 | (b1 << 8)
            guard envLen > 0 else {
                // Guard against malformed zero-length sentinel
                offset += 2
                continue
            }
            guard offset + 2 + envLen <= buffer.count else {
                break
            }
            let start = buffer.startIndex + offset + 2
            let end = start + envLen
            envelopes.append(Data(buffer[start..<end]))
            offset += 2 + envLen
        }

        if offset > 0 {
            buffer.removeFirst(offset)
        }
        return envelopes
    }
}

public enum FramingHelpers {
    /// Formats bytes as lowercase space-separated hex.
    public static func hexString(_ data: Data) -> String {
        data.map { String(format: "%02x", $0) }.joined()
    }

    /// Formats bytes as uppercase spaced hex (useful for protocol logs).
    public static func spacedHexString(_ data: Data) -> String {
        data.map { String(format: "%02X", $0) }.joined(separator: " ")
    }

    public static func data(fromHexString hex: String) -> Data? {
        let cleaned = hex
            .replacingOccurrences(of: "0x", with: "", options: .caseInsensitive)
            .filter { !$0.isWhitespace && $0 != ":" && $0 != "-" }
        guard cleaned.count % 2 == 0 else { return nil }
        var bytes = [UInt8]()
        bytes.reserveCapacity(cleaned.count / 2)
        var idx = cleaned.startIndex
        while idx < cleaned.endIndex {
            let next = cleaned.index(idx, offsetBy: 2)
            guard let byte = UInt8(cleaned[idx..<next], radix: 16) else { return nil }
            bytes.append(byte)
            idx = next
        }
        return Data(bytes)
    }
}
