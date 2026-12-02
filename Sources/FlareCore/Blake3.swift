import Foundation

/// 纯 Swift BLAKE3（默认 32 字节输出，hash 模式）。
/// 直传哈希算法复刻 wrangler：`blake3(base64(file) + ext).hex().slice(0, 32)`（Phase 0 §5.2）。
/// sha256 会过 check-missing/upload 但部署后线上 500，所以必须真 BLAKE3。
/// 实现对齐官方参考（Rust reference）：chunk 1024B / block 64B / CV 栈 merkle 合并 / ROOT flag。
/// 一次性哈希：直接在输入缓冲上按 block 读 LE 字，压缩函数全在寄存器局部变量上跑，零堆分配。
public enum Blake3 {
    private typealias CV = SIMD8<UInt32>
    private typealias Block = SIMD16<UInt32>

    private static let iv = CV(
        0x6A09E667, 0xBB67AE85, 0x3C6EF372, 0xA54FF53A,
        0x510E527F, 0x9B05688C, 0x1F83D9AB, 0x5BE0CD19
    )

    private static let chunkStart: UInt32 = 1 << 0
    private static let chunkEnd: UInt32 = 1 << 1
    private static let parent: UInt32 = 1 << 2
    private static let root: UInt32 = 1 << 3

    private static let blockLen = 64
    private static let chunkLen = 1024

    /// 输入任意字节流，输出 32 字节摘要。
    public static func hash(_ input: [UInt8]) -> [UInt8] {
        let words = input.withUnsafeBytes { rootWords($0) }
        var out = [UInt8](repeating: 0, count: 32)
        for i in 0..<8 {
            let w = words[i]
            out[i * 4] = UInt8(truncatingIfNeeded: w)
            out[i * 4 + 1] = UInt8(truncatingIfNeeded: w >> 8)
            out[i * 4 + 2] = UInt8(truncatingIfNeeded: w >> 16)
            out[i * 4 + 3] = UInt8(truncatingIfNeeded: w >> 24)
        }
        return out
    }

    /// 便捷入口：字节 → 32 hex 字符（wrangler slice(0,32) 语义）。
    public static func hexDigest32(_ input: [UInt8]) -> String {
        input.withUnsafeBytes { hexDigest32($0) }
    }

    /// 同上，直接读连续内存（避免为拼接输入再复制一份数组）。
    public static func hexDigest32(_ input: UnsafeRawBufferPointer) -> String {
        let words = rootWords(input)
        let digits: StaticString = "0123456789abcdef"
        return String(unsafeUninitializedCapacity: 32) { out in
            digits.withUTF8Buffer { hex in
                // 前 16 字节 = 前 4 个 LE 字
                for i in 0..<4 {
                    let w = words[i]
                    for j in 0..<4 {
                        let byte = Int(truncatingIfNeeded: w >> (UInt32(j) * 8)) & 0xFF
                        out[i * 8 + j * 2] = hex[byte >> 4]
                        out[i * 8 + j * 2 + 1] = hex[byte & 0xF]
                    }
                }
            }
            return 32
        }
    }

    // MARK: - 压缩函数

    @inline(__always)
    private static func g(
        _ a: inout UInt32, _ b: inout UInt32, _ c: inout UInt32, _ d: inout UInt32, _ mx: UInt32, _ my: UInt32
    ) {
        a = a &+ b &+ mx
        d = (d ^ a).rotr(16)
        c = c &+ d
        b = (b ^ c).rotr(12)
        a = a &+ b &+ my
        d = (d ^ a).rotr(8)
        c = c &+ d
        b = (b ^ c).rotr(7)
    }

