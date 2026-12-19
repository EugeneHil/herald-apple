// TransferProgress fractions (post-v0.1 polish): the one place a bubble's
// fraction comes from, whatever the transport — bytes over total, clamped
// to 0...1, unknown while the total is, and never below a value already shown.

import FileTransfer
import XCTest

final class TransferProgressTests: XCTestCase {
    func test_fraction_is_bytes_over_total() {
        XCTAssertEqual(progress(3, of: 12).fraction, 0.25)
        XCTAssertEqual(progress(12, of: 12).fraction, 1)
        XCTAssertEqual(progress(0, of: 12).fraction, 0)
    }

    func test_fraction_is_clamped_to_the_unit_interval() {
        // Counts can overshoot (a server that sent more than it announced)
        // or start below zero (no bytes counted yet).
        XCTAssertEqual(progress(15, of: 12).fraction, 1)
        XCTAssertEqual(progress(-5, of: 12).fraction, 0)
    }

    func test_fraction_is_nil_while_the_total_is_unknown() {
        XCTAssertNil(progress(5, of: 0).fraction, "no total yet")
        XCTAssertNil(progress(5, of: -1).fraction, "an unknown length is reported negative")
    }

    func test_fraction_never_moves_below_a_value_already_shown() {
        let earlier = progress(9, of: 12)
        let later = progress(3, of: 12)
        XCTAssertEqual(earlier.fraction(after: later.fraction), 0.75, "a higher count moves the bar on")
        XCTAssertEqual(later.fraction(after: earlier.fraction), 0.75, "a lower count never moves it back")
        XCTAssertEqual(earlier.fraction(after: nil), 0.75, "nothing shown yet: the count itself")
    }

    func test_unknown_total_keeps_what_was_shown() {
        let known = progress(6, of: 12)
        let unknown = progress(7, of: -1)
        XCTAssertEqual(unknown.fraction(after: known.fraction), 0.5, "the bar holds instead of going blank")
        XCTAssertNil(unknown.fraction(after: nil), "nothing was shown: nothing to hold")
    }

    private func progress(_ bytes: Int64, of total: Int64) -> TransferProgress {
        TransferProgress(fileId: "ff01", bytesTransferred: bytes, totalBytes: total)
    }
}
