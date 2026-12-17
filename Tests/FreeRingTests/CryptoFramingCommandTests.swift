import XCTest
import Foundation
import CommonCrypto
@testable import FreeRingProtocol
@testable import FreeRingCore

final class CryptoFramingCommandTests: XCTestCase {

    func testAES128ECBAuthNonceMatchesPKCS5Padding() throws {
        // Test key and 15-byte nonce challenge from GetAuthNonce
        let key = try RingCrypto.parseAuthKey("00112233445566778899aabbccddeeff")
        let nonce15 = Data((0..<15).map { UInt8($0) })
        let ciphertext = try RingCrypto.encryptAuthNonce(nonce15, key: key)
        XCTAssertEqual(ciphertext.count, 16)

        // Compare against CommonCrypto PKCS7 directly on 15 bytes (must pad with single 0x01 byte)
        var out = [UInt8](repeating: 0, count: 32)
        var outLen: size_t = 0
        let status = key.withUnsafeBytes { keyPtr in
            nonce15.withUnsafeBytes { inPtr in
                CCCrypt(
                    CCOperation(kCCEncrypt),
                    CCAlgorithm(kCCAlgorithmAES),
                    CCOptions(kCCOptionECBMode | kCCOptionPKCS7Padding),
                    keyPtr.baseAddress, kCCKeySizeAES128,
                    nil,
                    inPtr.baseAddress, nonce15.count,
                    &out, out.count,
                    &outLen
                )
            }
        }
        XCTAssertEqual(status, CCCryptorStatus(kCCSuccess))
        XCTAssertEqual(Data(out.prefix(outLen)), ciphertext)
    }

    func testParseAuthKeyHexAndBase64() throws {
        let hexKey = try RingCrypto.parseAuthKey("00:11:22:33-44 55 66 77 8899AABBCCDDEEFF")
        let b64 = hexKey.base64EncodedString()
        let parsedB64 = try RingCrypto.parseAuthKey(b64)
        XCTAssertEqual(hexKey, parsedB64)
        XCTAssertEqual(hexKey.count, 16)
    }

    func testSyncTimeCommandWireLayout() {
        let date = Date(timeIntervalSince1970: 1_733_482_800) // exact integer unix seconds
        let tz = TimeZone(secondsFromGMT: 7200)! // +02:00 -> +4 half-hours
        let pkt = RingCommands.syncTime(date: date, timeZone: tz, forceSync: true)
        XCTAssertEqual(pkt.count, 12)
        XCTAssertEqual(pkt[0], 0x12)
        XCTAssertEqual(pkt[1], 0x0a)
        let decodedSec = RingCommands.readUInt64LE(pkt, at: 2)
        XCTAssertEqual(decodedSec, 1_733_482_800)
        XCTAssertEqual(Int8(bitPattern: pkt[10]), 4)
        XCTAssertEqual(pkt[11], 0x01)

        let nonForce = RingCommands.syncTime(date: date, timeZone: TimeZone(secondsFromGMT: -18_000)!, forceSync: false)
        XCTAssertEqual(nonForce.count, 11)
        XCTAssertEqual(nonForce[1], 0x09)
        XCTAssertEqual(Int8(bitPattern: nonForce[10]), -10)
    }

    func testExtEventFrameAccumulatorSplitsAcrossChunks() throws {
        var acc = ExtEventFrameAccumulator()
        // Build two valid compressed wire-format envelopes using CRC8 + ULEB128 deltas
        func encodeEvent(tag: UInt8, timestampMs: UInt64, deltaMs: UInt64, payload: [UInt8]) -> [UInt8] {
            var uleb: [UInt8] = []
            var v = deltaMs
            repeat {
                var b = UInt8(v & 0x7F)
                v >>= 7
                if v != 0 { b |= 0x80 }
                uleb.append(b)
            } while v != 0

            var crcInput = Data([tag, UInt8(payload.count + 8)])
            var tsLE = timestampMs.littleEndian
            withUnsafeBytes(of: &tsLE) { crcInput.append(contentsOf: $0) }
            crcInput.append(contentsOf: payload)
            let crc = WireFormatDecoder.computeCRC8(crcInput)

            var out = [crc, tag, UInt8(uleb.count + payload.count)]
            out.append(contentsOf: uleb)
            out.append(contentsOf: payload)
            return out
        }

        let env1 = Data(encodeEvent(tag: 0x46, timestampMs: 1_000, deltaMs: 1_000, payload: [0x64, 0x0e]))
        let env2 = Data(
            encodeEvent(tag: 0x43, timestampMs: 2_500, deltaMs: 2_500, payload: Array("hi".utf8))
            + encodeEvent(tag: 0x50, timestampMs: 3_000, deltaMs: 500, payload: [0x01, 0x0a])
        )

        var stream = Data()
        RingCommands.appendLE(UInt16(env1.count), to: &stream)
        stream.append(env1)
        RingCommands.appendLE(UInt16(env2.count), to: &stream)
        stream.append(env2)

        let part1 = acc.appendEnvelopeChunk(Data(stream.prefix(5)))
        XCTAssertTrue(part1.isEmpty)

        let splitOffset = 2 + env1.count
        let part2 = acc.appendEnvelopeChunk(Data(stream.dropFirst(5).prefix(splitOffset - 5 + 3)))
        XCTAssertEqual(part2.count, 1)
        XCTAssertEqual(RingRecordDecoder.parseEnvelope(from: part2[0])?.rawTag, 0x46)
        XCTAssertEqual(RingRecordDecoder.parseEnvelope(from: part2[0])?.ringTimeMs, 1_000)

        let part3 = acc.appendEnvelopeChunk(Data(stream.dropFirst(splitOffset + 3)))
        XCTAssertEqual(part3.count, 2)
        XCTAssertEqual(RingRecordDecoder.parseEnvelope(from: part3[0])?.rawTag, 0x43)
        XCTAssertEqual(RingRecordDecoder.parseEnvelope(from: part3[0])?.ringTimeMs, 2_500)
        XCTAssertEqual(RingRecordDecoder.parseEnvelope(from: part3[1])?.rawTag, 0x50)
        XCTAssertEqual(RingRecordDecoder.parseEnvelope(from: part3[1])?.ringTimeMs, 3_000)
        XCTAssertEqual(acc.bufferedByteCount, 0)
        XCTAssertEqual(acc.lastBatchCrcFailureCount, 0)

        // Flip a payload byte and verify CRC-8 rejects the corrupted event
        var corruptEnv = env1
        corruptEnv[corruptEnv.count - 1] ^= 0xFF
        let corruptRes = WireFormatDecoder.decodeEnvelope(corruptEnv)
        XCTAssertEqual(corruptRes.frames.count, 0)
        XCTAssertEqual(corruptRes.crcFailures, 1)
    }

