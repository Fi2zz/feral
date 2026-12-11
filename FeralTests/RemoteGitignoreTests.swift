import Foundation
import Testing

@testable import Feral

@Suite("远程 .gitignore 过滤")
struct RemoteGitignoreTests {
    @Test("目录、通配和反选")
    func matchesPatterns() {
        let rules = RemoteGitignore.parse("""
        .build/
        *.xcodeproj
        python/
        *.log
        !keep.log
        fastlane/screenshots/**/*.png
        """)

        #expect(RemoteGitignore.isIgnored(path: ".build/a.o", isDirectory: false, rules: rules))
        #expect(RemoteGitignore.isIgnored(path: "Feral.xcodeproj/project.pbxproj", isDirectory: false, rules: rules))
        #expect(RemoteGitignore.isIgnored(path: "python/notes.py", isDirectory: false, rules: rules))
        #expect(RemoteGitignore.isIgnored(path: "debug.log", isDirectory: false, rules: rules))
        #expect(!RemoteGitignore.isIgnored(path: "keep.log", isDirectory: false, rules: rules))
        #expect(RemoteGitignore.isIgnored(path: "fastlane/screenshots/a/b.png", isDirectory: false, rules: rules))
        #expect(!RemoteGitignore.isIgnored(path: "src/a.swift", isDirectory: false, rules: rules))
        #expect(!RemoteGitignore.isIgnored(path: "python", isDirectory: false, rules: rules))
        #expect(RemoteGitignore.isIgnored(path: "python", isDirectory: true, rules: rules))
    }
}
