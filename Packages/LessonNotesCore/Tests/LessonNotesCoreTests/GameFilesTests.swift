import XCTest
@testable import LessonNotesCore

/// HTML educational games and joint work (15 Dec 2026 API update).
final class GameFilesTests: XCTestCase {
    func testHTMLGamesAreAccepted() {
        XCTAssertNil(AttachmentRules.check(filename: "Fractions Race.html", byteCount: 1000))
        XCTAssertNil(AttachmentRules.check(filename: "game.htm", byteCount: 1000))
        XCTAssertEqual(AttachmentRules.contentType(forExtension: "html"), "text/html")
        XCTAssertEqual(AttachmentRules.contentType(forExtension: "HTM"), "text/html")
        XCTAssertTrue(AttachmentRules.isHTML("A.HTML"))
        XCTAssertNotNil(AttachmentRules.check(filename: "clip.mp4", byteCount: 1000), "video is still refused")
    }

    func testGameCheckWarnsAboutThingsThatWontWorkOnLetsMeet() {
        let good = """
        <html><head><style>body{margin:0;width:100%;height:100%}</style></head>
        <body><img src="data:image/png;base64,AAAA"><script>let score = 0; try { localStorage.x = 1 } catch (e) {}</script></body></html>
        """
        XCTAssertEqual(HTMLGameCheck.warnings(html: good), [])
        let bad = """
        <html><head><link rel="stylesheet" href="style.css"><script src="game.js"></script></head>
        <body><canvas width="800" height="600"></canvas><script>localStorage.setItem('best', 3)</script>
        <div style="background:url('./sprite.png')"></div></body></html>
        """
        let w = HTMLGameCheck.warnings(html: bad)
        XCTAssertTrue(w.contains { $0.contains("game.js") && $0.contains("separate files") }, "\(w)")
        XCTAssertTrue(w.contains { $0.contains("localStorage") })
        XCTAssertTrue(w.contains { $0.contains("fixed size") })
        let cdn = HTMLGameCheck.warnings(html: #"<script src="https://cdn.example.com/lib.js"></script>"#)
        XCTAssertEqual(cdn.count, 1)
        XCTAssertTrue(cdn[0].contains("CDN"))
    }

    func testGamesAndJointWorkAreExplainedToOpenAI() throws {
        let dir = tempDir()
        let game = dir.appendingPathComponent("Fractions Race.html")
        try Data("<html><body><h1>Fractions Race</h1><script>/* add fractions */</script></body></html>".utf8).write(to: game)
        let att = LessonAttachment(filename: "Fractions Race.html", byteCount: 80, sha256: "x", role: .game)
        let m = MaterialLoader().load(att, at: game)
        guard case .text(let t, _) = m.content else { return XCTFail("HTML is sent as text") }
        XCTAssertTrue(t.contains("Fractions Race"))
        let joint = ContextMaterial(filename: "Whiteboard.png", role: .jointWork, content: .unreadable)
        let ctx = NotesRequestContext(pupilName: "Ellie", lessonDate: "2027-01-15", materials: [m, joint])
        let header = ctx.header()
        XCTAssertTrue(header.contains("Educational games"))
        XCTAssertTrue(header.contains("next_steps"))
        XCTAssertTrue(header.contains("Joint work was produced by the tutor and pupil together"))
        XCTAssertTrue(m.label.contains("interactive educational game"))
        // Without games, nothing extra is asked.
        let plain = NotesRequestContext(pupilName: "Ellie", lessonDate: "2027-01-15", materials: [ContextMaterial(filename: "a.pdf", role: .slides, content: .unreadable)])
        XCTAssertFalse(plain.header().contains("Educational games"))
    }

    func testNewRolesDecodeAndOlderRolesStillWork() throws {
        for r in AttachmentRole.allCases {
            let d = try JSONEncoder().encode(r)
            XCTAssertEqual(try JSONDecoder().decode(AttachmentRole.self, from: d), r)
            XCTAssertFalse(r.label.isEmpty)
        }
        XCTAssertEqual(try JSONDecoder().decode(AttachmentRole.self, from: Data(#""exemplar""#.utf8)), .exemplar)
    }
}