    func testRealCapturedExtGetEvent2F43BatchDecodesAll500Events() throws {
        // Real captured 36 BLE notifications (0x2f <len> 0x43 ...) and confirmation (0x2f 0x0a 0x42 ...)
        let capturedPacketsHex = [
            "2F F2 43 91 06 A0 61 0D 93 88 D7 04 19 10 FF FF 01 00 00 00 00 A3 43 0B 32 62 6C 65 73 74 64 61 3B 35 30 F1 61 0F A0 01 3C FF 01 00 3A 1A 0F 39 40 0A 02 EC 09 FF 61 03 9A 18 39 6A 41 0F 01 04 00 00 00 32 02 0C 05 01 00 01 02 01 00 B6 43 0C 01 67 69 74 3B 30 62 35 39 66 66 64 4F 43 0B 01 53 4E 48 3B 30 33 33 37 34 35 34 43 0F 01 53 4E 4C 3B 32 30 31 36 30 35 32 35 32 38 94 43 0C 01 48 57 49 44 3B 4F 52 45 5F 30 36 29 43 0A 01 53 77 20 74 6F 20 41 70 70 6A 43 09 01 69 6E 5F 62 65 64 3D 30 DF 43 09 01 69 5F 69 6E 66 6F 3D 36 98 43 08 01 62 63 20 30 78 32 35 16 43 07 01 70 66 3B 30 78 37 35 43 07 01 45 46 4C 4F 3A 30 88 43 06 01 43 63 4D 3B 31 5F 43 09 01 43 63 50 3B 31 3B 4E 41 67 43 0D 01 43 63 56 3B 36 34 36 34 31 30 33 36",
            "2F F2 43 26 43 0F 01 43 68 67 53 74 3B 30 30 30 30 30 38 31 65 64 43 0A 01 46 47 64 63 61 70 3B 33 31 98 43 0E 01 74 65 66 3B 31 32 63 30 3B 66 66 66 66 DC 61 06 01 24 64 00 00 00 01 43 09 01 42 4D 56 62 49 3B 35 30 DE 43 0F 01 43 68 67 53 74 3B 30 30 30 30 30 38 31 38 0C 43 0C A1 08 62 6C 65 73 65 63 6B 3B 31 35 10 43 0D 99 03 62 6C 65 70 32 35 36 3B 34 30 39 7E 61 0F 03 09 00 00 00 00 00 00 00 00 00 00 00 00 00 89 61 0E 01 0A 00 00 00 00 1E 00 00 00 00 00 00 00 3C 61 0E 01 0D 00 00 00 00 00 00 00 00 00 00 00 00 2E 61 0B 01 0C 02 00 00 00 2D 00 00 00 00 E8 43 0B 01 61 63 6D 5F 62 6D 61 34 35 36 31 43 0A 55 4D 46 43 3B 35 30 30 3B 34 15 43 0B 01 72 64 61 74 61 20 69 6E 69 74 DA 61 0B 01 1F 27 05 00 01 00 00 04 03 01 44 43",
            "2F F2 43 09 03 46 47 56 66 25 3B 38 39 32 43 06 01 42 4C 53 3B 33 5B 61 09 06 29 04 0A 03 00 00 04 00 50 43 0B 01 63 68 67 5F 72 70 3B 30 3B 30 4B 61 0F 01 09 8D 35 02 00 65 00 00 00 82 04 00 00 80 E9 61 0F 01 28 00 00 00 00 00 00 00 00 00 00 00 00 00 6B 61 0F 01 28 01 00 00 00 00 00 00 00 00 00 00 00 00 11 43 10 D8 03 63 68 67 76 3B 36 38 33 32 3B 35 36 35 36 F5 43 0C 01 63 68 67 5F 68 73 3B 35 36 35 36 00 61 07 AD 05 0F 05 00 02 00 B0 43 09 32 63 68 67 5F 62 63 3B 33 2C 61 10 D4 17 36 80 03 01 01 32 30 32 36 30 35 32 35 32 7F 61 0A 01 36 01 35 30 34 35 34 34 39 4D 43 0A B6 12 63 68 67 5F 62 63 3B 33 8A 61 0C E6 0D 36 04 17 00 00 00 00 00 00 00 7A 61 0B 94 09 3D 00 00 00 01 01 00 00 00 7D 61 04 01 3D 01 00 39 61 0B DB 0F",
            "2F F2 43 3D 00 00 01 02 14 00 00 00 A8 61 0F 01 3D 01 00 4F CB 8E CA 4F CB 8E CA 86 C9 3B D9 61 0B 01 3D 01 C6 75 C9 A0 BA 48 CA 2D 23 61 07 A7 09 0F 05 00 02 00 AD 61 0B B1 01 3D 00 00 02 01 04 00 00 00 FC 61 07 01 3D 01 4F CB 7C CA 0A 61 0B 8A 0A 3D 00 00 04 01 02 00 00 00 5F 61 05 01 3D 01 0F 00 4C 43 0F CA 26 63 68 67 5F 69 6E 64 3B 31 30 30 3B 31 00 61 10 D9 0D 04 63 68 67 5F 72 70 3B 31 3B 36 37 30 36 38 43 10 BC 01 63 68 67 76 3B 36 37 32 30 3B 35 36 35 36 0A 43 0C 01 63 68 67 5F 68 73 3B 35 36 37 30 D8 43 0F B4 08 63 68 67 5F 69 6E 64 3B 31 30 30 3B 31 29 61 10 D9 0D 04 63 68 67 5F 72 70 3B 31 3B 36 37 30 36 96 43 0B 01 63 68 67 5F 72 63 3B 31 3B 31 AD 43 0F 59 63 68 67 76 3B 36 35 36 36 3B 36 30 33 34 64 43 0C 01",
            "2F F2 43 63 68 67 5F 68 73 3B 36 30 34 38 0A 43 0F B6 08 63 68 67 5F 69 6E 64 3B 31 30 30 3B 31 D5 61 10 D9 0D 04 63 68 67 5F 72 70 3B 31 3B 36 35 35 32 E0 43 0F 57 63 68 67 76 3B 36 35 36 36 3B 36 30 33 34 2C 43 0C 01 63 68 67 5F 68 73 3B 36 30 34 38 2A 43 0F B6 08 63 68 67 5F 69 6E 64 3B 31 30 30 3B 31 AB 61 10 D9 0D 04 63 68 67 5F 72 70 3B 31 3B 36 35 35 32 2D 43 0B 01 63 68 67 5F 72 63 3B 30 3B 31 B4 43 10 BD 01 63 68 67 76 3B 36 37 32 30 3B 34 35 33 36 5D 43 0C 01 63 68 67 5F 68 73 3B 35 36 37 30 BA 43 0F B6 08 63 68 67 5F 69 6E 64 3B 31 30 30 3B 31 17 61 10 D8 0D 04 63 68 67 5F 72 70 3B 31 3B 36 37 30 36 EE 43 10 BD 01 63 68 67 76 3B 36 37 32 30 3B 35 36 35 36 6F 43 0C 01 63 68 67 5F 68 73 3B 35 36 37 30 97 43 0F B6",
            "2F F2 43 08 63 68 67 5F 69 6E 64 3B 31 30 30 3B 31 A3 61 10 D8 0D 04 63 68 67 5F 72 70 3B 31 3B 36 37 30 36 D2 43 0B 01 63 68 67 5F 72 63 3B 31 3B 31 9B 43 0F 58 63 68 67 76 3B 36 35 36 36 3B 36 30 33 34 F3 43 0C 01 63 68 67 5F 68 73 3B 36 30 33 34 4B 43 0F B5 08 63 68 67 5F 69 6E 64 3B 31 30 30 3B 31 C3 61 10 D8 0D 04 63 68 67 5F 72 70 3B 31 3B 36 35 35 32 C8 43 0F 59 63 68 67 76 3B 36 35 36 36 3B 36 30 33 34 98 43 0C 01 63 68 67 5F 68 73 3B 36 30 34 38 F4 43 0F B6 08 63 68 67 5F 69 6E 64 3B 31 30 30 3B 31 B8 61 10 D9 0D 04 63 68 67 5F 72 70 3B 31 3B 36 35 33 38 A5 43 0B 01 63 68 67 5F 72 63 3B 30 3B 31 20 43 10 BB 01 63 68 67 76 3B 36 37 33 34 3B 35 36 35 36 82 43 0C 01 63 68 67 5F 68 73 3B 35 36 35 36 F5 43 0F B6 08 63",
            "2F EE 43 68 67 5F 69 6E 64 3B 31 30 30 3B 31 E2 61 10 D9 0D 04 63 68 67 5F 72 70 3B 31 3B 36 37 30 36 2C 43 10 BC 01 63 68 67 76 3B 36 37 32 30 3B 35 36 35 36 03 43 0C 01 63 68 67 5F 68 73 3B 35 36 37 30 22 43 0F B5 08 63 68 67 5F 69 6E 64 3B 31 30 30 3B 31 EB 61 10 D9 0D 04 63 68 67 5F 72 70 3B 31 3B 36 37 30 36 E4 43 0B 01 63 68 67 5F 72 63 3B 31 3B 31 DF 43 0F 58 63 68 67 76 3B 36 35 36 36 3B 36 30 33 34 AB 43 0C 01 63 68 67 5F 68 73 3B 36 30 34 38 32 43 0F B4 08 63 68 67 5F 69 6E 64 3B 31 30 30 3B 31 4F 61 10 E5 0D 04 63 68 67 5F 72 70 3B 31 3B 36 35 35 32 FE 43 0F 4D 63 68 67 76 3B 36 35 36 36 3B 36 30 33 34 BB 43 0C 01 63 68 67 5F 68 73 3B 36 30 36 32 2E 43 0F B6 08 63 68 67 5F 69 6E 64 3B 31 30 30 3B 31",
            "2F F2 43 8B 06 09 61 12 C5 D0 DA 04 04 63 68 67 5F 72 70 3B 31 3B 36 35 33 38 B4 43 0B 01 63 68 67 5F 72 63 3B 30 3B 31 27 43 10 BE 01 63 68 67 76 3B 36 37 36 32 3B 35 36 35 36 AB 43 0C 01 63 68 67 5F 68 73 3B 35 36 35 36 60 43 0F B6 08 63 68 67 5F 69 6E 64 3B 31 30 30 3B 31 6D 61 10 D8 0D 04 63 68 67 5F 72 70 3B 31 3B 36 37 30 36 10 43 10 BC 01 63 68 67 76 3B 36 37 32 30 3B 35 36 35 36 61 43 0C 01 63 68 67 5F 68 73 3B 35 36 37 30 68 43 0F B5 08 63 68 67 5F 69 6E 64 3B 31 30 30 3B 31 6D 61 10 D9 0D 04 63 68 67 5F 72 70 3B 31 3B 36 37 30 36 46 43 0B 01 63 68 67 5F 72 63 3B 31 3B 31 52 43 0F 59 63 68 67 76 3B 36 35 36 36 3B 36 30 33 34 19 43 0C 01 63 68 67 5F 68 73 3B 36 30 34 38 24 43 0F B4 08 63 68 67 5F 69 6E 64 3B 31 30",
            "2F F2 43 30 3B 31 30 61 10 D9 0D 04 63 68 67 5F 72 70 3B 31 3B 36 35 33 38 20 43 0F 59 63 68 67 76 3B 36 35 36 36 3B 36 30 33 34 E7 43 0C 01 63 68 67 5F 68 73 3B 36 30 34 38 07 43 0F B5 08 63 68 67 5F 69 6E 64 3B 31 30 30 3B 31 A9 61 10 D8 0D 04 63 68 67 5F 72 70 3B 31 3B 36 35 35 32 C9 43 0B 01 63 68 67 5F 72 63 3B 30 3B 31 4E 43 10 BD 01 63 68 67 76 3B 36 37 32 30 3B 35 36 31 34 77 43 0C 01 63 68 67 5F 68 73 3B 35 36 37 30 DF 43 0F B5 08 63 68 67 5F 69 6E 64 3B 31 30 30 3B 31 75 61 10 D8 0D 04 63 68 67 5F 72 70 3B 31 3B 36 37 30 36 09 43 10 BD 01 63 68 67 76 3B 36 37 34 38 3B 35 35 31 36 B8 43 0C 01 63 68 67 5F 68 73 3B 35 36 37 30 EC 43 0F B4 08 63 68 67 5F 69 6E 64 3B 31 30 30 3B 31 92 61 10 D8 0D 04 63 68 67 5F 72 70",
            "2F F2 43 3B 31 3B 36 37 30 36 76 43 0B 01 63 68 67 5F 72 63 3B 31 3B 31 BB 43 0F 58 63 68 67 76 3B 36 35 36 36 3B 36 30 32 30 71 43 0C 01 63 68 67 5F 68 73 3B 36 30 34 38 02 43 0F B5 08 63 68 67 5F 69 6E 64 3B 31 30 30 3B 31 3A 61 10 D8 0D 04 63 68 67 5F 72 70 3B 31 3B 36 35 33 38 1A 43 0F 5A 63 68 67 76 3B 36 35 36 36 3B 36 30 33 34 DC 43 0C 01 63 68 67 5F 68 73 3B 36 30 34 38 F7 43 0F B4 08 63 68 67 5F 69 6E 64 3B 31 30 30 3B 31 40 61 10 D8 0D 04 63 68 67 5F 72 70 3B 31 3B 36 35 33 38 2F 43 0B 01 63 68 67 5F 72 63 3B 30 3B 31 F0 43 10 BD 01 63 68 67 76 3B 36 37 32 30 3B 34 35 36 34 C9 43 0C 01 63 68 67 5F 68 73 3B 35 36 37 30 26 43 0F B6 08 63 68 67 5F 69 6E 64 3B 31 30 30 3B 31 98 61 10 D9 0D 04 63 68 67 5F 72 70 3B 31",
            "2F F2 43 3B 36 37 30 36 7C 43 10 BC 01 63 68 67 76 3B 36 37 36 32 3B 35 36 35 36 01 43 0C 01 63 68 67 5F 68 73 3B 35 36 37 30 D1 43 0F B5 08 63 68 67 5F 69 6E 64 3B 31 30 30 3B 31 CC 61 10 D8 0D 04 63 68 67 5F 72 70 3B 31 3B 36 37 30 36 B3 43 0B 01 63 68 67 5F 72 63 3B 31 3B 31 97 43 0F 59 63 68 67 76 3B 36 35 36 36 3B 36 30 33 34 B3 43 0C 01 63 68 67 5F 68 73 3B 36 30 34 38 93 43 0F B4 08 63 68 67 5F 69 6E 64 3B 31 30 30 3B 31 FA 61 10 D8 0D 04 63 68 67 5F 72 70 3B 31 3B 36 35 33 38 AB 43 0F 5B 63 68 67 76 3B 36 35 36 36 3B 35 38 33 38 8B 43 0C 01 63 68 67 5F 68 73 3B 36 30 34 38 88 43 0F BD 08 63 68 67 5F 69 6E 64 3B 31 30 30 3B 31 A5 61 10 9D 08 04 63 68 67 5F 72 70 3B 34 3B 36 35 36 36 18 43 0B 01 63 68 67 5F 72 63 3B",
            "2F F2 43 30 3B 31 A3 43 10 F1 06 63 68 67 76 3B 36 38 33 32 3B 35 30 39 36 AE 43 0C 01 63 68 67 5F 68 73 3B 35 36 35 36 B6 43 0F B5 08 63 68 67 5F 69 6E 64 3B 31 30 30 3B 31 6A 61 10 D8 0D 04 63 68 67 5F 72 70 3B 31 3B 36 37 30 36 87 43 10 BE 01 63 68 67 76 3B 36 37 32 30 3B 35 36 34 32 92 43 0C 01 63 68 67 5F 68 73 3B 35 36 35 36 0E 43 0F B4 08 63 68 67 5F 69 6E 64 3B 31 30 30 3B 31 10 61 10 D8 0D 04 63 68 67 5F 72 70 3B 31 3B 36 37 30 36 2D 43 0B 01 63 68 67 5F 72 63 3B 31 3B 31 4C 43 0F 58 63 68 67 76 3B 36 35 36 36 3B 36 30 33 34 8E 43 0C 01 63 68 67 5F 68 73 3B 36 30 36 32 7B 43 0F B5 08 63 68 67 5F 69 6E 64 3B 31 30 30 3B 31 9C 61 10 D9 0D 04 63 68 67 5F 72 70 3B 31 3B 36 35 33 38 CC 43 0F 59 63 68 67 76 3B 36 35 39",
            "2F F2 43 34 3B 36 30 33 34 64 43 0C 01 63 68 67 5F 68 73 3B 36 30 34 38 6A 43 0F B6 08 63 68 67 5F 69 6E 64 3B 31 30 30 3B 31 C8 61 10 9E 08 04 63 68 67 5F 72 70 3B 34 3B 36 35 31 30 EC 43 0B 01 63 68 67 5F 72 63 3B 30 3B 31 5E 43 10 F7 06 63 68 67 76 3B 36 38 33 32 3B 35 36 35 36 2F 43 0C 01 63 68 67 5F 68 73 3B 35 36 35 36 0F 43 0F B6 08 63 68 67 5F 69 6E 64 3B 31 30 30 3B 31 27 61 10 D9 0D 04 63 68 67 5F 72 70 3B 31 3B 36 36 39 32 2D 43 10 BC 01 63 68 67 76 3B 36 37 32 30 3B 35 36 35 36 B1 43 0C 01 63 68 67 5F 68 73 3B 35 36 37 30 5F 43 0F B5 08 63 68 67 5F 69 6E 64 3B 31 30 30 3B 31 29 61 10 D8 0D 04 63 68 67 5F 72 70 3B 31 3B 36 37 30 36 96 43 0B 01 63 68 67 5F 72 63 3B 31 3B 31 ED 43 0F 59 63 68 67 76 3B 36 35 38 30",
            "2F E8 43 3B 36 30 33 34 19 43 0C 01 63 68 67 5F 68 73 3B 36 30 34 38 06 43 0F B4 08 63 68 67 5F 69 6E 64 3B 31 30 30 3B 31 66 61 10 D8 0D 04 63 68 67 5F 72 70 3B 31 3B 36 35 33 38 8C 43 0F 5B 63 68 67 76 3B 36 35 36 36 3B 36 30 33 34 68 43 0C 01 63 68 67 5F 68 73 3B 36 30 34 38 C0 43 0F B5 08 63 68 67 5F 69 6E 64 3B 31 30 30 3B 31 D7 61 10 D9 0D 04 63 68 67 5F 72 70 3B 31 3B 36 35 33 38 CE 43 0B 01 63 68 67 5F 72 63 3B 30 3B 31 51 43 10 BB 01 63 68 67 76 3B 36 37 32 30 3B 35 36 35 36 DB 43 0C 01 63 68 67 5F 68 73 3B 35 36 35 36 44 43 0F B4 08 63 68 67 5F 69 6E 64 3B 31 30 30 3B 31 D7 61 10 D8 0D 04 63 68 67 5F 72 70 3B 31 3B 36 37 30 36 60 43 10 BF 01 63 68 67 76 3B 36 37 32 30 3B 35 36 35 36",
            "2F F2 43 86 06 3E 43 0F D3 B9 DE 04 63 68 67 5F 68 73 3B 35 36 35 36 79 43 0F B5 08 63 68 67 5F 69 6E 64 3B 31 30 30 3B 31 91 61 10 D8 0D 04 63 68 67 5F 72 70 3B 31 3B 36 37 30 36 0E 43 0B 01 63 68 67 5F 72 63 3B 31 3B 31 36 43 0F 59 63 68 67 76 3B 36 35 36 36 3B 36 30 33 34 45 43 0C 01 63 68 67 5F 68 73 3B 36 30 33 34 47 43 0F BE 08 63 68 67 5F 69 6E 64 3B 31 30 30 3B 31 E3 61 10 D8 0D 04 63 68 67 5F 72 70 3B 31 3B 36 35 33 38 51 43 0F 50 63 68 67 76 3B 36 37 36 32 3B 36 30 33 34 67 43 0C 01 63 68 67 5F 68 73 3B 36 30 33 34 5A 43 0F B4 08 63 68 67 5F 69 6E 64 3B 31 30 30 3B 31 4C 61 10 D9 0D 04 63 68 67 5F 72 70 3B 31 3B 36 35 33 38 C9 43 0B 01 63 68 67 5F 72 63 3B 30 3B 31 2A 43 10 BD 01 63 68 67 76 3B 36 37 32 30 3B 34",
            "2F F2 43 35 32 32 F8 43 0C 01 63 68 67 5F 68 73 3B 35 36 37 30 B2 43 0F B6 08 63 68 67 5F 69 6E 64 3B 31 30 30 3B 31 BB 61 10 D8 0D 04 63 68 67 5F 72 70 3B 31 3B 36 37 30 36 06 43 10 BC 01 63 68 67 76 3B 36 37 32 30 3B 35 36 35 36 E2 43 0C 01 63 68 67 5F 68 73 3B 35 36 37 30 11 43 0F B5 08 63 68 67 5F 69 6E 64 3B 31 30 30 3B 31 A4 61 10 D8 0D 04 63 68 67 5F 72 70 3B 31 3B 36 37 30 36 D6 43 0B 01 63 68 67 5F 72 63 3B 31 3B 31 0A 43 0F 58 63 68 67 76 3B 36 35 36 36 3B 36 30 33 34 DB 43 0C 01 63 68 67 5F 68 73 3B 36 30 36 32 E0 43 0F B5 08 63 68 67 5F 69 6E 64 3B 31 30 30 3B 31 A0 61 10 D8 0D 04 63 68 67 5F 72 70 3B 31 3B 36 35 33 38 F4 43 0F 59 63 68 67 76 3B 36 35 36 36 3B 36 30 33 34 27 43 0C 01 63 68 67 5F 68 73 3B 36 30",
            "2F F2 43 36 32 9A 43 0F B5 08 63 68 67 5F 69 6E 64 3B 31 30 30 3B 31 9C 61 10 9D 08 04 63 68 67 5F 72 70 3B 34 3B 36 35 31 30 8D 43 0B 01 63 68 67 5F 72 63 3B 30 3B 31 09 43 10 F8 06 63 68 67 76 3B 36 38 33 32 3B 35 35 37 32 91 43 0C 01 63 68 67 5F 68 73 3B 35 36 35 36 3B 43 0F B4 08 63 68 67 5F 69 6E 64 3B 31 30 30 3B 31 C1 61 10 D8 0D 04 63 68 67 5F 72 70 3B 31 3B 36 37 30 36 08 43 10 BF 01 63 68 67 76 3B 36 37 32 30 3B 35 36 35 36 59 43 0C 01 63 68 67 5F 68 73 3B 35 36 35 36 34 43 0F B4 08 63 68 67 5F 69 6E 64 3B 31 30 30 3B 31 08 61 10 D8 0D 04 63 68 67 5F 72 70 3B 31 3B 36 37 30 36 DC 43 0B 01 63 68 67 5F 72 63 3B 31 3B 31 89 43 0F 59 63 68 67 76 3B 36 35 36 36 3B 36 30 33 34 A7 43 0C 01 63 68 67 5F 68 73 3B 36 30 33",
            "2F F2 43 34 90 43 0F B5 08 63 68 67 5F 69 6E 64 3B 31 30 30 3B 31 D8 61 10 D8 0D 04 63 68 67 5F 72 70 3B 31 3B 36 35 32 34 14 43 0F 5A 63 68 67 76 3B 36 35 36 36 3B 36 30 34 38 C5 43 0C 01 63 68 67 5F 68 73 3B 36 30 34 38 87 43 0F B4 08 63 68 67 5F 69 6E 64 3B 31 30 30 3B 31 BA 61 10 D9 0D 04 63 68 67 5F 72 70 3B 31 3B 36 35 33 38 F9 43 0B 01 63 68 67 5F 72 63 3B 30 3B 31 81 43 10 BC 01 63 68 67 76 3B 36 37 32 30 3B 35 36 35 36 15 43 0C 01 63 68 67 5F 68 73 3B 35 36 35 36 AD 43 0F B5 08 63 68 67 5F 69 6E 64 3B 31 30 30 3B 31 C3 61 10 D8 0D 04 63 68 67 5F 72 70 3B 31 3B 36 37 30 36 94 43 10 BE 01 63 68 67 76 3B 36 37 32 30 3B 35 36 35 36 0A 43 0C 01 63 68 67 5F 68 73 3B 35 36 35 36 FC 43 0F B5 08 63 68 67 5F 69 6E 64 3B 31",
            "2F F2 43 30 30 3B 31 08 61 10 D8 0D 04 63 68 67 5F 72 70 3B 31 3B 36 37 30 36 68 43 0B 01 63 68 67 5F 72 63 3B 31 3B 31 DF 43 0F 59 63 68 67 76 3B 36 37 36 32 3B 36 30 33 34 B1 43 0C 01 63 68 67 5F 68 73 3B 36 30 36 32 E6 43 0F B4 08 63 68 67 5F 69 6E 64 3B 31 30 30 3B 31 42 61 10 DB 0D 04 63 68 67 5F 72 70 3B 31 3B 36 35 32 34 07 43 0F 58 63 68 67 76 3B 36 35 36 36 3B 35 38 31 30 87 43 0C 01 63 68 67 5F 68 73 3B 36 30 34 38 6E 43 0F B6 08 63 68 67 5F 69 6E 64 3B 31 30 30 3B 31 30 61 10 D8 0D 04 63 68 67 5F 72 70 3B 31 3B 36 35 32 34 35 43 0B 01 63 68 67 5F 72 63 3B 30 3B 31 B8 43 10 BB 01 63 68 67 76 3B 36 37 39 30 3B 35 36 35 36 94 43 0C 01 63 68 67 5F 68 73 3B 35 36 35 36 0C 43 0F B5 08 63 68 67 5F 69 6E 64 3B 31 30 30",
            "2F F2 43 3B 31 63 61 10 D8 0D 04 63 68 67 5F 72 70 3B 31 3B 36 37 30 36 1C 43 10 BE 01 63 68 67 76 3B 36 37 36 32 3B 35 36 35 36 D6 43 0C 01 63 68 67 5F 68 73 3B 35 36 37 30 43 43 0F B4 08 63 68 67 5F 69 6E 64 3B 31 30 30 3B 31 2E 61 10 D8 0D 04 63 68 67 5F 72 70 3B 31 3B 36 37 30 36 17 43 0B 01 63 68 67 5F 72 63 3B 31 3B 31 21 43 0F 58 63 68 67 76 3B 36 35 36 36 3B 36 30 33 34 8C 43 0C 01 63 68 67 5F 68 73 3B 36 30 34 38 1D 43 0F B6 08 63 68 67 5F 69 6E 64 3B 31 30 30 3B 31 12 61 10 D8 0D 04 63 68 67 5F 72 70 3B 31 3B 36 35 33 38 95 43 0F 59 63 68 67 76 3B 36 35 36 36 3B 36 30 33 34 CD 43 0C 01 63 68 67 5F 68 73 3B 36 30 34 38 2B 43 0F B4 08 63 68 67 5F 69 6E 64 3B 31 30 30 3B 31 52 61 10 D9 0D 04 63 68 67 5F 72 70 3B 31",
            "2F E3 43 3B 36 35 33 38 7A 43 0B 01 63 68 67 5F 72 63 3B 30 3B 31 43 43 10 BC 01 63 68 67 76 3B 36 37 32 30 3B 34 35 33 36 53 43 0C 01 63 68 67 5F 68 73 3B 35 36 37 30 7A 43 0F B5 08 63 68 67 5F 69 6E 64 3B 31 30 30 3B 31 D0 61 10 D8 0D 04 63 68 67 5F 72 70 3B 31 3B 36 37 30 36 94 43 10 BE 01 63 68 67 76 3B 36 37 32 30 3B 35 36 34 32 F9 43 0C 01 63 68 67 5F 68 73 3B 35 36 35 36 27 43 0F B4 08 63 68 67 5F 69 6E 64 3B 31 30 30 3B 31 BD 61 10 D8 0D 04 63 68 67 5F 72 70 3B 31 3B 36 37 30 36 38 43 0B 01 63 68 67 5F 72 63 3B 31 3B 31 09 43 0F 58 63 68 67 76 3B 36 35 38 30 3B 36 30 33 34 07 43 0C 01 63 68 67 5F 68 73 3B 36 30 34 38 5B 43 0F B4 08 63 68 67 5F 69 6E 64 3B 31 30 30 3B 31",
            "2F F2 43 94 06 3C 61 12 C4 B6 E2 04 04 63 68 67 5F 72 70 3B 31 3B 36 35 33 38 E7 43 0F 5A 63 68 67 76 3B 36 35 38 30 3B 36 30 33 34 2D 43 0C 01 63 68 67 5F 68 73 3B 36 30 33 34 CE 43 0F B5 08 63 68 67 5F 69 6E 64 3B 31 30 30 3B 31 21 43 0F E6 1C 63 68 67 5F 69 6E 64 3B 31 30 30 3B 31 7F 43 0F E3 1C 63 68 67 5F 69 6E 64 3B 31 30 30 3B 31 61 43 0F E2 1C 63 68 67 5F 69 6E 64 3B 31 30 30 3B 31 8F 43 0C 9C 08 63 68 67 5F 72 63 3B 30 3B 31 43 43 0F C9 14 63 68 67 5F 69 6E 64 3B 31 30 30 3B 31 F8 43 0F E1 1C 63 68 67 5F 69 6E 64 3B 31 30 30 3B 31 7F 43 0F E3 1C 63 68 67 5F 69 6E 64 3B 31 30 30 3B 31 C6 43 0F E2 1C 63 68 67 5F 69 6E 64 3B 31 30 30 3B 31 60 43 0F E3 1C 63 68 67 5F 69 6E 64 3B 31 30 30 3B 31 A2 61 07 FB 12 0F 05 00",
            "2F F2 43 05 13 62 43 0C D9 09 62 6C 65 73 65 63 6B 3B 31 37 47 43 0D CA 03 62 6C 65 70 32 35 36 3B 34 35 38 68 43 0E 06 63 68 67 5F 69 6E 64 3B 31 30 30 3B 31 BB 61 10 9D 08 04 63 68 67 5F 72 70 3B 34 3B 36 38 31 38 00 43 10 B6 03 63 68 67 76 3B 36 38 33 32 3B 35 32 32 32 D4 43 0C 01 63 68 67 5F 68 73 3B 35 36 35 36 B6 43 0F B5 08 63 68 67 5F 69 6E 64 3B 31 30 30 3B 31 7C 61 10 D8 0D 04 63 68 67 5F 72 70 3B 31 3B 36 37 30 36 86 43 0B 01 63 68 67 5F 72 63 3B 31 3B 31 E7 43 0F 59 63 68 67 76 3B 36 35 36 36 3B 36 30 33 34 4E 43 0C 01 63 68 67 5F 68 73 3B 36 30 34 38 99 43 0F B6 08 63 68 67 5F 69 6E 64 3B 31 30 30 3B 31 BD 61 10 D8 0D 04 63 68 67 5F 72 70 3B 31 3B 36 35 32 34 DE 43 0F 59 63 68 67 76 3B 36 35 36 36 3B 36 30 33",
            "2F F2 43 34 C8 43 0C 01 63 68 67 5F 68 73 3B 36 30 33 34 D8 43 0F B4 08 63 68 67 5F 69 6E 64 3B 31 30 30 3B 31 2D 61 10 D8 0D 04 63 68 67 5F 72 70 3B 31 3B 36 35 33 38 AC 43 0B 01 63 68 67 5F 72 63 3B 30 3B 31 04 43 10 BD 01 63 68 67 76 3B 36 37 32 30 3B 35 35 38 36 A2 43 0C 01 63 68 67 5F 68 73 3B 35 36 37 30 62 43 0F B4 08 63 68 67 5F 69 6E 64 3B 31 30 30 3B 31 DB 61 10 D9 0D 04 63 68 67 5F 72 70 3B 31 3B 36 36 39 32 E1 43 10 BB 01 63 68 67 76 3B 36 37 32 30 3B 34 39 39 38 3E 43 0C 01 63 68 67 5F 68 73 3B 35 36 35 36 89 43 0F B5 08 63 68 67 5F 69 6E 64 3B 31 30 30 3B 31 E5 61 10 D8 0D 04 63 68 67 5F 72 70 3B 31 3B 36 37 30 36 E0 43 0B 01 63 68 67 5F 72 63 3B 31 3B 31 C2 43 0F 58 63 68 67 76 3B 36 37 36 32 3B 36 30 33 34",
            "2F F2 43 BA 43 0C 01 63 68 67 5F 68 73 3B 36 30 34 38 F6 43 0F B4 08 63 68 67 5F 69 6E 64 3B 31 30 30 3B 31 83 61 10 D8 0D 04 63 68 67 5F 72 70 3B 31 3B 36 35 32 34 39 43 0F 5B 63 68 67 76 3B 36 35 35 32 3B 36 30 33 34 FD 43 0C 01 63 68 67 5F 68 73 3B 36 30 33 34 6F 43 0F B6 08 63 68 67 5F 69 6E 64 3B 31 30 30 3B 31 F6 61 10 D8 0D 04 63 68 67 5F 72 70 3B 31 3B 36 35 33 38 B3 43 0B 01 63 68 67 5F 72 63 3B 30 3B 31 BB 43 10 BB 01 63 68 67 76 3B 36 37 32 30 3B 35 36 34 32 89 43 0C 01 63 68 67 5F 68 73 3B 35 36 35 36 21 43 0F B5 08 63 68 67 5F 69 6E 64 3B 31 30 30 3B 31 C9 61 10 D8 0D 04 63 68 67 5F 72 70 3B 31 3B 36 37 30 36 97 43 10 BE 01 63 68 67 76 3B 36 37 32 30 3B 35 36 34 32 C3 43 0C 01 63 68 67 5F 68 73 3B 35 36 35 36",
            "2F F2 43 AF 43 0F B4 08 63 68 67 5F 69 6E 64 3B 31 30 30 3B 31 E4 61 10 D8 0D 04 63 68 67 5F 72 70 3B 31 3B 36 36 39 32 C9 43 0B 01 63 68 67 5F 72 63 3B 31 3B 31 E7 43 0F 5A 63 68 67 76 3B 36 35 36 36 3B 36 30 33 34 4E 43 0C 01 63 68 67 5F 68 73 3B 36 30 34 38 A7 43 0F B5 08 63 68 67 5F 69 6E 64 3B 31 30 30 3B 31 17 61 10 D8 0D 04 63 68 67 5F 72 70 3B 31 3B 36 35 33 38 92 43 0F 5A 63 68 67 76 3B 36 35 35 32 3B 35 39 30 38 4D 43 0C 01 63 68 67 5F 68 73 3B 36 30 34 38 8D 43 0F B5 08 63 68 67 5F 69 6E 64 3B 31 30 30 3B 31 49 61 10 D8 0D 04 63 68 67 5F 72 70 3B 31 3B 36 35 32 34 A7 43 0B 01 63 68 67 5F 72 63 3B 30 3B 31 E9 43 10 BC 01 63 68 67 76 3B 36 37 32 30 3B 35 36 34 32 98 43 0C 01 63 68 67 5F 68 73 3B 35 36 34 32 B9 43",
            "2F F2 43 0F B5 08 63 68 67 5F 69 6E 64 3B 31 30 30 3B 31 C0 61 10 D8 0D 04 63 68 67 5F 72 70 3B 31 3B 36 37 30 36 DB 43 10 BE 01 63 68 67 76 3B 36 37 32 30 3B 35 36 34 32 77 43 0C 01 63 68 67 5F 68 73 3B 35 36 35 36 D2 43 0F B5 08 63 68 67 5F 69 6E 64 3B 31 30 30 3B 31 F9 61 10 D8 0D 04 63 68 67 5F 72 70 3B 31 3B 36 37 30 36 5C 43 0B 01 63 68 67 5F 72 63 3B 31 3B 31 AF 43 0F 59 63 68 67 76 3B 36 35 38 30 3B 36 30 33 34 C1 43 0C 01 63 68 67 5F 68 73 3B 36 30 33 34 B4 43 0F B4 08 63 68 67 5F 69 6E 64 3B 31 30 30 3B 31 D0 61 10 D8 0D 04 63 68 67 5F 72 70 3B 31 3B 36 35 33 38 D3 43 0F 5B 63 68 67 76 3B 36 35 36 36 3B 36 30 33 34 CC 43 0C 01 63 68 67 5F 68 73 3B 36 30 34 38 7A 43 0F B4 08 63 68 67 5F 69 6E 64 3B 31 30 30 3B 31",
            "2F F1 43 C6 61 10 D8 0D 04 63 68 67 5F 72 70 3B 31 3B 36 35 33 38 0E 43 0B 01 63 68 67 5F 72 63 3B 30 3B 31 6D 43 10 BD 01 63 68 67 76 3B 36 37 32 30 3B 35 36 35 36 C0 43 0C 01 63 68 67 5F 68 73 3B 35 36 35 36 06 43 0F B4 08 63 68 67 5F 69 6E 64 3B 31 30 30 3B 31 4E 61 10 D8 0D 04 63 68 67 5F 72 70 3B 31 3B 36 36 39 32 9F 43 10 BD 01 63 68 67 76 3B 36 37 36 32 3B 35 32 30 38 61 43 0C 01 63 68 67 5F 68 73 3B 35 36 35 36 62 43 0F B4 08 63 68 67 5F 69 6E 64 3B 31 30 30 3B 31 E8 61 10 D8 0D 04 63 68 67 5F 72 70 3B 31 3B 36 37 30 36 F2 43 0B 01 63 68 67 5F 72 63 3B 31 3B 31 DA 43 0F 5A 63 68 67 76 3B 36 35 35 32 3B 36 30 33 34 F6 43 0C 01 63 68 67 5F 68 73 3B 36 30 34 38 1C 43 0F B4 08 63 68 67 5F 69 6E 64 3B 31 30 30 3B 31",
            "2F F2 43 8A 06 91 61 12 EF F1 E7 04 04 63 68 67 5F 72 70 3B 31 3B 36 35 32 34 F5 43 0F 5A 63 68 67 76 3B 36 35 35 32 3B 36 30 32 30 8F 43 0C 01 63 68 67 5F 68 73 3B 36 30 33 34 3F 43 0F B5 08 63 68 67 5F 69 6E 64 3B 31 30 30 3B 31 26 61 10 D8 0D 04 63 68 67 5F 72 70 3B 31 3B 36 35 32 34 99 43 0B 01 63 68 67 5F 72 63 3B 30 3B 31 2B 43 10 BD 01 63 68 67 76 3B 36 37 32 30 3B 35 36 34 32 1B 43 0C 01 63 68 67 5F 68 73 3B 35 36 35 36 33 43 0F B5 08 63 68 67 5F 69 6E 64 3B 31 30 30 3B 31 AC 61 10 D8 0D 04 63 68 67 5F 72 70 3B 31 3B 36 37 30 36 76 43 10 BD 01 63 68 67 76 3B 36 37 32 30 3B 35 36 35 36 1B 43 0C 01 63 68 67 5F 68 73 3B 35 36 35 36 F9 43 0F B5 08 63 68 67 5F 69 6E 64 3B 31 30 30 3B 31 AC 61 10 D8 0D 04 63 68 67 5F 72",
            "2F F2 43 70 3B 31 3B 36 37 30 36 7B 43 0B 01 63 68 67 5F 72 63 3B 31 3B 31 66 43 0F 58 63 68 67 76 3B 36 37 39 30 3B 36 30 33 34 D1 43 0C 01 63 68 67 5F 68 73 3B 36 30 34 38 63 43 0F B4 08 63 68 67 5F 69 6E 64 3B 31 30 30 3B 31 AC 61 10 D8 0D 04 63 68 67 5F 72 70 3B 31 3B 36 35 32 34 80 43 0F 5A 63 68 67 76 3B 36 35 36 36 3B 36 30 33 34 28 43 0C 01 63 68 67 5F 68 73 3B 36 30 33 34 81 43 0F B5 08 63 68 67 5F 69 6E 64 3B 31 30 30 3B 31 0B 61 10 D8 0D 04 63 68 67 5F 72 70 3B 31 3B 36 35 32 34 5D 43 0B 01 63 68 67 5F 72 63 3B 30 3B 31 35 43 10 BD 01 63 68 67 76 3B 36 37 32 30 3B 35 36 34 32 A7 43 0C 01 63 68 67 5F 68 73 3B 35 36 35 36 92 43 0F B4 08 63 68 67 5F 69 6E 64 3B 31 30 30 3B 31 75 61 10 D8 0D 04 63 68 67 5F 72 70 3B",
            "2F F2 43 31 3B 36 37 30 36 11 43 10 BC 01 63 68 67 76 3B 36 37 32 30 3B 35 36 34 32 26 43 0C 01 63 68 67 5F 68 73 3B 35 36 35 36 D2 43 0F B5 08 63 68 67 5F 69 6E 64 3B 31 30 30 3B 31 48 61 10 D8 0D 04 63 68 67 5F 72 70 3B 31 3B 36 37 30 36 76 43 0B 01 63 68 67 5F 72 63 3B 31 3B 31 53 43 0F 59 63 68 67 76 3B 36 35 36 36 3B 36 30 33 34 74 43 0C 01 63 68 67 5F 68 73 3B 36 30 34 38 22 43 0F B5 08 63 68 67 5F 69 6E 64 3B 31 30 30 3B 31 32 61 10 D8 0D 04 63 68 67 5F 72 70 3B 31 3B 36 35 33 38 77 43 0F 5A 63 68 67 76 3B 36 35 35 32 3B 35 39 30 38 96 43 0C 01 63 68 67 5F 68 73 3B 36 30 33 34 33 43 0F B4 08 63 68 67 5F 69 6E 64 3B 31 30 30 3B 31 CC 61 10 D8 0D 04 63 68 67 5F 72 70 3B 31 3B 36 35 33 38 C4 43 0B 01 63 68 67 5F 72 63",
            "2F F2 43 3B 30 3B 31 F9 43 10 BD 01 63 68 67 76 3B 36 37 37 36 3B 35 36 34 32 E0 43 0C 01 63 68 67 5F 68 73 3B 35 36 35 36 19 43 0F B6 08 63 68 67 5F 69 6E 64 3B 31 30 30 3B 31 53 61 10 D8 0D 04 63 68 67 5F 72 70 3B 31 3B 36 37 30 36 1D 43 10 BD 01 63 68 67 76 3B 36 37 32 30 3B 35 36 34 32 CA 43 0C 01 63 68 67 5F 68 73 3B 35 36 37 30 08 43 0F B5 08 63 68 67 5F 69 6E 64 3B 31 30 30 3B 31 77 61 10 D8 0D 04 63 68 67 5F 72 70 3B 31 3B 36 36 39 32 D1 43 0B 01 63 68 67 5F 72 63 3B 31 3B 31 92 43 0F 59 63 68 67 76 3B 36 37 36 32 3B 36 30 33 34 38 43 0C 01 63 68 67 5F 68 73 3B 36 30 34 38 0C 43 0F B4 08 63 68 67 5F 69 6E 64 3B 31 30 30 3B 31 18 61 10 D8 0D 04 63 68 67 5F 72 70 3B 31 3B 36 35 32 34 1D 43 0F 5B 63 68 67 76 3B 36 35",
            "2F F2 43 35 32 3B 36 30 33 34 0B 43 0C 01 63 68 67 5F 68 73 3B 36 30 34 38 59 43 0F B6 08 63 68 67 5F 69 6E 64 3B 31 30 30 3B 31 89 61 10 D8 0D 04 63 68 67 5F 72 70 3B 31 3B 36 35 32 34 B2 43 0B 01 63 68 67 5F 72 63 3B 30 3B 31 FA 43 10 BB 01 63 68 67 76 3B 36 37 32 30 3B 35 36 34 32 F3 43 0C 01 63 68 67 5F 68 73 3B 35 36 34 32 3C 43 0F B6 08 63 68 67 5F 69 6E 64 3B 31 30 30 3B 31 F6 61 10 D8 0D 04 63 68 67 5F 72 70 3B 31 3B 36 36 39 32 9F 43 10 BD 01 63 68 67 76 3B 36 37 36 32 3B 35 32 32 32 64 43 0C 01 63 68 67 5F 68 73 3B 35 36 35 36 EA 43 0F B4 08 63 68 67 5F 69 6E 64 3B 31 30 30 3B 31 C8 61 10 D8 0D 04 63 68 67 5F 72 70 3B 31 3B 36 37 30 36 FE 43 0B 01 63 68 67 5F 72 63 3B 31 3B 31 F0 43 0F 5A 63 68 67 76 3B 36 35 36",
            "2F F2 43 36 3B 36 30 33 34 87 43 0C 01 63 68 67 5F 68 73 3B 36 30 33 34 27 43 0F B6 08 63 68 67 5F 69 6E 64 3B 31 30 30 3B 31 42 61 10 D8 0D 04 63 68 67 5F 72 70 3B 31 3B 36 35 33 38 22 43 0F 59 63 68 67 76 3B 36 35 35 32 3B 35 38 33 38 F3 43 0C 01 63 68 67 5F 68 73 3B 36 30 33 34 C4 43 0F B4 08 63 68 67 5F 69 6E 64 3B 31 30 30 3B 31 E1 61 10 9E 08 04 63 68 67 5F 72 70 3B 34 3B 36 35 32 34 A0 43 0B 01 63 68 67 5F 72 63 3B 30 3B 31 AD 43 10 F7 06 63 68 67 76 3B 36 38 33 32 3B 35 36 35 36 2D 43 0C 01 63 68 67 5F 68 73 3B 35 36 35 36 5D 43 0F B5 08 63 68 67 5F 69 6E 64 3B 31 30 30 3B 31 A2 61 10 D8 0D 04 63 68 67 5F 72 70 3B 31 3B 36 37 30 36 6C 43 10 BC 01 63 68 67 76 3B 36 37 32 30 3B 35 36 35 36 D6 43 0C 01 63 68 67 5F 68",
            "2F E7 43 73 3B 35 36 35 36 00 43 0F B6 08 63 68 67 5F 69 6E 64 3B 31 30 30 3B 31 C9 61 10 D8 0D 04 63 68 67 5F 72 70 3B 31 3B 36 37 30 36 D6 43 0B 01 63 68 67 5F 72 63 3B 31 3B 31 84 43 0F 58 63 68 67 76 3B 36 35 35 32 3B 36 30 33 34 16 43 0C 01 63 68 67 5F 68 73 3B 36 30 34 38 5F 43 0F B4 08 63 68 67 5F 69 6E 64 3B 31 30 30 3B 31 C6 61 10 D8 0D 04 63 68 67 5F 72 70 3B 31 3B 36 35 32 34 E4 43 0F 5B 63 68 67 76 3B 36 35 35 32 3B 36 30 32 30 E1 43 0C 01 63 68 67 5F 68 73 3B 36 30 33 34 5A 43 0F B5 08 63 68 67 5F 69 6E 64 3B 31 30 30 3B 31 32 61 10 9D 08 04 63 68 67 5F 72 70 3B 34 3B 36 35 31 30 54 43 0B 01 63 68 67 5F 72 63 3B 30 3B 31 25 43 10 F7 06 63 68 67 76 3B 36 38 33 32 3B 34 35 36 34",
            "2F 27 43 24 00 CB 43 0F 92 DA EB 04 63 68 67 5F 68 73 3B 35 36 35 36 6C 43 0F B4 08 63 68 67 5F 69 6E 64 3B 31 30 30 3B 31",
        ]

        var acc = ExtEventFrameAccumulator()
        var frames: [Data] = []
        for hex in capturedPacketsHex {
            let pkt = try XCTUnwrap(FramingHelpers.data(fromHexString: hex))
            XCTAssertEqual(pkt[0], 0x2F)
            XCTAssertEqual(pkt[2], 0x43)
            let end = min(pkt.count, Int(pkt[1]) + 2)
            frames.append(contentsOf: acc.appendEnvelopeChunk(pkt.subdata(in: 3..<end)))
        }

        let confirm = try XCTUnwrap(FramingHelpers.data(fromHexString: "2F 0A 42 F4 01 00 42 99 04 00 00 00"))
        let conf = try XCTUnwrap(RingCommands.parseExtGetEventConfirmation(confirm))
        XCTAssertEqual(conf.eventCount, 500)
        XCTAssertEqual(conf.bytesLeft, 301_378)

        XCTAssertEqual(acc.lastBatchEnvelopeCount, 6)
        XCTAssertEqual(acc.lastBatchEventCount, 500)
        XCTAssertEqual(acc.lastBatchCrcFailureCount, 0)
        XCTAssertEqual(acc.lastBatchMalformedCount, 0)
        XCTAssertEqual(acc.bufferedByteCount, 0)
        XCTAssertEqual(frames.count, 500)

        // Anchor with captured SyncTimeResp (13 05 FE 2A 09 00 00) at 2026-12-07 05:43:00Z (= 1796622180s)
        let syncRespPkt = try XCTUnwrap(FramingHelpers.data(fromHexString: "13 05 FE 2A 09 00 00"))
        let parsedSync = try XCTUnwrap(RingCommands.parseSyncTimeResponse(syncRespPkt))
        let anchorRingMs = RingCommands.syncTimeMs(from: parsedSync)
        XCTAssertEqual(anchorRingMs, 60_083_000)

        var resolver = RingTimeResolver(anchors: [
            RingTimeAnchor(ringTimeMs: anchorRingMs, utcMs: 1_796_622_180_000, source: "command_0x12")
        ])

        let decoded = frames.compactMap { RingRecordDecoder.decode(rawBytes: $0, resolver: &resolver) }
        XCTAssertEqual(decoded.count, 500)

        let firstEnv = try XCTUnwrap(RingRecordDecoder.parseEnvelope(from: frames[0]))
        XCTAssertEqual(firstEnv.ringTimeMs, 9_815_059)

        if case .debugEventInd(let tsMs, let text) = decoded[1] {
            XCTAssertEqual(text, "blestda;50")
            // 9_815_109 ms - 60_083_000 ms = -50_267_891 ms -> 2026-12-06 (~13h58m earlier, NOT future)
            XCTAssertEqual(tsMs, 1_796_622_180_000 + (9_815_109 - 60_083_000))
        } else {
            XCTFail("Expected debugEventInd at index 1")
        }

        let lastEnv = try XCTUnwrap(RingRecordDecoder.parseEnvelope(from: frames[499]))
        XCTAssertEqual(lastEnv.ringTimeMs, 10_154_310)
        if case .debugEventInd(_, let text) = decoded[499] {
            XCTAssertEqual(text, "chg_ind;100;1")
        } else {
            XCTFail("Expected chg_ind debug event at index 499")
        }
    }

