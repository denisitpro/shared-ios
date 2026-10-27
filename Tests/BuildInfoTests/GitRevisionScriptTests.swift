#if os(macOS)
import Foundation
import Testing

/// Runs `scripts/generate-git-revision.sh` against a throwaway git repo (#42).
struct GitRevisionScriptTests {
    private static let scriptPath = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("scripts/generate-git-revision.sh").path

    private static let hermeticEnv: [String: String] = {
        var env = ProcessInfo.processInfo.environment
        env["GIT_CONFIG_GLOBAL"] = "/dev/null"
        env["GIT_CONFIG_NOSYSTEM"] = "1"
        return env
    }()

    @discardableResult
    private static func run(_ exe: String, _ args: [String], in dir: URL) throws -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = args
        p.currentDirectoryURL = dir
        p.environment = hermeticEnv
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        try p.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
    }

    private static func git(_ args: [String], in dir: URL) throws {
        try run("/usr/bin/git", ["-c", "user.name=Test", "-c", "user.email=test@example.com",
                                 "-c", "commit.gpgsign=false", "-c", "core.hooksPath=/dev/null"] + args, in: dir)
    }

    /// Makes a repo with three committed files, applies `change`, runs the script and returns the symbol value.
    private func revision(change: (URL) throws -> Void) throws -> String {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("gitrev-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: root) }
        let repo = root.appendingPathComponent("repo")
        try fm.createDirectory(at: repo.appendingPathComponent("App"), withIntermediateDirectories: true)
        for name in ["Localizable.xcstrings", "InfoPlist.xcstrings", "main.swift"] {
            try "original".write(to: repo.appendingPathComponent("App/\(name)"), atomically: true, encoding: .utf8)
        }
        try Self.git(["init", "-q"], in: repo)
        try Self.git(["add", "."], in: repo)
        try Self.git(["commit", "-q", "-m", "init"], in: repo)
        try change(repo)

        let out = root.appendingPathComponent("Version.swift")
        try Self.run("/bin/sh", [Self.scriptPath, out.path, "testRevision", repo.path], in: root)
        let text = try String(contentsOf: out, encoding: .utf8)
        let line = try #require(text.split(separator: "\n").first { $0.hasPrefix("public let testRevision") })
        let value = try #require(line.split(separator: "\"").dropFirst().first)
        return String(value)
    }

    @Test func cleanTreeIsNotDirty() throws {
        let value = try revision { _ in }
        #expect(!value.hasSuffix("-dirty"))
        #expect(!value.isEmpty && value != "dev")
    }

    @Test func rewrittenStringCatalogsAreNotDirty() throws {
        let value = try revision { repo in
            for name in ["Localizable.xcstrings", "InfoPlist.xcstrings"] {
                try "rewritten by Xcode".write(to: repo.appendingPathComponent("App/\(name)"), atomically: true, encoding: .utf8)
            }
        }
        #expect(!value.hasSuffix("-dirty"))
    }

    @Test func modifiedSourceIsDirty() throws {
        let value = try revision { repo in
            try "changed".write(to: repo.appendingPathComponent("App/main.swift"), atomically: true, encoding: .utf8)
        }
        #expect(value.hasSuffix("-dirty"))
    }

    @Test func untrackedSourceIsDirty() throws {
        let value = try revision { repo in
            try "new".write(to: repo.appendingPathComponent("App/New.swift"), atomically: true, encoding: .utf8)
        }
        #expect(value.hasSuffix("-dirty"))
    }
}
#endif
