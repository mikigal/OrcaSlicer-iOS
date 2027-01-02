import Foundation
import SlicerEngine

/// The names of a print on the printer.
struct BambuFileName: Equatable {
    /// For the screen of the printer.
    let title: String
    /// For its storage. Only letters, digits, "-", "_" and ".", because nobody documents what else works in an order.
    let file: String

    init(_ name: String) {
        var title = name
        for ending in [".3mf", ".gcode"] where title.lowercased().hasSuffix(ending) { title.removeLast(ending.count) }
        title = String(title.filter { !$0.isNewline }.trimmingCharacters(in: .whitespaces).prefix(100))
        let latin = title.applyingTransform(StringTransform("Any-Latin; Latin-ASCII"), reverse: false) ?? title
        let allowed = latin.map { $0.isASCII && ($0.isLetter || $0.isNumber || "-_.".contains($0)) ? $0 : "_" }
        let base = String(allowed.prefix(80)).trimmingCharacters(in: CharacterSet(charactersIn: "."))
        self.title = title.isEmpty ? "Print" : title
        file = (base.contains { $0 != "_" } ? base : "print") + ".gcode.3mf"
    }
}

/// Puts a file on the printer so that a person finds it there only when it is complete.
///
/// It is sent under another name and gets its own one at the end. What an interrupted transfer leaves behind is deleted. If
/// that is not possible either, for example because the Wi-Fi is gone, a piece stays there that no printer can open: it has
/// the wrong ending, and the table of contents of a 3MF is at its end.
struct BambuUpload {
    let target: BambuTarget

    func send(_ file: URL, as name: String, progress: @escaping @Sendable (Double) -> Void) async throws(PrinterError) {
        guard let handle = try? FileHandle(forReadingFrom: file), let size = (try? handle.seekToEnd()).map(Int.init), size > 0, (try? handle.seek(toOffset: 0)) != nil else {
            throw PrinterError(.rejected, "The file is gone. Slice the plate again.")
        }
        defer { try? handle.close() }
        let client = try await FTPSClient.open(target)
        var temporary = name + ".part", left: [String] = []
        do throws(PrinterError) {
            if try await !client.canRename(temporary) { temporary = name }
            left = [temporary]
            try await client.upload(handle, size: size, as: temporary, progress: progress)
            // Servers take a connection that broke off for the end of the file.
            if let stored = try await client.size(of: temporary), stored != size { throw .brokenOff }
            if temporary != name {
                // Not every file system replaces a file when another one gets its name.
                _ = try await client.delete(name)
                // If the answer gets lost, it may have either name.
                left.append(name)
                try await client.rename(temporary, to: name)
            }
        } catch {
            client.cancel()
            await delete(left)
            throw error
        }
        progress(1)
        await client.close()
    }

    /// Uses a connection of its own, because the one of the transfer may be broken. Also works in a cancelled task.
    func delete(_ names: [String]) async {
        if names.isEmpty { return }
        try? await toTheEnd { [target] () async throws(PrinterError) in
            try await within(target.limits.cleanUp, orThrow: .silent) { () async throws(PrinterError) in
                while !Task.isCancelled {
                    if await Self.tryToDelete(names, target) { return }
                    try? await Task.sleep(for: .milliseconds(500))
                }
            }
        }
    }

    /// True when they are gone.
    private static func tryToDelete(_ names: [String], _ target: BambuTarget) async -> Bool {
        do throws(PrinterError) {
            let client = try await FTPSClient.open(target)
            defer { client.cancel() }
            var areGone = true
            for name in names where try await !client.delete(name) {
                // A printer may refuse because it is still busy with the broken transfer.
                if try await client.size(of: name) != nil { areGone = false }
            }
            return areGone
        } catch { return false }
    }
}