    func testAuthAndControlCommandResponses() {
        let nonceResp = Data([0x2f, 0x10, 0x2c]) + Data(repeating: 0xab, count: 15)
        XCTAssertEqual(RingCommands.parseGetAuthNonceResponse(nonceResp), Data(repeating: 0xab, count: 15))

        let authOk = Data([0x2f, 0x02, 0x2e, AuthResponse.success.rawValue])
        XCTAssertEqual(RingCommands.parseAuthenticateResponse(authOk), .success)

        let batt = Data([0x0d, 0x02, 87, 1])
        let parsedBatt = RingCommands.parseBatteryLevelResponse(batt)
        XCTAssertEqual(parsedBatt?.percentage, 87)
        XCTAssertEqual(parsedBatt?.isCharging, true)

        XCTAssertEqual(RingCommands.resetMemory(bleFactoryReset: false), Data([0x1a, 0x00]))
        XCTAssertEqual(RingCommands.resetMemory(bleFactoryReset: true), Data([0x1a, 0x01, 0x01]))
        XCTAssertEqual(RingCommands.parseResetMemoryResponse(Data([0x1b, 0x01, 0x00])), 0)
    }

    func testOuraManufacturerAdvertisementDecoding() {
        // Real captured packet from Gen 4 ring on charger without pairing mode active
        let idleOnCharger = OuraManufacturerAdvertisement.parse(manufacturerDataHex: "b20204622501")
        XCTAssertNotNil(idleOnCharger)
        XCTAssertEqual(idleOnCharger?.advVersion, 4)
        XCTAssertEqual(idleOnCharger?.hardwareTypeRaw, 6)
        XCTAssertEqual(idleOnCharger?.hardwareDisplayName, "Gen 4")
        XCTAssertEqual(idleOnCharger?.inFactoryReset, false)
        XCTAssertEqual(idleOnCharger?.inCharger, true)
        XCTAssertEqual(idleOnCharger?.inPairingMode, false)
        XCTAssertEqual(idleOnCharger?.requiresPairingActivation, true)
        XCTAssertEqual(idleOnCharger?.colorCode, 2)
        XCTAssertEqual(idleOnCharger?.sizeCode, 5)
        XCTAssertEqual(idleOnCharger?.designCode, 1)

        // Pairing mode active on same Gen 4 ring (bit 2 set -> 0x66) preserves hardwareFingerprint across mode switch
        let pairingActive = OuraManufacturerAdvertisement.parse(manufacturerDataHex: "b20204662501")
        XCTAssertEqual(pairingActive?.inCharger, true)
        XCTAssertEqual(pairingActive?.inPairingMode, true)
        XCTAssertEqual(pairingActive?.requiresPairingActivation, false)
        XCTAssertEqual(pairingActive?.hardwareFingerprint, idleOnCharger?.hardwareFingerprint)

        // Factory reset + charger + pairing active (0x67)
        let resetAndPairing = OuraManufacturerAdvertisement.parse(manufacturerDataHex: "b20204672501")
        XCTAssertEqual(resetAndPairing?.inFactoryReset, true)
        XCTAssertEqual(resetAndPairing?.inCharger, true)
        XCTAssertEqual(resetAndPairing?.inPairingMode, true)
        XCTAssertEqual(resetAndPairing?.requiresPairingActivation, false)

        // Adv v3 (Gen 3): mode nibble 2 means both inCharger & inPairingMode
        let gen3V3 = OuraManufacturerAdvertisement.parse(manufacturerDataHex: "b20203321401")
        XCTAssertEqual(gen3V3?.advVersion, 3)
        XCTAssertEqual(gen3V3?.inCharger, true)
        XCTAssertEqual(gen3V3?.inPairingMode, true)
        XCTAssertEqual(gen3V3?.requiresPairingActivation, false)

        // Adv v5 layout (bytes[6] is hardware type)
        let gen4V5 = OuraManufacturerAdvertisement.parse(manufacturerDataHex: "b2020506250106")
        XCTAssertEqual(gen4V5?.advVersion, 5)
        XCTAssertEqual(gen4V5?.hardwareTypeRaw, 6)
        XCTAssertEqual(gen4V5?.inCharger, true)
        XCTAssertEqual(gen4V5?.inPairingMode, true)
        XCTAssertEqual(gen4V5?.requiresPairingActivation, false)

        // Non-Oura manufacturer payload (Apple 0x004c) must return nil
        XCTAssertNil(OuraManufacturerAdvertisement.parse(manufacturerDataHex: "4c001005091847037d"))
    }

