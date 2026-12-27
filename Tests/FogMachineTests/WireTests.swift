import Foundation
import Testing

@testable import FogMachine

struct GroupCodeTests {
    @Test func roundTripsThroughText() {
        for _ in 0..<200 {
            let code = GroupCode()
            #expect(GroupCode(code.text) == code)
        }
    }

    @Test func toleratesHowPeopleType() throws {
        let code = GroupCode()
        let sloppy = code.text.lowercased()
            .replacingOccurrences(of: "-", with: " ")
            .replacingOccurrences(of: "0", with: "o")
            .replacingOccurrences(of: "1", with: "l")
        #expect(GroupCode("  \(sloppy)\n") == code)
    }

    @Test(arguments: [
        "", "hello", "00000", String(repeating: "Z", count: 27), String(repeating: "!", count: 27),
    ])
    func rejectsInvalidText(_ text: String) {
        #expect(GroupCode(text) == nil)
    }

    @Test func detectsMostTypos() throws {
        let code = GroupCode()
        var accepted = 0
        var tried = 0
        for index in code.text.indices where code.text[index] != "-" {
            for replacement in "0123456789ABCDEFGHJKMNPQRSTVWXYZ" where replacement != code.text[index] {
                var text = code.text
                text.replaceSubrange(index...index, with: String(replacement))
                tried += 1
                if GroupCode(text) != nil { accepted += 1 }
            }
        }
        #expect(Double(accepted) / Double(tried) < 0.05)
    }

    @Test func isNotPrintedByAccident() {
        let code = GroupCode()
        #expect(!"\(code)".contains(code.text))
        #expect(!String(reflecting: code).contains(code.text))
        #expect(code.connectionKey.count == 32)
        #expect(code.advertisedTag != GroupCode().advertisedTag)
    }
}

struct FrameTests {
    @Test func reassemblesMessagesFromArbitraryChunks() throws {
        let messages = [Data(), Data("a".utf8), Data(repeating: 7, count: 5000), Data("end".utf8)]
        let stream = try messages.map { try FrameEncoder.encode($0, maximumFrameSize: 5000) }.reduce(
            Data(),
            +
        )
        for chunkSize in [1, 3, 4, 5, 1000, stream.count] {
            var decoder = FrameDecoder(maximumFrameSize: 5000)
            var received: [Data] = []
            for start in stride(from: 0, to: stream.count, by: chunkSize) {
                decoder.append(stream[start..<min(start + chunkSize, stream.count)])
                while let message = try decoder.next() { received.append(message) }
            }
            #expect(received == messages, "chunks of \(chunkSize)")
        }
    }

    @Test func refusesOversizedMessages() {
        #expect(throws: TransportError.messageTooLarge(bytes: 11, limit: 10)) {
            try FrameEncoder.encode(Data(count: 11), maximumFrameSize: 10)
        }
        var decoder = FrameDecoder(maximumFrameSize: 10)
        // The length alone is enough. It must not wait for, or allocate, four gigabytes.
        decoder.append(Data([255, 255, 255, 255]))
        #expect(throws: TransportError.self) { try decoder.next() }
    }
}

struct WireCoderTests {
    @Test func encodesPlainValues() throws {
        #expect(try WireCoder.decode(Int.self, from: WireCoder.encode(42)) == 42)
        #expect(try WireCoder.decode([String].self, from: WireCoder.encode(["a"])) == ["a"])
    }

    @Test func storesDataCompactly() throws {
        let payload = Data(repeating: 1, count: 100_000)
        let message = Message.work(job: JobID(), piece: 1, payload: payload)
        #expect(try WireCoder.encode(message).count < payload.count + 500)
    }
}

struct AddressTests {
    typealias Address = NetworkTransport.Address

    @Test func parsesAddresses() {
        #expect(Address("192.168.1.5:7000") == Address(host: "192.168.1.5", port: 7000))
        #expect(Address("mac.local:1") == Address(host: "mac.local", port: 1))
        #expect(Address("[fe80::1]:7000") == Address(host: "fe80::1", port: 7000))
    }

    @Test(arguments: ["", "host", "host:", ":80", "host:0", "host:99999", "host:abc", "fe80::1:80"])
    func rejectsInvalidAddresses(_ text: String) {
        #expect(Address(text) == nil)
    }
}
