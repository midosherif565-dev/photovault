import XCTest
@testable import VaultCore

final class ImportSpaceTests: XCTestCase {

    func testTheRequirementIsTheFileWithHeadroomPlusTheReserve() {
        let megabyte: Int64 = 1024 * 1024
        XCTAssertEqual(ImportSpace.requiredBytes(forSourceBytes: 100 * megabyte),
                       Int64((Double(100 * megabyte) * 1.15).rounded(.up)) + 500 * megabyte)
        XCTAssertEqual(ImportSpace.requiredBytes(forSourceBytes: 0), 500 * megabyte,
                       "an unknown size still has to leave the reserve")
    }

    func testASmallFileFitsOnThisDisk() throws {
        let directory = try Fixture.makeTemporaryDirectory()
        XCTAssertNoThrow(try ImportSpace.check(bytes: 4_096, at: directory))
    }

    func testAnImpossibleFileIsRefusedWithBothNumbers() throws {
        let directory = try Fixture.makeTemporaryDirectory()
        // Larger than any phone: the refusal has to name what it needed and
        // what it found, so the message can say it plainly.
        let absurd: Int64 = 4_000_000_000_000_000
        XCTAssertThrowsError(try ImportSpace.check(bytes: absurd, at: directory)) { error in
            guard let space = error as? ImportSpaceError,
                  case let .insufficientSpace(needed, available) = space else {
                return XCTFail("expected insufficientSpace, got \(error)")
            }
            XCTAssertGreaterThan(needed, absurd)
            XCTAssertGreaterThan(available, 0)
        }
    }

    func testTheSizeOfAFileIsReadFromDisk() throws {
        let payload = Data(repeating: 3, count: 12_345)
        let url = try Fixture.writeTemporaryFile(payload, named: "sized.bin")
        XCTAssertEqual(ImportSpace.size(of: url), 12_345)
        XCTAssertEqual(ImportSpace.size(of: url.appendingPathExtension("missing")), 0)
    }
}
