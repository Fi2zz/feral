import Foundation
import Testing

@testable import Feral

@Suite("预览临时文件")
struct PreviewTempStoreTests {
    @Test("写入后 cleanup 删掉 session 目录")
    func writeAndCleanup() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("feral-preview-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }

        let store = PreviewTempStore(root: root)
        let url = try store.write(Data("hello".utf8), name: "a.txt")
        #expect(FileManager.default.fileExists(atPath: url.path))
        #expect(url.path.hasPrefix(root.path + "/"))

        store.cleanup()
        #expect(!FileManager.default.fileExists(atPath: url.path))
        #expect(store.session == nil)
    }

    @Test("文件名不能跳出 session 目录")
    func safeName() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("feral-preview-safe-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }

        let store = PreviewTempStore(root: root)
        let url = try store.write(Data([0]), name: "../evil.bin")
        #expect(url.lastPathComponent == "evil.bin")
        #expect(url.path.hasPrefix(root.path + "/"))
    }

    @Test("启动清理只删已知临时前缀")
    func cleanupAtLaunch() throws {
        let temp = FileManager.default.temporaryDirectory
            .appendingPathComponent("feral-preview-launch-\(UUID().uuidString)")
        let root = temp.appendingPathComponent("FeralPreview")
        defer { try? FileManager.default.removeItem(at: temp) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        let oldFileDir = temp.appendingPathComponent("feral-file-old")
        let oldFilesDir = temp.appendingPathComponent("feral-files-old")
        let keep = temp.appendingPathComponent("unrelated")
        for dir in [oldFileDir, oldFilesDir, keep] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }

        PreviewTempStore.cleanupAtLaunch(root: root, tempRoot: temp)

        #expect(!FileManager.default.fileExists(atPath: root.path))
        #expect(!FileManager.default.fileExists(atPath: oldFileDir.path))
        #expect(!FileManager.default.fileExists(atPath: oldFilesDir.path))
        #expect(FileManager.default.fileExists(atPath: keep.path))
    }
}