    func testSetAuthKeyStatusEvaluationMatchesOuraSpec() throws {
        // 0 = success, 5 = success (prod tests pending flag per SetAuthKey.java:52)
        XCTAssertNoThrow(try RingSession.evaluateSetAuthKeyStatus(0))
        XCTAssertNoThrow(try RingSession.evaluateSetAuthKeyStatus(5))

        // 1 = AUTH_KEY_ALREADY_SET -> triggers Reset & Claim flow instead of manual key entry
        XCTAssertThrowsError(try RingSession.evaluateSetAuthKeyStatus(1)) { error in
            XCTAssertEqual(error as? RingSessionError, .ringAlreadyClaimed)
        }

        // Other non-zero statuses surface typed setAuthKeyFailed
        XCTAssertThrowsError(try RingSession.evaluateSetAuthKeyStatus(2)) { error in
            XCTAssertEqual(error as? RingSessionError, .setAuthKeyFailed(2))
        }

        // Random generated key length invariant (invisible to user)
        let generated = try RingCrypto.generateRandomAuthKey()
        XCTAssertEqual(generated.count, 16)
    }

    func testStalePairingErrorAndResetStageDescriptions() {
        let uid = UUID()
        let bleErr = BLETransportError.stalePairingInformation(uid, "Peer removed pairing information (domain=CBErrorDomain code=14)")
        XCTAssertTrue(bleErr.localizedDescription.contains("Forget This Device"))

        let sessionErr = RingSessionError.postResetPairingConflict(peripheralId: uid, detail: "Peer removed pairing information (domain=CBErrorDomain code=14)")
        XCTAssertTrue(sessionErr.localizedDescription.contains("glowing blue"))
        XCTAssertTrue(sessionErr.localizedDescription.contains("Forget This Device"))

        XCTAssertNotEqual(ClaimedRingPromptStage.confirmFactoryReset, .forgotDeviceRequired(isAlreadyReset: true))
        XCTAssertNotEqual(ClaimedRingPromptStage.forgotDeviceRequired(isAlreadyReset: false), .forgotDeviceRequired(isAlreadyReset: true))
    }

