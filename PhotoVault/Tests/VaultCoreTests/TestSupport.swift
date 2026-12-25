import Foundation
import XCTest
import CryptoKit
#if canImport(Darwin)
import Darwin
#endif
@testable import VaultCore

enum Fixture {
    /// A real 4x3 PNG, so the image paths run against a real image.
    static let pngBase64 = "iVBORw0KGgoAAAANSUhEUgAAAAQAAAADCAIAAAA7ljmRAAAAEElEQVR42mO4oKAARww4OQABFgzBMBYTAAAAAABJRU5ErkJggg=="

    static func pngData() -> Data {
        guard let data = Data(base64Encoded: pngBase64) else {
            fatalError("the built in PNG fixture is not valid base64")
        }
        return data
    }

    static var notAnImage: Data {
        Data("this is definitely not an image".utf8)
    }

    static func makeTemporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("VaultTests-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true, attributes: nil)
        return url
    }

    @discardableResult
    static func writeTemporaryFile(_ data: Data, named name: String = "asset.bin") throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("VaultFixture-" + UUID().uuidString + "-" + name)
        try data.write(to: url, options: .atomic)
        return url
    }

    static func makeSettings() -> VaultSettings {
        let name = "VaultTests-" + UUID().uuidString
        guard let defaults = UserDefaults(suiteName: name) else {
            fatalError("could not make a test defaults domain")
        }
        defaults.removePersistentDomain(forName: name)
        return VaultSettings(defaults: defaults)
    }

    static func makeStore(directory: URL,
                          key: SymmetricKey = SymmetricKey(size: .bits256),
                          now: @escaping () -> Date = Date.init) throws -> VaultStore {
        let paths = VaultPaths(root: directory.appendingPathComponent("Vault", isDirectory: true))
        let index = try VaultIndex(fileURL: paths.indexFile)
        return try VaultStore(paths: paths, index: index, key: key, now: now)
    }

    /// SHA-256 of a file, read in pieces so the check itself never loads the
    /// file: a round trip can then be compared byte for byte at any size.
    static func sha256(ofFileAt url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let piece = try handle.read(upToCount: 1024 * 1024), !piece.isEmpty {
            hasher.update(data: piece)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Deterministic bytes that are not all the same, so a chunk boundary or a
    /// shifted byte would show up in a comparison.
    static func sampleBytes(_ count: Int) -> Data {
        var data = Data(count: count)
        for index in 0..<count {
            data[index] = UInt8((index &* 31 &+ 7) % 251)
        }
        return data
    }
}

final class TestClock {
    private(set) var now: Date

    init(_ start: Date = Date(timeIntervalSince1970: 1_700_000_000)) {
        self.now = start
    }

    func advance(_ seconds: TimeInterval) {
        now = now.addingTimeInterval(seconds)
    }

    var provider: () -> Date {
        { [self] in self.now }
    }
}

/// Peak resident memory, so a streaming test can prove the whole file never
/// landed in memory.
enum MemoryProbe {
    static func residentBytes() -> Int {
        #if canImport(Darwin)
        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { rebound in
                task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), rebound, &count)
            }
        }
        return result == KERN_SUCCESS ? Int(info.resident_size) : 0
        #else
        guard let text = try? String(contentsOfFile: "/proc/self/status", encoding: .utf8) else { return 0 }
        for line in text.split(separator: "\n") where line.hasPrefix("VmHWM:") {
            if let kilobytes = Int(line.filter { $0.isNumber }) { return kilobytes * 1024 }
        }
        return 0
        #endif
    }
}

extension Data {
    var hexString: String {
        map { String(format: "%02x", $0) }.joined()
    }
}

extension XCTestCase {
    func assertThrows<T>(_ expression: @autoclosure () throws -> T,
                         _ message: String = "",
                         file: StaticString = #filePath,
                         line: UInt = #line,
                         check: (Error) -> Void = { _ in }) {
        do {
            _ = try expression()
            XCTFail("expected an error. " + message, file: file, line: line)
        } catch {
            check(error)
        }
    }
}
