import Darwin
import Foundation
import GlintCore
import Testing

@Suite struct ListerAndSizerTests {
    @Test func bulkListingMatchesFileManager() throws {
        let fx = try Fixture()
        try fx.file("a.txt", bytes: 4096)
        try fx.file("sub/b.bin", bytes: 10_000)
        try fx.dir("empty")
        try fx.symlink("link", to: "a.txt")
        try fx.file("한글 이름.txt", bytes: 10)

        let handle = try DirHandle.open(path: fx.root.path(percentEncoded: false)).get()
        let entries = try DirectoryLister.list(handle).get()
        let byName = Dictionary(uniqueKeysWithValues: entries.map { ($0.name, $0) })
        #expect(Set(byName.keys) == ["a.txt", "sub", "empty", "link", "한글 이름.txt"])
        #expect(byName["a.txt"]?.kind == .file)
        #expect(byName["sub"]?.kind == .directory)
        #expect(byName["link"]?.kind == .symlink)
        #expect(byName["a.txt"]?.allocatedBytes == 4096)
        #expect(byName["a.txt"]?.logicalBytes == 4096)
        #expect(byName["한글 이름.txt"]?.logicalBytes == 10)
        #expect(byName["a.txt"]?.linkCount == 1)
        #expect(byName["a.txt"]?.ownerUID == getuid())
        #expect(byName["a.txt"]?.error == 0)
        // inode agrees with lstat
        let st = try handle.lstat("a.txt").get()
        #expect(byName["a.txt"]?.inode == st.st_ino)
        #expect(byName["a.txt"]?.atimeNanoseconds == Int64(st.st_atimespec.tv_sec) * 1_000_000_000 + Int64(st.st_atimespec.tv_nsec))
        #expect(byName["a.txt"]?.mtimeNanoseconds == Int64(st.st_mtimespec.tv_sec) * 1_000_000_000 + Int64(st.st_mtimespec.tv_nsec))
    }

    @Test func sizerCountsHardLinksOnceAndSkipsSymlinkTargets() throws {
        let fx = try Fixture()
        try fx.file("tree/one.bin", bytes: 8192)
        try fx.file("tree/deep/two.bin", bytes: 8192)
        try fx.hardlink("tree/deep/two-again.bin", to: "tree/deep/two.bin")
        try fx.file("outside.bin", bytes: 1_000_000)
        try fx.symlink("tree/escape", to: "../outside.bin")
        try fx.symlink("tree/escape-dir", to: "..")

        let parent = try DirHandle.open(path: fx.root.path(percentEncoded: false)).get()
        let size = try TreeSizer.size(child: "tree", of: parent).get()
        #expect(size.allocatedBytes == 8192 * 2)          // two-again shares two's blocks; symlinks ~0
        #expect(size.fileCount == 5)                      // one, two, two-again, escape, escape-dir
        #expect(size.directoryCount == 2)                 // tree, deep
        #expect(size.issues.total == 0)
        #expect(size.truncated == false)
        #expect(size.newestModification != nil)

        // `du -sk` agrees on the byte count (hard link counted once).
        let du = Process()
        du.executableURL = URL(filePath: "/usr/bin/du")
        du.arguments = ["-sk", fx.root.appending(path: "tree").path(percentEncoded: false)]
        let pipe = Pipe()
        du.standardOutput = pipe
        try du.run()
        du.waitUntilExit()
        let out = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        let kb = Int64(out.split(separator: "\t").first.flatMap { Int($0) } ?? -1)
        #expect(kb * 1024 == size.allocatedBytes)
    }

    @Test func sizerReportsUnreadableDirectories() throws {
        let fx = try Fixture()
        try fx.file("tree/ok.bin", bytes: 4096)
        let locked = try fx.dir("tree/locked")
        try fx.file("tree/locked/hidden.bin", bytes: 4096)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked.path(percentEncoded: false))
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path(percentEncoded: false)) }

        let parent = try DirHandle.open(path: fx.root.path(percentEncoded: false)).get()
        let size = try TreeSizer.size(child: "tree", of: parent).get()
        #expect(size.allocatedBytes == 4096)
        #expect(size.issues.permissionDenied == 1)
        #expect(size.issues.samplePaths == ["tree/locked"])
    }

    @Test func openComponentsRefusesSymlinkedComponent() throws {
        let fx = try Fixture()
        try fx.dir("real/inner")
        try fx.symlink("alias", to: "real")
        let path = fx.root.appending(path: "alias/inner").path(percentEncoded: false)
        switch Posix.openComponents(path) {
        case .redirected(let component, _, let target):
            #expect(component == "alias")
            #expect(target == "real")
        case .opened: Issue.record("symlinked component was followed")
        case .failed(let e, _): Issue.record("unexpected failure \(e)")
        }
        switch Posix.openComponents(fx.root.appending(path: "real/inner").path(percentEncoded: false)) {
        case .opened(_, let canonical): #expect(canonical == fx.canonicalRoot + "/real/inner")
        default: Issue.record("real path did not open")
        }
    }

    @Test func childOpenRefusesEscapes() throws {
        let fx = try Fixture()
        try fx.dir("a/b")
        try fx.symlink("a/up", to: "..")
        let a = try DirHandle.open(path: fx.root.appending(path: "a").path(percentEncoded: false)).get()
        #expect((try? a.openChild("b").get()) != nil)
        if case .success = a.openChild("up") { Issue.record("symlink child opened") }
        if case .success = a.openChild("../a") { Issue.record("dotdot path opened") }
        if case .success = a.openChild("up/a") { Issue.record("symlink in path opened") }
    }

    @Test func fingerprintChangeDetection() throws {
        let fx = try Fixture()
        let url = try fx.file("f.bin", bytes: 100)
        let parent = try DirHandle.open(path: fx.root.path(percentEncoded: false)).get()
        let fsid = Posix.fsid(try parent.statfs().get())
        let before = Fingerprint(stat: try parent.lstat("f.bin").get(), fsid: fsid)
        #expect(before.changedField(since: before) == nil)
        try Data(repeating: 0x42, count: 100_000).write(to: url)
        let after = Fingerprint(stat: try parent.lstat("f.bin").get(), fsid: fsid)
        #expect(after.changedField(since: before) != nil)
        #expect(after.isRegularFile && !after.isDirectory)
    }
}
