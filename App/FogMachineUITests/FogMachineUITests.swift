import XCTest

/// Goes through every tab. Run with `FOG_GROUP` set, and `fog worker` on the same Mac, to also test a real group.
final class FogMachineUITests: XCTestCase {
    @MainActor private var app: XCUIApplication!

    @MainActor
    override func setUp() async throws {
        continueAfterFailure = false
        app = XCUIApplication()
        if let code = ProcessInfo.processInfo.environment["FOG_GROUP"] {
            app.launchEnvironment["FOG_GROUP"] = code
        }
        app.launch()
    }

    @MainActor
    private func keepScreenshot(_ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    /// Fails unless the map shows a picture. Without it, everything else on the screen still looks right.
    @MainActor
    private func assertMapShowsPicture(where isPictureColor: @escaping (_ r: Int, _ g: Int, _ b: Int) -> Bool)
    {
        // MapKit draws overlays a moment after they are added.
        let hasPicture = NSPredicate { [app] _, _ in
            guard let image = app?.screenshot().image.cgImage,
                let context = CGContext(
                    data: nil,
                    width: 100,
                    height: 200,
                    bitsPerComponent: 8,
                    bytesPerRow: 400,
                    space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
                )
            else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: 100, height: 200))
            guard let pixels = context.data?.assumingMemoryBound(to: UInt8.self) else { return false }
            let matching = (0..<100 * 200).count {
                isPictureColor(Int(pixels[4 * $0]), Int(pixels[4 * $0 + 1]), Int(pixels[4 * $0 + 2]))
            }
            return matching > 100
        }
        let expectation = XCTNSPredicateExpectation(predicate: hasPicture, object: nil)
        XCTAssertEqual(XCTWaiter().wait(for: [expectation], timeout: 15), .completed, "No picture on the map")
    }

    @MainActor
    private func open(_ tab: String) {
        // An iPhone has a tab bar, and an iPad has buttons at the top.
        let button = app.buttons[tab].firstMatch
        XCTAssertTrue(button.waitForExistence(timeout: 10))
        button.tap()
    }

    @MainActor
    private func search(_ text: String) {
        let field = app.searchFields.firstMatch
        // Where there is little space, the field hides behind a button.
        if !field.waitForExistence(timeout: 2) { app.buttons["Search"].firstMatch.tap() }
        field.tap()
        field.typeText(text)
    }

    @MainActor
    func testPlansSites() {
        open("Plan Sites")
        app.buttons["start"].tap()
        XCTAssertTrue(app.staticTexts["coverage"].waitForExistence(timeout: 60))
        assertMapShowsPicture { r, g, _ in g - r > 60 }
        keepScreenshot("plan")

        // Zooming in or looking at a marker keeps the plan, but choosing another place removes it.
        let marker = app.descendants(matching: .any).matching(
            NSPredicate(format: "label BEGINSWITH 'Site 1,'")
        )
        let position = marker.firstMatch.frame
        app.maps.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.45, dy: 0.45)).doubleTap()
        sleep(2)
        XCTAssertTrue(app.staticTexts["coverage"].exists)
        XCTAssertNotEqual(marker.firstMatch.frame, position, "The map did not zoom in")
        marker.firstMatch.tap()
        sleep(1)
        XCTAssertTrue(app.staticTexts["coverage"].exists)
        app.maps.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.6)).tap()
        XCTAssertTrue(app.staticTexts["coverage"].waitForNonExistence(timeout: 5))
    }

    @MainActor
    func testSimulatesWalks() {
        open("Search Area")
        app.buttons["start"].tap()
        XCTAssertTrue(app.staticTexts["distances"].waitForExistence(timeout: 60))
        assertMapShowsPicture { r, _, b in r - b > 80 }
        keepScreenshot("search-area")
    }

    @MainActor
    func testShowsPicturesThatArriveWhileHidden() {
        open("Search Area")
        app.buttons["start"].tap()
        open("Documents")
        // Long enough for the simulation to finish.
        sleep(4)
        open("Search Area")
        assertMapShowsPicture { r, _, b in r - b > 80 }
    }

    @MainActor
    func testReadsSamplePages() {
        open("Documents")
        app.buttons["Use Sample Pages"].firstMatch.tap()
        let page = app.staticTexts["Trail Inspection"].firstMatch
        XCTAssertTrue(page.waitForExistence(timeout: 90))
        keepScreenshot("documents")
        search("repeater")
        XCTAssertTrue(app.staticTexts["Radio Check"].waitForExistence(timeout: 10))
        XCTAssertFalse(page.exists)
    }

    @MainActor
    func testAddsPagesToThoseAlreadyThere() {
        open("Documents")
        app.buttons["Use Sample Pages"].firstMatch.tap()
        let pages = app.staticTexts.matching(identifier: "Trail Inspection")
        XCTAssertTrue(pages.firstMatch.waitForExistence(timeout: 90))
        let add = app.buttons["Add Pages"].firstMatch
        add.tap()
        app.buttons["Use Sample Pages"].firstMatch.tap()
        // The menu works again once the pages have been read.
        let isDone = expectation(for: NSPredicate(format: "isEnabled == true"), evaluatedWith: add)
        wait(for: [isDone], timeout: 90)
        // Not all pages fit on an iPhone, so only look at those that matter. The word isn't in the title, which would
        // then appear twice for each page.
        search("fallen")
        XCTAssertTrue(pages.element(boundBy: 1).waitForExistence(timeout: 10))
        XCTAssertEqual(pages.count, 2)
        keepScreenshot("added-pages")
    }

    @MainActor
    func testRemovesPagesAndChoosesPhotos() {
        open("Documents")
        app.buttons["Use Sample Pages"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["Trail Inspection"].firstMatch.waitForExistence(timeout: 90))
        let add = app.buttons["Add Pages"].firstMatch
        add.tap()
        app.buttons["Remove All Pages"].tap()
        XCTAssertTrue(app.staticTexts["Read Pages Together"].waitForExistence(timeout: 5))

        add.tap()
        app.buttons["Choose Photos…"].firstMatch.tap()
        // Every simulator comes with a few photos.
        let photo = app.images.matching(identifier: "PXGGridLayout-Info").firstMatch
        XCTAssertTrue(photo.waitForExistence(timeout: 30))
        // On iOS 26, XCTest thinks that nothing in the photo picker can be tapped, so tap the position instead.
        let center = CGVector(dx: 0.5, dy: 0.5)
        photo.coordinate(withNormalizedOffset: center).tap()
        let addPhoto = app.buttons["Add"].firstMatch
        let isChosen = expectation(
            for: NSPredicate(format: "exists == true AND isEnabled == true"),
            evaluatedWith: addPhoto
        )
        wait(for: [isChosen], timeout: 10)
        addPhoto.coordinate(withNormalizedOffset: center).tap()
        XCTAssertTrue(app.staticTexts["Photo 1"].waitForExistence(timeout: 60))
        keepScreenshot("photos")
    }

    @MainActor
    func testCreatesAndLeavesGroup() {
        open("Group")
        let leave = app.buttons["Leave Group"]
        if leave.waitForExistence(timeout: 3) { leave.tap() }
        app.buttons["Create a Group"].tap()
        XCTAssertTrue(leave.waitForExistence(timeout: 10))
        app.staticTexts["Invite Others"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["groupCode"].waitForExistence(timeout: 5))
        leave.tap()

        let field = app.textFields["Group code"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText("NOT-A-CODE\n")
        XCTAssertTrue(app.staticTexts["This is not a valid code. Check it for typing mistakes."].exists)
    }

    @MainActor
    func testAsksBeforeJoiningWithLink() throws {
        // Opening a link starts the app again. It must then use the group it remembers instead of the one for tests.
        app.launchEnvironment = [:]
        app.launch()
        open("Group")
        let leave = app.buttons["Leave Group"]
        if leave.waitForExistence(timeout: 3) { leave.tap() }
        // Created for this test. The app refuses codes with a wrong checksum.
        app.open(try XCTUnwrap(URL(string: "fogmachine://join?code=Y17CV-B4451-HN278-B7N8V-TMJEA-ZY")))
        let alert = app.alerts["Join this group?"]
        XCTAssertTrue(alert.waitForExistence(timeout: 10))
        alert.buttons["Join"].tap()
        XCTAssertTrue(leave.waitForExistence(timeout: 10))

        // Joining another group means losing the code of this one.
        app.open(try XCTUnwrap(URL(string: "fogmachine://join?code=PYQ4Q-5BWBP-2MV6F-EA4AR-SHVF2-MB")))
        XCTAssertTrue(alert.waitForExistence(timeout: 10))
        let warning = NSPredicate(format: "label CONTAINS 'leave its current group'")
        XCTAssertTrue(alert.staticTexts.matching(warning).firstMatch.exists)
        keepScreenshot("join-another-group")
        alert.buttons["Join"].tap()

        // There is nothing to ask if this device is already a member.
        app.open(try XCTUnwrap(URL(string: "fogmachine://join?code=PYQ4Q-5BWBP-2MV6F-EA4AR-SHVF2-MB")))
        XCTAssertTrue(leave.waitForExistence(timeout: 10))
        XCTAssertFalse(alert.exists)
    }

    @MainActor
    func testFindsOtherDevices() throws {
        try XCTSkipIf(ProcessInfo.processInfo.environment["FOG_GROUP"] == nil, "Needs a group with a worker")
        open("Group")
        XCTAssertTrue(app.staticTexts["fog worker"].waitForExistence(timeout: 20))
        keepScreenshot("group")
        open("Plan Sites")
        app.buttons["start"].tap()
        XCTAssertTrue(app.staticTexts["coverage"].waitForExistence(timeout: 60))
        XCTAssertTrue(
            app.staticTexts.containing(NSPredicate(format: "label CONTAINS 'fog worker'")).firstMatch.exists
        )
        assertMapShowsPicture { r, g, _ in g - r > 60 }
        keepScreenshot("plan-with-group")
    }
}
