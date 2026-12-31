@_silgen_name("TestRealReleaseImport")
func testRealReleaseImport(_ assets: UnsafePointer<CChar>, _ expected: UnsafePointer<CChar>, _ temporary: UnsafePointer<CChar>) -> Int32

import Foundation

@_silgen_name("TestRealAddonImport")
func testImport(_ fixtures: UnsafePointer<CChar>, _ temporary: UnsafePointer<CChar>) -> Int32

@_silgen_name("TestLargeTOCImport")
func testLargeTOCImport(_ fixtures: UnsafePointer<CChar>, _ temporary: UnsafePointer<CChar>) -> Int32

@_silgen_name("TestBundledPackageInstall")
func testBundledPackageInstall(_ fixtures: UnsafePointer<CChar>, _ temporary: UnsafePointer<CChar>) -> Int32

@_silgen_name("TestAddonHubContract")
func testAddonHubContract() -> Int32

@_silgen_name("TestAddonHubLogOff")
func testAddonHubLogOff()

@main
struct ArchiveTests {
    static func main() throws {
        guard CommandLine.arguments.count >= 3 else {
            FileHandle.standardError.write(Data("usage: test_addon_archive <fixtures> <package-fixtures>\n".utf8))
            exit(2)
        }
        let root = URL(fileURLWithPath: CommandLine.arguments[1])
        let packageFixtures = CommandLine.arguments[2]
        // Nothing this process does is recorded unless a test switches it on: the Add-on Hub
        // log is off by default, and a previous run must not be able to change that here.
        testAddonHubLogOff()
        let work = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: work) }
        var checks = 0
        func check(_ value: Bool, _ message: String) {
            checks += 1
            if !value { fputs("FAIL: \(message)\n", stderr); exit(1) }
        }
        if CommandLine.arguments.count > 3 {
            let assets = CommandLine.arguments[3]
            var error: NSError?
            let expected = work.appendingPathComponent("real-reference")
            guard TKAddonArchive.extract(archiveURL: URL(fileURLWithPath: assets).appendingPathComponent("AdiBags-v1.10.29.zip"), to: expected, error: &error) else {
                fatalError("Reference extraction failed: \(String(describing: error))")
            }
            let result = assets.withCString { input in
                expected.path.withCString { reference in
                    work.appendingPathComponent("real-install").path.withCString { temporary in
                        testRealReleaseImport(input, reference, temporary)
                    }
                }
            }
            check(result == 0, "real release import lifecycle")
        }
        let extracted = ["valid", "nested", "special-file"]
        let tocPath = ["valid": "Fixture/Fixture.toc", "nested": "Wrapper/Fixture/Fixture.toc", "special-file": "Fixture/Fixture.toc"]
        for name in ["valid", "nested", "special-file", "traversal", "absolute", "double", "dot", "colon", "control", "case", "unicode", "symlink", "corrupt", "invalid", "file-directory", "oversized-file", "too-many", "lying-size"] {
            let output = work.appendingPathComponent(name)
            var error: NSError?
            let ok = TKAddonArchive.extract(archiveURL: root.appendingPathComponent(name + ".zip"), to: output, error: &error)
            let expected = extracted.contains(name)
            check(ok == expected, "\(name): expected \(expected), got \(ok), error \(String(describing: error))")
            if expected {
                let contents = try String(contentsOf: output.appendingPathComponent(tocPath[name]!), encoding: .utf8)
                check(contents.contains("## Title: WolkaraForever Fixture"), "\(name): bytes round trip")
            } else {
                check(error != nil, "\(name): reports the failure")
                check(!FileManager.default.fileExists(atPath: output.path), "\(name): no partial extraction")
            }
        }
        // The entry that says it is a FIFO is an ordinary file on disk.
        let special = try work.appendingPathComponent("special-file/Fixture/fifo").resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        check(special.isRegularFile == true && special.isSymbolicLink != true, "a FIFO entry lands as a regular file")
        // A header that under-reports its size passes every declared-size check, so what has
        // to refuse it is the count of bytes that actually came out - and it must refuse it
        // before any of it is on disk.
        var lying: NSError?
        let lyingDestination = work.appendingPathComponent("lying-size-again")
        check(!TKAddonArchive.extract(archiveURL: root.appendingPathComponent("lying-size.zip"), to: lyingDestination, error: &lying), "a lying size header is refused")
        check(lying?.localizedDescription.contains("expands past") == true, "because it expands past what it declares, got: \(String(describing: lying))")
        check(!FileManager.default.fileExists(atPath: lyingDestination.path), "and nothing of it was written")
        // A voice pack holds more files than an ordinary add-on, and its progress reaches the
        // caller through the thread's current progress.
        let install = Progress.discreteProgress(totalUnitCount: 100)
        var seen: [Double] = []
        let watch = install.observe(\.fractionCompleted) { progress, _ in seen.append(progress.fractionCompleted) }
        install.becomeCurrent(withPendingUnitCount: 100)
        var voiceError: NSError?
        let voice = work.appendingPathComponent("voice-pack")
        check(TKAddonArchive.extract(archiveURL: root.appendingPathComponent("voice-pack.zip"), to: voice, error: &voiceError), "a 25,000-file pack extracts, got: \(String(describing: voiceError))")
        check(try FileManager.default.contentsOfDirectory(atPath: voice.appendingPathComponent("Voice/audio").path).count == 25_000, "with every file")
        install.resignCurrent()
        watch.invalidate()
        check(seen.count > 100 && zip(seen, seen.dropFirst()).allSatisfy { $0 <= $1 + 1e-9 }, "progress only moves forward")
        check(abs(install.fractionCompleted - 1) < 1e-6, "and ends complete")
        // Stopped while files are being written: nothing of it stays.
        let stopping = Progress.discreteProgress(totalUnitCount: 1)
        let stopper = stopping.observe(\.fractionCompleted) { progress, _ in if progress.fractionCompleted > 0.75 { progress.cancel() } }
        stopping.becomeCurrent(withPendingUnitCount: 1)
        var stopError: NSError?
        let stopped = work.appendingPathComponent("stopped-pack")
        check(!TKAddonArchive.extract(archiveURL: root.appendingPathComponent("voice-pack.zip"), to: stopped, error: &stopError), "a stopped extraction does not succeed")
        stopping.resignCurrent()
        stopper.invalidate()
        check(stopError?.domain == NSCocoaErrorDomain && stopError?.code == NSUserCancelledError, "it says that it was stopped")
        check(!FileManager.default.fileExists(atPath: stopped.path), "and leaves nothing behind")
        // A caller's existing directory must never be removed on extraction failure.
        let existing = work.appendingPathComponent("existing")
        try FileManager.default.createDirectory(at: existing, withIntermediateDirectories: true)
        let sentinel = existing.appendingPathComponent("keep")
        try Data("keep".utf8).write(to: sentinel)
        var error: NSError?
        check(!TKAddonArchive.extract(archiveURL: root.appendingPathComponent("file-directory.zip"), to: existing, error: &error), "existing destination refused")
        check(FileManager.default.fileExists(atPath: sentinel.path), "existing data preserved")
        let importResult = root.path.withCString { fixtures in
            work.appendingPathComponent("import").path.withCString { temporary in testImport(fixtures, temporary) }
        }
        check(importResult == 0, "real import lifecycle")
        let largeTOCResult = root.path.withCString { fixtures in
            work.appendingPathComponent("large-toc").path.withCString { temporary in testLargeTOCImport(fixtures, temporary) }
        }
        check(largeTOCResult == 0, "a big TOC is read by its head")
        // The bundled package, installed the way the recommendation page installs it.
        let bundledResult = packageFixtures.withCString { fixtures in
            work.appendingPathComponent("bundled").path.withCString { temporary in
                testBundledPackageInstall(fixtures, temporary)
            }
        }
        check(bundledResult == 0, "bundled package install lifecycle")
        // The action-event contract, and its privacy boundary, with logging off by default.
        check(testAddonHubContract() == 0, "action-event contract and redaction")
        print("ADDON ARCHIVE PASS: \(checks) checks, production Swift and pinned ZIPFoundation")
    }
}
