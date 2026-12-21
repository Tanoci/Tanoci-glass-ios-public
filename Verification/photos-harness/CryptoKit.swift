import Foundation
// Test-only deterministic digest adapter. Not SHA-256; cryptography is not
// verified by this harness. Production imports Apple's real CryptoKit.
public struct SHA256 {
    private var state:UInt64=5381
    public init(){}
    public mutating func update(data:Data){for byte in data{state=(state &* 33) &+ UInt64(byte)}}
    public mutating func finalize()->[UInt8]{Array(repeating:0,count:24)+(0..<8).reversed().map {UInt8(truncatingIfNeeded:state >> ($0*8))}}
}
