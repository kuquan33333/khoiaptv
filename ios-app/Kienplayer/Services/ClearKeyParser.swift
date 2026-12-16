//
//  ClearKeyParser.swift
//  Kienplayer (iOS 1.0.24)
//
//  Dựng lại từ:
//    - Tên lớp: Kienplayer.P33_…15Aes128CtrCipher (cryptor / counter / keystream / keystreamOffset)
//    - Chữ ký: parseKeys(drm: DrmInfo) throws -> [String: Data]
//               decodeHex16(_:allowUuidDashes:) / decodeBase64Url16(_:) / toHex(Data)
//    - Bảng ký tự base64url trong __cstring:
//      "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_"
//
//  DrmInfo { type: String, licenseKey: String }
//  licenseKey dạng:  "kid1:key1,kid2:key2"  hoặc  "kid:key"  (hex hoặc base64url)
//

import Foundation
import CommonCrypto

public enum DrmConfigurationError: LocalizedError {
    case unsupportedType
    case invalidKey(String)

    public var errorDescription: String? {
        switch self {
        case .unsupportedType:
            return "Cấu hình DRM/ClearKey thiếu, không hợp lệ hoặc chưa được hỗ trợ"
        case .invalidKey(let raw):
            return "Khoá ClearKey không hợp lệ: \(raw)"
        }
    }
}

public struct ClearKeyParser {

    public init() {}

    private static let base64UrlAlphabet =
        Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_")

    /// Trả về [kidHex : key16bytes]
    public func parseKeys(drm: DrmInfo) throws -> [String: Data] {
        guard !drm.licenseKey.isEmpty else { throw DrmConfigurationError.unsupportedType }

        var result: [String: Data] = [:]
        let pairs = drm.licenseKey.split(separator: ",")

        for pair in pairs {
            let pieces = pair.split(separator: ":", omittingEmptySubsequences: false)
            if pieces.count == 2 {
                let rawKid = String(pieces[0]).trimmingCharacters(in: CharacterSet(charactersIn: "{}"))
                let kid = try decodeHex16(rawKid, allowUuidDashes: true)
                let key = try decodeHex16(String(pieces[1]), allowUuidDashes: false)
                result[toHex(kid)] = key
            } else if pieces.count == 1 {
                // Chỉ có key, không có kid → dùng khoá đơn
                let key = try decodeHex16(String(pieces[0]), allowUuidDashes: false)
                result[""] = key
            } else {
                throw DrmConfigurationError.invalidKey(String(pair))
            }
        }
        guard !result.isEmpty else { throw DrmConfigurationError.unsupportedType }
        return result
    }

    public func decodeHex16(_ text: String, allowUuidDashes: Bool) throws -> Data {
        var hex = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if hex.lowercased().hasPrefix("0x") { hex.removeFirst(2) }
        if hex.count == 22 || hex.count == 24, let decoded = try? decodeBase64Url16(hex) {
            return decoded
        }
        if allowUuidDashes { hex = hex.replacingOccurrences(of: "-", with: "") }
        hex = hex.lowercased()
        guard hex.count == 32 else { throw DrmConfigurationError.invalidKey(text) }

        var data = Data(capacity: 16)
        var index = hex.startIndex
        while index < hex.endIndex {
            let next = hex.index(index, offsetBy: 2)
            guard let byte = UInt8(hex[index..<next], radix: 16) else {
                throw DrmConfigurationError.invalidKey(text)
            }
            data.append(byte)
            index = next
        }
        return data
    }

    public func decodeBase64Url16(_ text: String) throws -> Data {
        var cleaned = text.replacingOccurrences(of: "=", with: "")
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
        while cleaned.count % 4 != 0 { cleaned.append("=") }
        cleaned = cleaned.replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        guard let data = Data(base64Encoded: cleaned), data.count == 16 else {
            throw DrmConfigurationError.invalidKey(text)
        }
        return data
    }

    public func toHex(_ data: Data) -> String {
        data.map { String(format: "%02x", $0) }.joined()
    }
}

// MARK: - AES-128-CTR

/// iOS không có CTR sẵn trong CryptoKit → app gốc dùng CommonCrypto (CCCrypt) ở chế độ ECB
/// để sinh keystream rồi XOR, tương đương CTR.
public final class Aes128CtrCipher {

    private let key: Data
    private var counter: [UInt8]
    private var keystream: [UInt8] = []
    private var keystreamOffset: Int = 0

    public init(key: Data, iv: Data) {
        self.key = key
        var initial = Array(iv.prefix(16))
        while initial.count < 16 { initial.append(0) }
        self.counter = initial
    }

    public func xor(_ input: Data) -> Data {
        var output = Data(capacity: input.count)
        for byte in input {
            if keystreamOffset >= keystream.count {
                keystream = Self.encryptBlock(Array(counter), key: key)
                keystreamOffset = 0
                incrementCounter()
            }
            output.append(byte ^ keystream[keystreamOffset])
            keystreamOffset += 1
        }
        return output
    }

    private func incrementCounter() {
        for i in stride(from: counter.count - 1, through: 0, by: -1) {
            if counter[i] == 0xFF {
                counter[i] = 0x00
            } else {
                counter[i] &+= 1
                break
            }
        }
    }

    private static func encryptBlock(_ block: [UInt8], key: Data) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: kCCBlockSizeAES128 + 16)
        var moved = 0
        let status = key.withUnsafeBytes { keyPtr in
            block.withUnsafeBytes { blockPtr in
                CCCrypt(CCOperation(kCCEncrypt),
                        CCAlgorithm(kCCAlgorithmAES),
                        CCOptions(kCCOptionECBMode),
                        keyPtr.baseAddress, key.count,
                        nil,
                        blockPtr.baseAddress, block.count,
                        &out, out.count, &moved)
            }
        }
        guard status == kCCSuccess else { return [UInt8](repeating: 0, count: 16) }
        return Array(out.prefix(16))
    }
}