    /// 压缩 p 处 64 字节 LE 消息块，返回压缩后状态前 8 words（chaining value / 32 字节根输出）。
    /// 消息字留在内存按预展开置换表取址：寄存器只放 16 个状态字，避免 32 个活跃变量溢出。
    @inline(__always)
    private static func compress(
        _ cv: CV, _ p: UnsafeRawPointer, _ counter: UInt64, _ blockLen: UInt32, _ flags: UInt32
    ) -> CV {
        var s0 = cv[0], s1 = cv[1], s2 = cv[2], s3 = cv[3]
        var s4 = cv[4], s5 = cv[5], s6 = cv[6], s7 = cv[7]
        var s8: UInt32 = 0x6A09E667, s9: UInt32 = 0xBB67AE85, s10: UInt32 = 0x3C6EF372, s11: UInt32 = 0xA54FF53A
        var s12 = UInt32(truncatingIfNeeded: counter), s13 = UInt32(truncatingIfNeeded: counter >> 32)
        var s14 = blockLen, s15 = flags
        @inline(__always) func m(_ i: Int) -> UInt32 {
            UInt32(littleEndian: p.loadUnaligned(fromByteOffset: i &* 4, as: UInt32.self))
        }
        // 7 轮 = 参考实现 MSG_PERMUTATION 逐轮复合后的下标，直接展开（局部函数捕获可变状态会引入运行时独占检查）
        // round 0
        g(&s0, &s4, &s8, &s12, m(0), m(1))
        g(&s1, &s5, &s9, &s13, m(2), m(3))
        g(&s2, &s6, &s10, &s14, m(4), m(5))
        g(&s3, &s7, &s11, &s15, m(6), m(7))
        g(&s0, &s5, &s10, &s15, m(8), m(9))
        g(&s1, &s6, &s11, &s12, m(10), m(11))
        g(&s2, &s7, &s8, &s13, m(12), m(13))
        g(&s3, &s4, &s9, &s14, m(14), m(15))
        // round 1
        g(&s0, &s4, &s8, &s12, m(2), m(6))
        g(&s1, &s5, &s9, &s13, m(3), m(10))
        g(&s2, &s6, &s10, &s14, m(7), m(0))
        g(&s3, &s7, &s11, &s15, m(4), m(13))
        g(&s0, &s5, &s10, &s15, m(1), m(11))
        g(&s1, &s6, &s11, &s12, m(12), m(5))
        g(&s2, &s7, &s8, &s13, m(9), m(14))
        g(&s3, &s4, &s9, &s14, m(15), m(8))
        // round 2
        g(&s0, &s4, &s8, &s12, m(3), m(4))
        g(&s1, &s5, &s9, &s13, m(10), m(12))
        g(&s2, &s6, &s10, &s14, m(13), m(2))
        g(&s3, &s7, &s11, &s15, m(7), m(14))
        g(&s0, &s5, &s10, &s15, m(6), m(5))
        g(&s1, &s6, &s11, &s12, m(9), m(0))
        g(&s2, &s7, &s8, &s13, m(11), m(15))
        g(&s3, &s4, &s9, &s14, m(8), m(1))
        // round 3
        g(&s0, &s4, &s8, &s12, m(10), m(7))
        g(&s1, &s5, &s9, &s13, m(12), m(9))
        g(&s2, &s6, &s10, &s14, m(14), m(3))
        g(&s3, &s7, &s11, &s15, m(13), m(15))
        g(&s0, &s5, &s10, &s15, m(4), m(0))
        g(&s1, &s6, &s11, &s12, m(11), m(2))
        g(&s2, &s7, &s8, &s13, m(5), m(8))
        g(&s3, &s4, &s9, &s14, m(1), m(6))
        // round 4
        g(&s0, &s4, &s8, &s12, m(12), m(13))
        g(&s1, &s5, &s9, &s13, m(9), m(11))
        g(&s2, &s6, &s10, &s14, m(15), m(10))
        g(&s3, &s7, &s11, &s15, m(14), m(8))
        g(&s0, &s5, &s10, &s15, m(7), m(2))
        g(&s1, &s6, &s11, &s12, m(5), m(3))
        g(&s2, &s7, &s8, &s13, m(0), m(1))
        g(&s3, &s4, &s9, &s14, m(6), m(4))
        // round 5
        g(&s0, &s4, &s8, &s12, m(9), m(14))
        g(&s1, &s5, &s9, &s13, m(11), m(5))
        g(&s2, &s6, &s10, &s14, m(8), m(12))
        g(&s3, &s7, &s11, &s15, m(15), m(1))
        g(&s0, &s5, &s10, &s15, m(13), m(3))
        g(&s1, &s6, &s11, &s12, m(0), m(10))
        g(&s2, &s7, &s8, &s13, m(2), m(6))
        g(&s3, &s4, &s9, &s14, m(4), m(7))
        // round 6
        g(&s0, &s4, &s8, &s12, m(11), m(15))
        g(&s1, &s5, &s9, &s13, m(5), m(0))
        g(&s2, &s6, &s10, &s14, m(1), m(9))
        g(&s3, &s7, &s11, &s15, m(8), m(6))
        g(&s0, &s5, &s10, &s15, m(14), m(10))
        g(&s1, &s6, &s11, &s12, m(2), m(12))
        g(&s2, &s7, &s8, &s13, m(3), m(4))
        g(&s3, &s4, &s9, &s14, m(7), m(13))
        return CV(s0 ^ s8, s1 ^ s9, s2 ^ s10, s3 ^ s11, s4 ^ s12, s5 ^ s13, s6 ^ s14, s7 ^ s15)
    }