    @MainActor
    func testInactivityResetPolicyAndStoreResetsToTodayAfter10Minutes() async throws {
        let base = Date(timeIntervalSince1970: 1_796_622_000)
        XCTAssertTrue(InactivityResetPolicy.shouldResetToToday(lastActivity: nil, now: base))
        XCTAssertFalse(InactivityResetPolicy.shouldResetToToday(lastActivity: base, now: base.addingTimeInterval(600)))
        XCTAssertTrue(InactivityResetPolicy.shouldResetToToday(lastActivity: base, now: base.addingTimeInterval(600.1)))

        let suiteName = "freering.inactivity.test.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defaults.removePersistentDomain(forName: suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let tempDB = FileManager.default.temporaryDirectory.appendingPathComponent("freering_inactivity_\(UUID().uuidString).sqlite")
        defer { try? FileManager.default.removeItem(at: tempDB) }

        let store = try RingStore(databaseURL: tempDB)
        await store.loadInitialDatabaseState()
        await store.loadDay("2026-12-01")
        XCTAssertEqual(store.selectedDayKey, "2026-12-01")

        // 5 minutes inactivity: preserve selected historical day
        store.noteUserActivity(at: base, userDefaults: defaults)
        let resetAt5m = await store.evaluateInactivityAndResetToTodayIfNeeded(
            now: base.addingTimeInterval(300),
            userDefaults: defaults
        )
        XCTAssertFalse(resetAt5m)
        XCTAssertEqual(store.selectedDayKey, "2026-12-01")

        // > 10 minutes inactivity: reset main view back to today's Oura day key
        let now11m = base.addingTimeInterval(605)
        let resetAt11m = await store.evaluateInactivityAndResetToTodayIfNeeded(
            now: now11m,
            userDefaults: defaults
        )
        XCTAssertTrue(resetAt11m)
        XCTAssertEqual(store.selectedDayKey, RingTimeResolver.ouraDayKey(for: now11m))
    }

