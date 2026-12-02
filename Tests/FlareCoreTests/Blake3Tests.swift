import Testing
import Foundation
@testable import FlareCore

/// BLAKE3 对拍：期望值来自官方 python 参考实现（pip blake3，BLAKE3-256）。
/// 关键覆盖：空/短输入、1024 chunk 边界两侧、跨多 chunk 的 merkle 树合并、
/// wrangler 直传哈希形态 base64(file)+ext（Phase 0 §5.2）。
struct Blake3Tests {
    @Test func referenceVectors() {
        let cases: [(String, String, String)] = [
            ("empty", "", "af1349b9f5f9a1a6a0404dea36dcc949"),
            ("abc", "abc", "6437b3ac38465133ffb63b75273a8db5"),
            // chunk 边界两侧：1023 在界内，1024 恰满一个 chunk
            ("boundary_1023", String(repeating: "a", count: 1023), "d1a12877ca3fa679de7e9a2af16d6749"),
            ("boundary_1024", String(repeating: "b", count: 1024), "28ef7bba16740e06d1deee19d98333c8"),
            // 恰两个 chunk：触发一次 chunk CV 入栈 + parent 根节点
            ("two_chunks_2048", String(repeating: "c", count: 2048), "d394e9a7c3ee679b20527dc4eb35fc48"),
            // 两满 chunk + 1 字节：左子树满、右单字节，验证栈合并方向
            ("three_chunks_2049", String(repeating: "d", count: 2049), "c682a54c5e53f2bca2097dd22b3e7a5f"),
        ]
        for (name, input, want) in cases {
            #expect(Blake3.hexDigest32(Array(input.utf8)) == want, "vector \(name) mismatch")
        }
    }

    @Test func multiChunkDeepTree() {
        // 8192B = 8 chunks，3 层 merkle 栈合并（根 = 4 组 parent 逐层归并）
        let data = (0..<8192).map { UInt8(($0 * 7 + 3) % 256) }
        #expect(Blake3.hexDigest32(data) == "f5ef5e2c6912ded4e8f695eaf80634af")
    }

    @Test func wranglerDirectUploadShape() {
        // hash = blake3(base64(file) + ext).hex().slice(0,32)；ext 不带点
        let b64 = Array(Data("<html>hi</html>".utf8).base64EncodedString().utf8)
        #expect(Blake3.hexDigest32(b64 + Array("html".utf8)) == "c7c80743d6c079822f72f66347942cee")
    }

    // MARK: - 官方实现对拍（python `blake3` 包，输入 = (i % 251) 字节序列，同官方 test_vectors 形态）

    private static func pattern(_ n: Int) -> [UInt8] { (0..<n).map { UInt8($0 % 251) } }

    /// 覆盖每条实现路径的边界：单 chunk 内 block 边界、根 chunk / 根 parent、4 满 chunk SIMD 叶子
    /// （4096 及其倍数）、非 2 的幂 chunk 数的左满子树切分、512 KiB 双侧并行阈值两侧、多 MiB 深树。
    @Test(arguments: [
        (0, "af1349b9f5f9a1a6a0404dea36dcc949"),
        (1, "2d3adedff11b61f14c886e35afa03673"),
        (63, "e9bc37a594daad83be9470df7f7b3798"),
        (64, "4eed7141ea4a5cd4b788606bd23f46e2"),
        (65, "de1e5fa0be70df6d2be8fffd0e99ceaa"),
        (1023, "10108970eeda3eb932baac1428c7a216"),
        (1024, "42214739f095a406f3fc83deb889744a"),
        (1025, "d00278ae47eb27b34faecf67b4fe263f"),
        (2047, "58830fbf51a4423c573b164471690570"),
        (2048, "e776b6028c7cd22a4d0ba182a8bf6220"),
        (2049, "5f4d72f40d7a5f82b15ca2b2e44b1de3"),
        (3072, "b98cb0ff3623be03326b373de6b90952"),
        (3073, "7124b49501012f81cc7f11ca069ec922"),
        (4095, "0cdbdde4d038f0509412a5d1c3b1fb76"),
        (4096, "015094013f57a5277b59d8475c050104"),
        (4097, "9b4052b38f1c5fc8b1f9ff7ac7b27cd2"),
        (5120, "9cadc15fed8b5d854562b26a9536d970"),
        (7168, "61da957ec2499a95d6b8023e2b0e604e"),
        (7169, "a003fc7a51754a9b3c7fae0367ab3d78"),
        (8192, "aae792484c8efe4f19e2ca7d371d8c46"),
        (8193, "bab6c09cb8ce8cf459261398d2e7aef3"),
        (12288, "2333a43f70b71752a5b3c0cbae3f68a0"),
        (15360, "dc62f909be1b86aeffb12594b22fd975"),
        (16384, "f875d6646de28985646f34ee13be9a57"),
        (16385, "1dabe216be2578830263b049de1639f3"),
        (31744, "62b6960e1a44bcc1eb1a611a8d6235b6"),
        (65536, "68d647e619a930e7b1082f74f334b0c6"),
        (65537, "7c99f9840a73dfcb6e5bfe4ff6d1558a"),
        (262144, "d57dc906e20d3fd326ffaa8553550048"),
        (524287, "f73390a9be0df966471208839aeb0402"),
        (524288, "b467afa334cd7dedd76e3a9a4b0e8a5e"),
        (524289, "7978ac1ee80f7f7c115d25551f9c54cb"),
        (1048577, "2f053cd7472cf0cd2f9adaf45c118025"),
        (3145745, "26003c63117013de5d02be76e5e32a2f"),
    ])
    func officialVectors(length: Int, want: String) {
        #expect(Blake3.hexDigest32(Self.pattern(length)) == want)
    }

    @Test func fullDigestBytes() {
        // hash() 返回完整 32 字节（hex 前缀接口只暴露前 16 字节）
        let hex = { (bytes: [UInt8]) in bytes.map { String(format: "%02x", $0) }.joined() }
        #expect(hex(Blake3.hash([])) == "af1349b9f5f9a1a6a0404dea36dcc9499bcb25c9adc112b7cc9a93cae41f3262")
        #expect(hex(Blake3.hash(Self.pattern(4097)))
            == "9b4052b38f1c5fc8b1f9ff7ac7b27cd242487b3d890d15c96a1c25b8aa0fb995")
    }

    @Test(arguments: [1, 3, 7, 15])
    func unalignedBufferMatchesArray(offset: Int) {
        // 指针入口直接按非对齐地址装载消息字（标量与 SIMD 路径），结果须与对齐副本一致
        let backing = Self.pattern(70_000 + offset)
        let slice = backing[offset...]
        let viaPointer = slice.withUnsafeBytes { Blake3.hexDigest32($0) }
        #expect(viaPointer == Blake3.hexDigest32(Array(slice)))
    }

    @Test func concurrentLargeHashesAreDeterministic() async {
        // ≥512 KiB 输入内部再并行切子树：多任务同时哈希不能互相干扰
        let input = Self.pattern(1_048_577)
        let digests = await withTaskGroup(of: String.self) { group in
            for _ in 0..<8 { group.addTask { Blake3.hexDigest32(input) } }
            return await group.reduce(into: Set<String>()) { $0.insert($1) }
        }
        #expect(digests == ["2f053cd7472cf0cd2f9adaf45c118025"])
    }
}
