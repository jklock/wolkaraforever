import Foundation
import ZIPFoundation

@objc(TKAddonArchive)
final class TKAddonArchive: NSObject {
    // Sized for voice packs, which hold tens of thousands of small, already compressed audio
    // files: one of Spoken's is 24,521 files and 729 MiB. Everything is streamed, so these
    // bound storage rather than memory. A backup keeps to the same limits, so that this can
    // always unpack it again.
    private static let compressedLimit: UInt64 = 2 * 1024 * 1024 * 1024
    static let expandedLimit: UInt64 = 4 * 1024 * 1024 * 1024
    static let fileLimit: UInt64 = 64 * 1024 * 1024
    static let entryLimit = 100_000
    // What one entry costs beside its bytes, so a pack of many tiny files still moves the bar.
    static let entryCost: Int64 = 16 * 1024

    private static func failure(_ message: String, _ output: NSErrorPointer) -> Bool {
        output?.pointee = NSError(domain: "WolkaraForever.AddOns", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
        return false
    }

    private static func safePath(_ path: String) -> Bool {
        // ZIPFoundation reports directory entries with a trailing slash. It is
        // structural metadata, not an empty path component; reject all other
        // empty components so traversal and doubled separators stay forbidden.
        let normalized = path.hasSuffix("/") ? String(path.dropLast()) : path
        if normalized.isEmpty || normalized.hasPrefix("/") || normalized.contains(":") || normalized.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) { return false }
        return !normalized.split(separator: "/", omittingEmptySubsequences: false).contains { $0.isEmpty || $0 == "." || $0 == ".." }
    }

    @objc(extractArchiveAtURL:toDirectoryURL:error:)
    static func extract(archiveURL: URL, to directoryURL: URL, error output: NSErrorPointer) -> Bool {
        let manager = FileManager.default
        // The extractor owns only a new staging directory. Never remove or write
        // through an existing directory (which could contain files or symlinks).
        guard !manager.fileExists(atPath: directoryURL.path) else {
            return failure("The extraction destination already exists.", output)
        }
        let archive: Archive
        do { archive = try Archive(url: archiveURL, accessMode: .read) }
        catch { return failure("The selected file is not a supported ZIP archive.", output) }
        var compressed: UInt64 = 0, expanded: UInt64 = 0
        var paths = Set<String>()
        var entries: [Entry] = []
        for entry in archive {
            guard entries.count < entryLimit else { return failure("The ZIP archive has too many entries.", output) }
            // Nothing but a regular file or a directory is created. ZIPFoundation reports a
            // unix entry whose mode says symlink as `.symlink`, and any other mode it cannot
            // identify - a FIFO, a device node - as an ordinary `.file`, so what lands on
            // disk is a regular file holding the entry's bytes. The fixture asserts that this
            // is what happens; this guard is what keeps a type it does not name yet out of
            // the tree.
            guard entry.type == .file || entry.type == .directory else { return failure("The ZIP archive contains an unsafe entry.", output) }
            guard safePath(entry.path), entry.uncompressedSize <= fileLimit else { return failure("The ZIP archive contains an unsafe entry.", output) }
            // Header sizes are untrusted, including ZIP64 values. Check before adding
            // so a malformed size cannot overflow and terminate the importer.
            guard entry.compressedSize <= compressedLimit - compressed,
                  entry.uncompressedSize <= expandedLimit - expanded else {
                return failure("The ZIP archive is over the limit of 2 GiB, or 4 GiB unpacked.", output)
            }
            compressed += entry.compressedSize; expanded += entry.uncompressedSize
            guard paths.insert(entry.path.precomposedStringWithCanonicalMapping.lowercased()).inserted else { return failure("The ZIP archive contains colliding paths.", output) }
            entries.append(entry)
        }
        // Storage is given out in 4 KiB pieces, which adds up over many small files.
        let needed = expanded + UInt64(entries.count) * 4096
        let volume = try? directoryURL.deletingLastPathComponent().resourceValues(forKeys: [.volumeAvailableCapacityKey])
        if let free = volume?.volumeAvailableCapacity, UInt64(max(free, 0)) < needed {
            return failure("There is not enough free storage to unpack this add-on.", output)
        }
        var expandedForReal: UInt64 = 0
        // Joins the caller's current progress, if there is one. Both passes read every byte, so
        // each is half of the work. A cancel is seen between entries, and removes what was written.
        let progress = Progress(totalUnitCount: 2 * (Int64(expanded) + Int64(entries.count) * entryCost))
        func step(_ entry: Entry) throws {
            progress.completedUnitCount += Int64(entry.uncompressedSize) + entryCost
            if progress.isCancelled { throw CocoaError(.userCancelled) }
        }
        do {
            // First pass: decompress every entry to nothing, to measure what the archive
            // really expands to. The sizes in a ZIP header are the archive's own claim about
            // itself, and the checks above can only compare that claim with the limits - they
            // are not a bound on what is written, because the compressed stream is read to its
            // end, so one entry that declares ten bytes and inflates to ten gigabytes passes
            // all of them. Measuring first also means a lying entry is refused before a byte
            // of it is on disk, rather than written and then removed.
            for entry in entries {
                guard entry.type == .file else { try step(entry); continue }
                var fromThisEntry: UInt64 = 0
                _ = try archive.extract(entry, bufferSize: 1 << 20, skipCRC32: true, consumer: { chunk in
                    fromThisEntry += UInt64(chunk.count); expandedForReal += UInt64(chunk.count)
                    guard fromThisEntry <= fileLimit, expandedForReal <= expandedLimit else {
                        throw NSError(domain: "WolkaraForever.AddOns", code: 4, userInfo: [NSLocalizedDescriptionKey: "The ZIP archive expands past its declared size and past the limit."])
                    }
                })
                try step(entry)
            }
            try manager.createDirectory(at: directoryURL, withIntermediateDirectories: true)
            for entry in entries {
                // The library's own writer is kept for the second pass, so the entry's
                // attributes and its checksum are handled exactly as before.
                let checksum = try archive.extract(entry, to: directoryURL.appendingPathComponent(entry.path))
                guard checksum == entry.checksum else {
                    throw NSError(domain: "WolkaraForever.AddOns", code: 2,
                                  userInfo: [NSLocalizedDescriptionKey: "The ZIP archive failed its integrity check."])
                }
                try step(entry)
            }
            return true
        } catch let caught {
            try? manager.removeItem(at: directoryURL)
            output?.pointee = caught as NSError
            return false
        }
    }
}