    /// 内存中的块（字序列）→ LE 字节后压缩。
    @inline(__always)
    private static func compress(_ cv: CV, _ block: Block, _ counter: UInt64, _ blockLen: UInt32, _ flags: UInt32) -> CV {
        var le = block
        for i in 0..<16 { le[i] = le[i].littleEndian }
        return withUnsafeBytes(of: &le) { compress(cv, $0.baseAddress!, counter, blockLen, flags) }
    }

    @inline(__always)
    private static func parentCV(_ left: CV, _ right: CV) -> CV {
        compress(iv, Block(lowHalf: left, highHalf: right), 0, UInt32(blockLen), parent)
    }

    /// 末块（1...64 字节，空输入为 0）→ 补 0 的 16 个 LE u32。
    @inline(__always)
    private static func loadTail(_ base: UnsafeRawPointer, _ count: Int) -> Block {
        var m = Block()
        withUnsafeMutableBytes(of: &m) { dst in
            dst.baseAddress!.copyMemory(from: base, byteCount: count)
        }
        for i in 0..<16 { m[i] = UInt32(littleEndian: m[i]) }
        return m
    }

    // MARK: - 一次性树哈希（递归左满子树切分，大输入左右子树多核并行）

    /// 单 chunk 输入走根 chunk；否则根 = parent(左子树, 右子树) | ROOT。
    /// 左子树取不超过 n-1 字节的最大 2^k 个满 chunk（规范 §5.1.2 / 参考实现 left_len）。
    private static func rootWords(_ input: UnsafeRawBufferPointer) -> CV {
        let n = input.count
        let base = input.baseAddress ?? UnsafeRawPointer(bitPattern: 1)!
        if n <= chunkLen {
            return chunkOutput(base, n, counter: 0, extraFlags: root)
        }
        let (left, right) = childCVs(base, n, counter: 0)
        return compress(iv, Block(lowHalf: left, highHalf: right), 0, UInt32(blockLen), parent | root)
    }

    /// 非根子树 CV（n ≥ 1，起始 chunk 序号 counter）。
    private static func subtreeCV(_ p: UnsafeRawPointer, _ n: Int, counter: UInt64) -> CV {
        if n <= chunkLen {
            return chunkOutput(p, n, counter: counter, extraFlags: 0)
        }
        // 恰好 4 个满 chunk 的子树（左子树恒为 2^k 满 chunk）：4 lane 并行压缩后两层 parent。
        // 向量直接按主机字节序装载，仅小端主机（macOS 全部）走此路径。
        #if _endian(little)
        if n == 4 * chunkLen {
            let (c0, c1, c2, c3) = hash4Chunks(p, counter: counter)
            return parentCV(parentCV(c0, c1), parentCV(c2, c3))
        }
        #endif
        let (left, right) = childCVs(p, n, counter: counter)
        return parentCV(left, right)
    }

