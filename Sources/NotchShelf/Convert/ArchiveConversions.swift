import AppKit
import Compression

/// Archives through macOS's own bsdtar, zip, ditto and hdiutil: create zip, 7z, tar and disk
/// images; extract all of those plus RAR, ISO, XAR, CPIO and single compressed files.
enum ArchiveConversions {
    static let anything: Set<FileKind> = Set(FileKind.allCases)
    static let extractable: Set<FileKind> = [.archive, .compressedFile]

    /// Copies the files into one temporary folder, for tools that want a single parent.
    static func stage(_ files: [URL], name: String) throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("stage-\(UUID().uuidString)").appendingPathComponent(name)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for file in files { try FileManager.default.copyItem(at: file, to: Paths.uniqueURL(in: folder, name: file.lastPathComponent)) }
        return folder
    }

    static func archiveName(_ context: ConvertContext) -> String? {
        context.files.count == 1 ? nil : "Archive"
    }

    /// bsdtar arguments that add each file from its own folder.
    static func members(_ files: [URL]) -> [String] {
        files.flatMap { ["-C", $0.deletingLastPathComponent().path, $0.lastPathComponent] }
    }

    /// The folder an archive extracts into: its name without .tar.gz and the like.
    static func destination(for url: URL) -> URL {
        var base = url.deletingPathExtension()
        if base.pathExtension.lowercased() == "tar" { base = base.deletingPathExtension() }
        return Paths.uniqueURL(in: Paths.outputDirectory(near: url), name: base.lastPathComponent)
    }

    /// When an archive held one folder or file, return that instead of the wrapper.
    static func unwrap(_ folder: URL) -> URL {
        let contents = ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [])
            .filter { !$0.lastPathComponent.hasPrefix(".") && $0.lastPathComponent != "__MACOSX" }
        guard contents.count == 1, let only = contents.first else { return folder }
        let target = Paths.uniqueURL(in: folder.deletingLastPathComponent(), name: only.lastPathComponent)
        guard (try? FileManager.default.moveItem(at: only, to: target)) != nil else { return folder }
        try? FileManager.default.removeItem(at: folder)
        return target
    }

    static func extract(_ url: URL, password: String = "", progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        let ext = url.pathExtension.lowercased()
        let name = url.lastPathComponent.lowercased()
        // A single compressed file (not a tar inside one) becomes the file.
        if ["gz", "bz2", "xz"].contains(ext), !name.hasSuffix(".tar.\(ext)") {
            let output = Paths.uniqueURL(in: Paths.outputDirectory(near: url), name: url.deletingPathExtension().lastPathComponent)
            if ext == "xz" {
                try decompressXZ(url, to: output)
            } else {
                let tool = ext == "gz" ? "/usr/bin/gzip" : "/usr/bin/bzip2"
                try await ProcessRunner.check("/bin/sh", ["-c", "\"$0\" -dc \"$1\" > \"$2\"", tool, url.path, output.path],
                                              failure: "It couldn't be decompressed")
            }
            return output
        }
        let folder = destination(for: url)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        do {
            switch ext {
            case "dmg":
                try await extractDiskImage(url, to: folder, password: password)
            case "zip" where password.isEmpty:
                guard try await ProcessRunner.run("/usr/bin/ditto", ["-x", "-k", url.path, folder.path]).status == 0 else {
                    throw ConvertError.failed("The zip couldn't be opened. It may be damaged.")
                }
            case "zip":
                // unzip says 82 when the password is wrong; anything else means the zip itself is bad.
                let status = try await ProcessRunner.run("/usr/bin/unzip", ["-q", "-o", "-P", password, url.path, "-d", folder.path]).status
                guard status == 0 else {
                    throw ConvertError.failed(status == 82 ? "The password didn't open it" : "The zip couldn't be opened. It may be damaged.")
                }
            default:
                var args = ["-x", "-f", url.path, "-C", folder.path]
                if !password.isEmpty { args = ["--passphrase", password] + args }
                try await ProcessRunner.check("/usr/bin/bsdtar", args, failure: "It couldn't be extracted")
            }
        } catch {
            try? FileManager.default.removeItem(at: folder)
            if ext == "zip", password.isEmpty, await isEncryptedZip(url) {
                throw ConvertError.failed("This zip has a password. Use Extract with Password… instead.")
            }
            throw error
        }
        progress(1)
        return unwrap(folder)
    }

    static func isEncryptedZip(_ url: URL) async -> Bool {
        let out = try? await ProcessRunner.run("/usr/bin/zipinfo", ["-v", url.path], timeout: 20)
        // zipinfo pads the label with a varying run of spaces.
        return String(decoding: out?.stdout ?? Data(), as: UTF8.self)
            .range(of: #"file security status:\s+encrypted"#, options: .regularExpression) != nil
    }

    static func extractDiskImage(_ url: URL, to folder: URL, password: String) async throws {
        let mount = FileManager.default.temporaryDirectory.appendingPathComponent("mount-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: mount, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: mount) }
        var args = ["attach", "-nobrowse", "-readonly", "-noautoopen", "-noverify", "-mountpoint", mount.path, url.path]
        if !password.isEmpty { args.append("-stdinpass") }
        let attach = try await ProcessRunner.run("/usr/bin/hdiutil", args, stdin: password.isEmpty ? nil : Data(password.utf8) + [0])
        guard attach.status == 0 else {
            throw ConvertError.failed(password.isEmpty && attach.stderr.contains("Authentication") ? "This disk image has a password. Use Extract with Password… instead." : "The disk image couldn't be opened")
        }
        defer { Task.detached { _ = try? await ProcessRunner.run("/usr/bin/hdiutil", ["detach", "-force", mount.path], timeout: 30) } }
        let items = ((try? FileManager.default.contentsOfDirectory(at: mount, includingPropertiesForKeys: nil)) ?? [])
            .filter { ![".Trashes", ".fseventsd", ".Spotlight-V100", ".DS_Store", ".background", ".VolumeIcon.icns"].contains($0.lastPathComponent) }
        for item in items {
            try Task.checkCancellation()
            try await ProcessRunner.check("/usr/bin/ditto", [item.path, folder.appendingPathComponent(item.lastPathComponent).path], failure: "Copying out of the disk image failed")
        }
    }

    /// .xz files: macOS has no xz command, but the Compression framework reads the format.
    static func decompressXZ(_ url: URL, to output: URL) throws {
        let input = try FileHandle(forReadingFrom: url)
        defer { try? input.close() }
        FileManager.default.createFile(atPath: output.path, contents: nil)
        let out = try FileHandle(forWritingTo: output)
        defer { try? out.close() }
        do {
            let filter = try OutputFilter(.decompress, using: .lzma) { data in if let data { out.write(data) } }
            while true {
                try Task.checkCancellation()
                let chunk = input.readData(ofLength: 1 << 20)
                try filter.write(chunk)
                if chunk.isEmpty { break }
            }
            try filter.finalize()
        } catch {
            try? FileManager.default.removeItem(at: output)
            throw ConvertError.failed("This .xz file couldn't be decompressed")
        }
    }

    static let all: [Conversion] = {
        var list: [Conversion] = []
        func create(_ id: String, _ title: String, ext: String, symbol: String = "archivebox", inputs: Set<FileKind> = anything,
                    fields: [ConvertOptions.Field] = [], asks: [ConvertOptions.Field] = [], note: String? = nil,
                    _ make: @escaping @Sendable (ConvertContext, URL) async throws -> Void) {
            list.append(Conversion(id: "archive.\(id)", title: title, group: .archives, kind: .tool, symbol: symbol, inputs: inputs,
                                   combinesFiles: true, fields: fields, asks: asks, note: note) { context in
                let url = context.output(ext: ext, name: archiveName(context))
                do { try await make(context, url) } catch { try? FileManager.default.removeItem(at: url); throw error }
                return [url]
            })
        }
        create("zip", "Compress as Zip", ext: "zip") { context, url in
            if context.files.count == 1 {
                try await ProcessRunner.check("/usr/bin/ditto", ["-c", "-k", "--sequesterRsrc", "--keepParent", context.file.path, url.path], failure: "The zip couldn't be made")
            } else {
                let staged = try stage(context.files, name: "Archive")
                defer { try? FileManager.default.removeItem(at: staged.deletingLastPathComponent()) }
                try await ProcessRunner.check("/usr/bin/ditto", ["-c", "-k", "--sequesterRsrc", staged.path, url.path], failure: "The zip couldn't be made")
            }
        }
        create("zipPassword", "Zip with a Password…", ext: "zip", symbol: "lock", fields: [.password], asks: [.password],
               note: "Light protection: zip's own encryption is weak. Use an encrypted disk image for anything sensitive.") { context, url in
            guard !context.options.password.isEmpty else { throw ConvertError.failed("Type a password") }
            let staged = try stage(context.files, name: "Archive")
            defer { try? FileManager.default.removeItem(at: staged.deletingLastPathComponent()) }
            let names = try FileManager.default.contentsOfDirectory(atPath: staged.path)
            try await ProcessRunner.check("/usr/bin/zip", ["-r", "-q", "-P", context.options.password, url.path] + names, cwd: staged, failure: "The zip couldn't be made")
        }
        for (id, title, ext, flags) in [("7z", "Compress as 7z", "7z", ["--format", "7zip", "-cf"]), ("tar", "Archive as Tar", "tar", ["-cf"]),
                                        ("tgz", "Compress as tar.gz", "tar.gz", ["-czf"]), ("tbz", "Compress as tar.bz2", "tar.bz2", ["-cjf"]),
                                        ("txz", "Compress as tar.xz (smallest)", "tar.xz", ["-cJf"])] {
            create(id, title, ext: ext) { context, url in
                try await ProcessRunner.check("/usr/bin/bsdtar", flags + [url.path] + members(context.files), failure: "The archive couldn't be made")
            }
        }
        create("dmg", "Make a Disk Image", ext: "dmg", symbol: "externaldrive") { context, url in
            let source = context.files.count == 1 && FileKind.of(context.file) == .folder ? context.file : try stage(context.files, name: url.deletingPathExtension().lastPathComponent)
            defer { if source != context.file { try? FileManager.default.removeItem(at: source.deletingLastPathComponent()) } }
            try await ProcessRunner.check("/usr/bin/hdiutil", ["create", "-quiet", "-volname", url.deletingPathExtension().lastPathComponent, "-srcfolder", source.path,
                                                               "-format", "UDZO", "-fs", "APFS", url.path], failure: "The disk image couldn't be made")
        }
        create("dmgEncrypted", "Make an Encrypted Disk Image…", ext: "dmg", symbol: "lock.shield", fields: [.password], asks: [.password],
               note: "AES-256. Opening it asks for the password.") { context, url in
            guard !context.options.password.isEmpty else { throw ConvertError.failed("Type a password") }
            let source = context.files.count == 1 && FileKind.of(context.file) == .folder ? context.file : try stage(context.files, name: url.deletingPathExtension().lastPathComponent)
            defer { if source != context.file { try? FileManager.default.removeItem(at: source.deletingLastPathComponent()) } }
            try await ProcessRunner.check("/usr/bin/hdiutil", ["create", "-quiet", "-volname", url.deletingPathExtension().lastPathComponent, "-srcfolder", source.path,
                                                               "-format", "UDZO", "-fs", "APFS", "-encryption", "AES-256", "-stdinpass", url.path],
                                          stdin: Data(context.options.password.utf8) + [0], failure: "The disk image couldn't be made")
        }
        list.append(Conversion(id: "archive.extract", title: "Extract", group: .archives, kind: .tool, symbol: "archivebox.fill", inputs: extractable) { context in
            [try await extract(context.file, progress: context.progress)]
        })
        list.append(Conversion(id: "archive.extractPassword", title: "Extract with Password…", group: .archives, kind: .tool, symbol: "lock.open",
                               inputs: [.archive], fields: [.password], asks: [.password]) { context in
            [try await extract(context.file, password: context.options.password, progress: context.progress)]
        })
        return list
    }()
}
