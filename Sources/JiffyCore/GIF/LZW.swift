import Foundation

/// GIF 变长码 LZW 编码。
public enum LZW {
    /// 把颜色索引编码成 GIF 图像数据（不含最小码长字节和子块封装）。
    public static func encode(_ indices: UnsafeBufferPointer<UInt8>, minCodeSize: Int) -> [UInt8] {
        let clearCode = 1 << minCodeSize
        let eoiCode = clearCode + 1
        var codeSize = minCodeSize + 1
        var nextCode = eoiCode + 1

        // 字典：key = prefix << 8 | byte（< 2^20）；用「代号」标记有效项，重置时不用清空数组
        let tableSize = 1 << 20
        var codes = [UInt16](repeating: 0, count: tableSize)
        var stamps = [UInt16](repeating: 0, count: tableSize)
        var generation: UInt16 = 1

        var out: [UInt8] = []
        out.reserveCapacity(indices.count / 2 + 16)
        var bitBuffer: UInt32 = 0
        var bitCount = 0

        @inline(__always) func emit(_ code: Int) {
            bitBuffer |= UInt32(code) << UInt32(bitCount)
            bitCount += codeSize
            while bitCount >= 8 {
                out.append(UInt8(truncatingIfNeeded: bitBuffer))
                bitBuffer >>= 8
                bitCount -= 8
            }
        }

        emit(clearCode)
        guard !indices.isEmpty else {
            emit(eoiCode)
            if bitCount > 0 { out.append(UInt8(truncatingIfNeeded: bitBuffer)) }
            return out
        }

        let mask = UInt8((1 << minCodeSize) - 1)
        var prefix = Int(indices[0] & mask)
        for i in 1..<indices.count {
            let k = Int(indices[i] & mask)
            let key = (prefix << 8) | k
            if stamps[key] == generation {
                prefix = Int(codes[key])
                continue
            }
            emit(prefix)
            if nextCode < 4096 {
                codes[key] = UInt16(nextCode)
                stamps[key] = generation
                nextCode += 1
                if nextCode > (1 << codeSize) && codeSize < 12 { codeSize += 1 }
            } else {
                emit(clearCode)
                codeSize = minCodeSize + 1
                nextCode = eoiCode + 1
                generation &+= 1
                if generation == 0 {
                    stamps = [UInt16](repeating: 0, count: tableSize)
                    generation = 1
                }
            }
            prefix = k
        }
        emit(prefix)
        emit(eoiCode)
        if bitCount > 0 { out.append(UInt8(truncatingIfNeeded: bitBuffer)) }
        return out
    }

    public static func encode(_ indices: [UInt8], minCodeSize: Int) -> [UInt8] {
        indices.withUnsafeBufferPointer { encode($0, minCodeSize: minCodeSize) }
    }
}