    // MARK: - 4 lane SIMD（每 lane 一个 chunk，NEON/SSE 128 位）

    private typealias V = SIMD4<UInt32>

    @inline(__always)
    private static func g4(_ a: inout V, _ b: inout V, _ c: inout V, _ d: inout V, _ mx: V, _ my: V) {
        a = a &+ b &+ mx
        // 16 位旋转 = lane 内交换两个 u16（NEON 单条 rev32.8h）
        d ^= a
        let h = unsafeBitCast(d, to: SIMD8<UInt16>.self)
        d = unsafeBitCast(SIMD8<UInt16>(h[1], h[0], h[3], h[2], h[5], h[4], h[7], h[6]), to: V.self)
        c = c &+ d
        b ^= c; b = (b &>> 12) | (b &<< 20)
        a = a &+ b &+ my
        d ^= a; d = (d &>> 8) | (d &<< 24)
        c = c &+ d
        b ^= c; b = (b &>> 7) | (b &<< 25)
    }

    /// p 起 4 个相邻满 chunk 的 CV。消息按 4x4 转置成「每 lane 一个 chunk」的字向量，存栈内存按置换表取址。
    private static func hash4Chunks(_ p: UnsafeRawPointer, counter: UInt64) -> (CV, CV, CV, CV) {
        var h0 = V(repeating: iv[0]), h1 = V(repeating: iv[1]), h2 = V(repeating: iv[2]), h3 = V(repeating: iv[3])
        var h4 = V(repeating: iv[4]), h5 = V(repeating: iv[5]), h6 = V(repeating: iv[6]), h7 = V(repeating: iv[7])
        let counters = SIMD4<UInt64>(counter, counter + 1, counter + 2, counter + 3)
        let ctrLo = V(truncatingIfNeeded: counters)
        let ctrHi = V(truncatingIfNeeded: counters &>> 32)
        var msg = (V(), V(), V(), V(), V(), V(), V(), V(), V(), V(), V(), V(), V(), V(), V(), V())
        withUnsafeMutableBytes(of: &msg) { raw in
            let m = raw.baseAddress!.assumingMemoryBound(to: V.self)
            for b in 0..<16 {
                let o = b * blockLen
                // 每 chunk 读 4 个 16B 向量，4x4 转置为 word-major
                for q in 0..<4 {
                    let off = o + q * 16
                    let a = p.loadUnaligned(fromByteOffset: off, as: V.self)
                    let bb = p.loadUnaligned(fromByteOffset: off + chunkLen, as: V.self)
                    let c = p.loadUnaligned(fromByteOffset: off + 2 * chunkLen, as: V.self)
                    let d = p.loadUnaligned(fromByteOffset: off + 3 * chunkLen, as: V.self)
                    m[q * 4] = V(a[0], bb[0], c[0], d[0])
                    m[q * 4 + 1] = V(a[1], bb[1], c[1], d[1])
                    m[q * 4 + 2] = V(a[2], bb[2], c[2], d[2])
                    m[q * 4 + 3] = V(a[3], bb[3], c[3], d[3])
                }
                var flags: UInt32 = 0
                if b == 0 { flags |= chunkStart }
                if b == 15 { flags |= chunkEnd }
                var s0 = h0, s1 = h1, s2 = h2, s3 = h3, s4 = h4, s5 = h5, s6 = h6, s7 = h7
                var s8 = V(repeating: iv[0]), s9 = V(repeating: iv[1]), s10 = V(repeating: iv[2]), s11 = V(repeating: iv[3])
                var s12 = ctrLo, s13 = ctrHi, s14 = V(repeating: UInt32(blockLen)), s15 = V(repeating: flags)
                // 轮函数直接展开：局部函数捕获可变状态会被插入运行时独占检查（swift_beginAccess）
                // round 0
                g4(&s0, &s4, &s8, &s12, m[0], m[1])
                g4(&s1, &s5, &s9, &s13, m[2], m[3])
                g4(&s2, &s6, &s10, &s14, m[4], m[5])
                g4(&s3, &s7, &s11, &s15, m[6], m[7])
                g4(&s0, &s5, &s10, &s15, m[8], m[9])
                g4(&s1, &s6, &s11, &s12, m[10], m[11])
                g4(&s2, &s7, &s8, &s13, m[12], m[13])
                g4(&s3, &s4, &s9, &s14, m[14], m[15])
                // round 1
                g4(&s0, &s4, &s8, &s12, m[2], m[6])
                g4(&s1, &s5, &s9, &s13, m[3], m[10])
                g4(&s2, &s6, &s10, &s14, m[7], m[0])
                g4(&s3, &s7, &s11, &s15, m[4], m[13])
                g4(&s0, &s5, &s10, &s15, m[1], m[11])
                g4(&s1, &s6, &s11, &s12, m[12], m[5])
                g4(&s2, &s7, &s8, &s13, m[9], m[14])
                g4(&s3, &s4, &s9, &s14, m[15], m[8])
                // round 2
                g4(&s0, &s4, &s8, &s12, m[3], m[4])
                g4(&s1, &s5, &s9, &s13, m[10], m[12])
                g4(&s2, &s6, &s10, &s14, m[13], m[2])
                g4(&s3, &s7, &s11, &s15, m[7], m[14])
                g4(&s0, &s5, &s10, &s15, m[6], m[5])
                g4(&s1, &s6, &s11, &s12, m[9], m[0])
                g4(&s2, &s7, &s8, &s13, m[11], m[15])
                g4(&s3, &s4, &s9, &s14, m[8], m[1])
                // round 3
                g4(&s0, &s4, &s8, &s12, m[10], m[7])
                g4(&s1, &s5, &s9, &s13, m[12], m[9])
                g4(&s2, &s6, &s10, &s14, m[14], m[3])
                g4(&s3, &s7, &s11, &s15, m[13], m[15])
                g4(&s0, &s5, &s10, &s15, m[4], m[0])
                g4(&s1, &s6, &s11, &s12, m[11], m[2])
                g4(&s2, &s7, &s8, &s13, m[5], m[8])
                g4(&s3, &s4, &s9, &s14, m[1], m[6])
                // round 4
                g4(&s0, &s4, &s8, &s12, m[12], m[13])
                g4(&s1, &s5, &s9, &s13, m[9], m[11])
                g4(&s2, &s6, &s10, &s14, m[15], m[10])
                g4(&s3, &s7, &s11, &s15, m[14], m[8])
                g4(&s0, &s5, &s10, &s15, m[7], m[2])
                g4(&s1, &s6, &s11, &s12, m[5], m[3])
                g4(&s2, &s7, &s8, &s13, m[0], m[1])
                g4(&s3, &s4, &s9, &s14, m[6], m[4])
                // round 5
                g4(&s0, &s4, &s8, &s12, m[9], m[14])
                g4(&s1, &s5, &s9, &s13, m[11], m[5])
                g4(&s2, &s6, &s10, &s14, m[8], m[12])
                g4(&s3, &s7, &s11, &s15, m[15], m[1])
                g4(&s0, &s5, &s10, &s15, m[13], m[3])
                g4(&s1, &s6, &s11, &s12, m[0], m[10])
                g4(&s2, &s7, &s8, &s13, m[2], m[6])
                g4(&s3, &s4, &s9, &s14, m[4], m[7])
                // round 6
                g4(&s0, &s4, &s8, &s12, m[11], m[15])
                g4(&s1, &s5, &s9, &s13, m[5], m[0])
                g4(&s2, &s6, &s10, &s14, m[1], m[9])
                g4(&s3, &s7, &s11, &s15, m[8], m[6])
                g4(&s0, &s5, &s10, &s15, m[14], m[10])
                g4(&s1, &s6, &s11, &s12, m[2], m[12])
                g4(&s2, &s7, &s8, &s13, m[3], m[4])
                g4(&s3, &s4, &s9, &s14, m[7], m[13])
                h0 = s0 ^ s8; h1 = s1 ^ s9; h2 = s2 ^ s10; h3 = s3 ^ s11
                h4 = s4 ^ s12; h5 = s5 ^ s13; h6 = s6 ^ s14; h7 = s7 ^ s15
            }
        }
        @inline(__always) func lane(_ i: Int) -> CV {
            CV(h0[i], h1[i], h2[i], h3[i], h4[i], h5[i], h6[i], h7[i])
        }
        return (lane(0), lane(1), lane(2), lane(3))
    }

