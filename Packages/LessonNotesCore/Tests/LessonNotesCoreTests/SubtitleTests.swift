import XCTest
@testable import LessonNotesCore

final class SubtitleTests: XCTestCase {
    func testSRTAndVTTFormats() {
        let cues = Subtitles.cues(from: [
            TranscriptSegment(start: 0, end: 2.5, text: " Hello everyone."),
            TranscriptSegment(start: 3661.25, end: 3663, text: "<|0.00|>Welcome back [BLANK_AUDIO]"),
        ])
        XCTAssertEqual(Subtitles.srt(cues), """
        1
        00:00:00,000 --> 00:00:02,500
        Hello everyone.

        2
        01:01:01,250 --> 01:01:03,000
        Welcome back

        """)
        XCTAssertEqual(Subtitles.vtt(cues), """
        WEBVTT

        00:00:00.000 --> 00:00:02.500
        Hello everyone.

        01:01:01.250 --> 01:01:03.000
        Welcome back

        """)
    }

    func testLongSegmentsBecomeShortTwoLineCues() {
        let long = Array(repeating: "fractions with different denominators", count: 8).joined(separator: " ")
        let cues = Subtitles.cues(from: [TranscriptSegment(start: 10, end: 30, text: long)])
        XCTAssertGreaterThan(cues.count, 3)
        for c in cues {
            let lines = c.text.split(separator: "\n")
            XCTAssertLessThanOrEqual(lines.count, 2)
            XCTAssertTrue(lines.allSatisfy { $0.count <= Subtitles.maxLineLength + 15 }, c.text)
            XCTAssertLessThanOrEqual(c.end - c.start, Subtitles.maxCueSeconds + 0.01)
        }
        XCTAssertEqual(cues.first?.start, 10)
        XCTAssertEqual(cues.last!.end, 30, accuracy: 0.001)
        XCTAssertEqual(cues.map(\.text).joined(separator: " ").replacingOccurrences(of: "\n", with: " "), long, "no words lost")
    }

    func testCuesNeverOverlapAndEmptySegmentsAreSkipped() {
        let cues = Subtitles.cues(from: [
            TranscriptSegment(start: 0, end: 5, text: "One"),
            TranscriptSegment(start: 4, end: 6, text: "Two"),
            TranscriptSegment(start: 7, end: 8, text: "   "),
            TranscriptSegment(start: 9, end: 9, text: "Three"),
        ])
        XCTAssertEqual(cues.map(\.text), ["One", "Two", "Three"])
        for i in 1..<cues.count { XCTAssertLessThanOrEqual(cues[i - 1].end, cues[i].start) }
        XCTAssertGreaterThan(cues[2].end, cues[2].start)
    }
}