    func testRingSessionPreservesFIFOPacketOrderAcrossRapidBurst() async {
        final class Collector: @unchecked Sendable {
            private let lock = NSLock()
            var values: [Int] = []
            func append(_ v: Int) {
                lock.lock()
                values.append(v)
                lock.unlock()
            }
            func snapshot() -> [Int] {
                lock.lock()
                defer { lock.unlock() }
                return values
            }
        }

        let expected = Array(1...40)
        for _ in 0..<5 {
            let session = RingSession()
            let collector = Collector()
            let allDelivered = expectation(description: "40 FIFO battery packets delivered")
            await session.setCallbacks(
                onLog: nil,
                onLive: nil,
                onBattery: { batt in
                    collector.append(batt.percentage)
                    if collector.snapshot().count == expected.count {
                        allDelivered.fulfill()
                    }
                },
                onFeatureStatus: nil
            )

            let q = DispatchQueue(label: "test.freering.ble.burst")
            q.async {
                for pct in expected {
                    session.transport.onPacketReceived?(Data([0x0d, 0x02, UInt8(pct), 0x00]))
                }
            }

            await fulfillment(of: [allDelivered], timeout: 3.0)
            XCTAssertEqual(collector.snapshot(), expected)
        }
    }

    @MainActor
    func testOvernightSleepSpansBefore4AMAndUpgradesLegacySummarySchema() async throws {
        let tempDB = FileManager.default.temporaryDirectory.appendingPathComponent("freering_overnight_\(UUID().uuidString).sqlite")
        defer { try? FileManager.default.removeItem(at: tempDB) }

        let store = try RingStore(databaseURL: tempDB)
        let cal = Calendar.current
        let midnight = try XCTUnwrap(RingTimeResolver.date(fromDayKey: "2026-12-07", calendar: cal))
        let sleepStart = midnight.addingTimeInterval(-30 * 60) // Dec 6 23:30 (pre-midnight)
        let sleepEnd = midnight.addingTimeInterval(7.5 * 3600) // Dec 7 07:30

        var items: [(rawBytes: Data, ringTimeMs: Int64, record: DecodedRingRecord)] = []
        var offsetMin = 0
        var t = sleepStart
        while t <= sleepEnd {
            let tsMs = Int64((t.timeIntervalSince1970 * 1000.0).rounded())
            let ringMs = Int64(offsetMin) * 60_000 + 1_000_000
            let acm = SleepAcmPeriodSample(
                timestampMs: tsMs, fingerAngleMean: 0.1, fingerAngleMax: 0.2,
                fingerAngleIqr: 0.05, madTrimmedMean: 0.006, madMax: 0.01, madIqr: 0.002
            )
            let acmRaw = Data([0xfd, 0x00, 0x72, 0x14]) + withUnsafeBytes(of: UInt64(ringMs).littleEndian) { Data($0) } + Data(repeating: 0x01, count: 12)
            items.append((acmRaw, ringMs, .sleepAcmPeriod(acm)))

            let tempRaw = Data([0xfd, 0x00, 0x75, 0x0a]) + withUnsafeBytes(of: UInt64(ringMs + 500).littleEndian) { Data($0) } + Data([0x9a, 0x0d])
            items.append((tempRaw, ringMs + 500, .sleepTemp(timestampMs: tsMs, tempCelsius: 34.82)))

            offsetMin += 10
            t = sleepStart.addingTimeInterval(Double(offsetMin) * 60.0)
        }

        let touched = try await store.db.insertEvents(ringId: "ring-test-4am", items: items)
        XCTAssertTrue(touched.contains("2026-12-06"))
        XCTAssertTrue(touched.contains("2026-12-07"))

        // Simulate legacy v1 summary chopped at 04:00 AM
        var legacy = DailyMetricsSummary(dayKey: "2026-12-07")
        legacy.bedtimeStartMs = Int64(midnight.addingTimeInterval(4 * 3600).timeIntervalSince1970 * 1000)
        legacy.bedtimeEndMs = Int64(sleepEnd.timeIntervalSince1970 * 1000)
        try await store.db.saveDailySummary(legacy, ringId: "ring-test-4am")

        await store.loadDay("2026-12-07")
        let upgraded = try XCTUnwrap(store.selectedDaySummary)
        XCTAssertEqual(upgraded.schemaVersion, DailyMetricsSummary.currentSchemaVersion)
        let detectedStart = try XCTUnwrap(upgraded.bedtimeStartMs)
        let detectedEnd = try XCTUnwrap(upgraded.bedtimeEndMs)
        // Must include the pre-04:00 AM sleep onset (~23:30 Dec 6), NOT start at 04:00 AM Dec 7!
        XCTAssertLessThanOrEqual(detectedStart, Int64(midnight.timeIntervalSince1970 * 1000))
        XCTAssertGreaterThanOrEqual(detectedEnd - detectedStart, 7 * 3600 * 1000)
        XCTAssertFalse(store.selectedDaySleepRows.isEmpty)
    }
}