    /// 子树足够大时左右并行：每侧 ≥ 256 KiB 才值得线程调度开销。
    private static let parallelThreshold = 512 * 1024

    private static func childCVs(_ p: UnsafeRawPointer, _ n: Int, counter: UInt64) -> (CV, CV) {
        let fullChunks = (n - 1) / chunkLen
        let leftChunks = 1 << (Int.bitWidth - 1 - fullChunks.leadingZeroBitCount)
        let leftLen = leftChunks * chunkLen
        let rightCounter = counter + UInt64(leftChunks)
        if n < parallelThreshold {
            return (
                subtreeCV(p, leftLen, counter: counter),
                subtreeCV(p + leftLen, n - leftLen, counter: rightCounter)
            )
        }
        var cvs = (CV(), CV())
        withUnsafeMutableBytes(of: &cvs) { raw in
            let out = SendablePointer(pointer: raw.baseAddress!.assumingMemoryBound(to: CV.self))
            let input = SendableRawPointer(p)
            DispatchQueue.concurrentPerform(iterations: 2) { side in
                out.pointer[side] = side == 0
                    ? subtreeCV(input.pointer, leftLen, counter: counter)
                    : subtreeCV(input.pointer + leftLen, n - leftLen, counter: rightCounter)
            }
        }
        return cvs
    }

    /// 单 chunk（0...1024 字节）的输出：除末块外依次压缩，末块（补 0）带 CHUNK_END 与 extraFlags。
    @inline(__always)
    private static func chunkOutput(_ p: UnsafeRawPointer, _ n: Int, counter: UInt64, extraFlags: UInt32) -> CV {
        let blocks = max(1, (n + blockLen - 1) / blockLen)
        var cv = iv
        for b in 0..<(blocks - 1) {
            cv = compress(cv, p + b * blockLen, counter, UInt32(blockLen), b == 0 ? chunkStart : 0)
        }
        let tailLen = n - (blocks - 1) * blockLen
        let flags = (blocks == 1 ? chunkStart : 0) | chunkEnd | extraFlags
        let tail = p + (blocks - 1) * blockLen
        if tailLen == blockLen {
            return compress(cv, tail, counter, UInt32(blockLen), flags)
        }
        return compress(cv, loadTail(tail, tailLen), counter, UInt32(tailLen), flags)
    }

    /// concurrentPerform 两侧只写各自下标 / 只读输入。
    private struct SendablePointer: @unchecked Sendable { let pointer: UnsafeMutablePointer<CV> }
    private struct SendableRawPointer: @unchecked Sendable {
        let pointer: UnsafeRawPointer
        init(_ pointer: UnsafeRawPointer) { self.pointer = pointer }
    }
}

private extension UInt32 {
    @inline(__always)
    func rotr(_ n: UInt32) -> UInt32 {
        (self >> n) | (self << (32 - n))
    }
}
