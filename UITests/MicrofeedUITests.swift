import XCTest

@MainActor
final class MicrofeedUITests: XCTestCase {
    private func launch(offline: Bool = false) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-fixtures"] + (offline ? ["--ui-offline"] : [])
        app.launch()
        XCTAssertTrue(app.buttons["open-item-one"].waitForExistence(timeout: 15))
        return app
    }
    func testFeedDetailsAndTagFiltering() {
        let app = launch()
        app.buttons["open-item-one"].tap()
        XCTAssertTrue(app.staticTexts["fullItemTitle"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["fullItemTitle"].label, "Field notes")
        XCTAssertTrue(app.webViews.firstMatch.waitForExistence(timeout: 5))
        app.navigationBars.buttons.firstMatch.tap()
        app.buttons["Filter by tags"].tap()
        let nature = app.buttons.containing(.staticText, identifier: "Nature").firstMatch
        XCTAssertTrue(nature.waitForExistence(timeout: 5)); nature.tap()
        app.buttons["Done"].tap()
        XCTAssertTrue(app.buttons["open-item-one"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["open-item-two"].exists)
        XCTAssertTrue(app.buttons["open-item-three"].exists)

        let cardTag = app.buttons["item-tag-one-nature"]
        XCTAssertGreaterThan(cardTag.frame.midX, app.frame.midX)
        XCTAssertGreaterThanOrEqual(cardTag.frame.height, 44)
        cardTag.tap()
        XCTAssertTrue(app.buttons["open-item-two"].waitForExistence(timeout: 5))
    }
    func testOfflineSearchTabFocusesInputAndKeepsKeywordsAndTags() {
        let app = launch(offline: true)
        app.buttons["Filter by tags"].tap()
        let ideas = app.buttons.containing(.staticText, identifier: "Ideas").firstMatch
        XCTAssertTrue(ideas.waitForExistence(timeout: 5)); ideas.tap()
        app.buttons["Done"].tap()

        let searchTab = app.tabBars.buttons["Search"]
        let feedTab = app.tabBars.buttons["Feed"]
        searchTab.tap()
        let field = app.textFields["feedSearchField"]
        let keyboard = app.keyboards.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        XCTAssertTrue(keyboard.waitForExistence(timeout: 5))
        app.staticTexts["Search saved items"].tap()
        XCTAssertTrue(keyboard.waitForNonExistence(timeout: 5))
        field.tap()
        field.typeText("ormatted #nat")
        let suggestion = app.buttons["suggest-search-tag-nature"]
        XCTAssertTrue(suggestion.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["suggest-search-tag-ideas"].exists)
        suggestion.tap()
        XCTAssertTrue(keyboard.waitForNonExistence(timeout: 5))
        let token = app.buttons["remove-search-tag-nature"]
        let first = app.buttons["search-result-one"]
        let second = app.buttons["search-result-two"]
        XCTAssertTrue(token.waitForExistence(timeout: 5))
        XCTAssertEqual((field.value as? String)?.trimmingCharacters(in: .whitespaces), "ormatted")
        XCTAssertTrue(first.waitForExistence(timeout: 5))
        XCTAssertFalse(second.exists)
        first.tap()

        let title = app.staticTexts["fullItemTitle"]
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        XCTAssertEqual(title.label, "Field notes")
        XCTAssertFalse(app.buttons["item-tag-one-nature"].exists)
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(token.waitForExistence(timeout: 5))
        XCTAssertEqual((field.value as? String)?.trimmingCharacters(in: .whitespaces), "ormatted")

        first.tap()
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        feedTab.tap()
        XCTAssertTrue(app.buttons["Filter by tags, 1 selected"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["open-item-two"].exists)
        XCTAssertFalse(app.buttons["open-item-one"].exists)

        searchTab.tap()
        XCTAssertTrue(token.waitForExistence(timeout: 5))
        field.typeText(" ")
        XCTAssertEqual((field.value as? String)?.trimmingCharacters(in: .whitespaces), "ormatted")
        token.tap()
        XCTAssertTrue(second.waitForExistence(timeout: 5))

        app.buttons["Clear search text"].tap()
        field.typeText("eld not")
        XCTAssertTrue(first.waitForExistence(timeout: 5))
        XCTAssertFalse(second.exists)
        app.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: first.frame.midX, dy: first.frame.maxY + 32)).tap()
        XCTAssertTrue(keyboard.waitForNonExistence(timeout: 5))
        feedTab.tap()
        XCTAssertTrue(app.buttons["open-item-two"].waitForExistence(timeout: 5))
        searchTab.tap()
        XCTAssertTrue(first.waitForExistence(timeout: 5))
        field.typeText(" ")
    }
    func testExpandedItemTitleIsSelectableAndMenuOpensTheShareSheet() {
        let app = launch(offline: true)
        app.buttons["open-item-one"].tap()
        let title = app.staticTexts["fullItemTitle"]
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        title.press(forDuration: 1)
        let copy = app.descendants(matching: .any).matching(identifier: "Copy").firstMatch
        XCTAssertTrue(copy.waitForExistence(timeout: 5))
        copy.tap()

        let menu = app.buttons["More options for Field notes"]
        menu.tap()
        XCTAssertTrue(app.buttons["Copy title"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Copy description"].isEnabled)
        app.buttons["Copy description"].tap()

        menu.tap()
        let share = app.buttons["Share"]
        XCTAssertTrue(share.waitForExistence(timeout: 5))
        share.tap()
        XCTAssertTrue(copy.waitForExistence(timeout: 10))
    }
    func testAttachmentsAndDescriptionLinksStayInApp() throws {
        let server = try BrowserArticleServer()
        let article = try server.start()
        defer { server.stop() }
        let app = XCUIApplication()
        app.launchArguments = ["--ui-fixtures", "--ui-links"]
        app.launchEnvironment["MICROFEED_UI_ARTICLE_URL"] = article.absoluteString
        app.launch()
        let attachment = app.descendants(matching: .any)["attachment-one"].firstMatch
        XCTAssertTrue(attachment.waitForExistence(timeout: 15))
        XCTAssertGreaterThan(attachment.frame.midX, app.frame.midX)
        XCTAssertGreaterThanOrEqual(attachment.frame.height, 44)
        attachment.tap()
        assertArticleBrowser(in: app)
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "In-app article browser"; screenshot.lifetime = .keepAlways; add(screenshot)
        app.buttons["Done"].tap()
        XCTAssertTrue(app.buttons["instanceSwitcher"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["instanceSwitcher"].isHittable)
        app.buttons["open-item-one"].tap()
        let link = app.webViews.links["Read linked article"].firstMatch
        XCTAssertTrue(link.waitForExistence(timeout: 8)); link.tap()
        assertArticleBrowser(in: app)
        app.buttons["Done"].tap()
        XCTAssertTrue(app.staticTexts["fullItemTitle"].waitForExistence(timeout: 5))
    }
    private func assertArticleBrowser(in app: XCUIApplication) {
        XCTAssertTrue(app.descendants(matching: .any)["inAppBrowser"].firstMatch.waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["Done"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.webViews.staticTexts["A little closer to your reading"].firstMatch.waitForExistence(timeout: 15))
    }
    func testPrivacyPolicyOpensFromSignInAndSettings() {
        let freshApp = XCUIApplication()
        freshApp.launchArguments = ["-instances.v1", "unconfigured"]
        freshApp.launch()
        XCTAssertTrue(freshApp.textFields["instanceURL"].waitForExistence(timeout: 5))
        let signInPolicy = freshApp.buttons["Privacy Policy"]
        XCTAssertTrue(signInPolicy.waitForExistence(timeout: 5))
        signInPolicy.tap()
        XCTAssertTrue(freshApp.descendants(matching: .any)["inAppBrowser"].firstMatch.waitForExistence(timeout: 8))
        freshApp.buttons["Done"].tap()
        XCTAssertTrue(freshApp.textFields["instanceURL"].exists)

        let app = launch(offline: true)
        app.tabBars.buttons["Settings"].tap()
        let settingsPolicy = app.buttons["Privacy Policy"]
        if !settingsPolicy.isHittable { app.swipeUp() }
        XCTAssertTrue(settingsPolicy.waitForExistence(timeout: 5))
        settingsPolicy.tap()
        XCTAssertTrue(app.descendants(matching: .any)["inAppBrowser"].firstMatch.waitForExistence(timeout: 8))
        app.buttons["Done"].tap()
        XCTAssertTrue(settingsPolicy.waitForExistence(timeout: 5))
    }
    func testRandomNextPreviousAndVerticalSwipe() {
        let app = launch(offline: true)
        app.tabBars.buttons["Random"].tap()
        let title = app.staticTexts["fullItemTitle"]
        XCTAssertTrue(title.waitForExistence(timeout: 8)); let first = title.label
        app.buttons["Next random item"].tap()
        let changed = NSPredicate(format: "label != %@", first)
        expectation(for: changed, evaluatedWith: title)
        waitForExpectations(timeout: 5)
        app.buttons["Previous random item"].tap()
        expectation(for: NSPredicate(format: "label == %@", first), evaluatedWith: title)
        waitForExpectations(timeout: 5)
        app.scrollViews.firstMatch.swipeUp()
        expectation(for: changed, evaluatedWith: title)
        waitForExpectations(timeout: 5)
    }
    func testRandomTagSelectionPersistsAfterRelaunchAndKeepsHistoryFiltered() {
        let app = launch(offline: true)
        app.tabBars.buttons["Random"].tap()
        let title = app.staticTexts["fullItemTitle"]
        XCTAssertTrue(title.waitForExistence(timeout: 8))
        app.buttons["Filter by tags"].tap()
        let ideas = app.buttons.containing(.staticText, identifier: "Ideas").firstMatch
        XCTAssertTrue(ideas.waitForExistence(timeout: 5)); ideas.tap()
        app.buttons["Done"].tap()
        let summary = app.descendants(matching: .any)["randomTagSummary"].firstMatch
        XCTAssertTrue(summary.waitForExistence(timeout: 5)); XCTAssertEqual(summary.label, "Ideas")
        let matches = NSPredicate(format: "label IN %@", ["Small discoveries", "A place to return to"])
        expectation(for: matches, evaluatedWith: title); waitForExpectations(timeout: 5)
        let first = title.label
        app.buttons["Next random item"].tap()
        expectation(for: NSPredicate(format: "label != %@", first), evaluatedWith: title); waitForExpectations(timeout: 5)
        XCTAssertTrue(matches.evaluate(with: title))
        app.buttons["Previous random item"].tap()
        expectation(for: NSPredicate(format: "label == %@", first), evaluatedWith: title); waitForExpectations(timeout: 5)
        app.tabBars.buttons["Feed"].tap()
        XCTAssertTrue(app.buttons["open-item-one"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["open-item-two"].exists)
        app.terminate()
        app.launchArguments.append("--ui-keep-preferences")
        app.launch()
        XCTAssertTrue(app.buttons["open-item-one"].waitForExistence(timeout: 15))
        app.tabBars.buttons["Random"].tap()
        XCTAssertTrue(app.buttons["Filter by tags, 1 selected"].waitForExistence(timeout: 5))
        XCTAssertTrue(summary.waitForExistence(timeout: 5)); XCTAssertEqual(summary.label, "Ideas")
        expectation(for: matches, evaluatedWith: title); waitForExpectations(timeout: 5)
    }
    func testBasicEditorAndAddInstanceForm() {
        let app = launch()
        XCTAssertTrue(app.buttons["instanceSwitcher"].isEnabled, "Instance button enabled before editor")
        XCTAssertTrue(app.buttons["instanceSwitcher"].isHittable, "Instance button hittable before editor")
        app.buttons["addItem"].tap()
        XCTAssertTrue(app.textFields["itemTitle"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Bold"].exists)
        XCTAssertTrue(app.textFields["itemAttachment"].exists)
        let status = app.buttons["itemStatus"]
        XCTAssertEqual(status.value as? String, "Unpublished")
        status.tap()
        let unlisted = app.buttons["Unlisted"]
        XCTAssertTrue(unlisted.waitForExistence(timeout: 5))
        unlisted.tap()
        XCTAssertEqual(status.value as? String, "Unlisted")
        app.swipeUp()
        XCTAssertEqual(app.buttons["changeItemPublication"].label, "Publish")
        XCTAssertTrue(app.buttons["changeItemPublication"].isHittable)
        XCTAssertTrue(app.buttons["saveItem"].isHittable)
        app.buttons["Cancel"].tap()
        let switcher = app.buttons["instanceSwitcher"]
        XCTAssertTrue(switcher.exists)
        XCTAssertTrue(switcher.isHittable)
        switcher.tap()
        XCTAssertTrue(app.buttons["Add instance"].waitForExistence(timeout: 5)); app.buttons["Add instance"].tap()
        let address = app.textFields["instanceURL"]
        XCTAssertTrue(address.waitForExistence(timeout: 5))
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        let url = "https://www.microfeed.org/admin/"
        address.typeText(url)
        XCTAssertEqual(address.value as? String, url)
        app.buttons["Cancel"].tap()
    }
    func testPublishedItemEditorOffersUnpublishAndSave() {
        let app = launch()
        app.buttons["More options for Field notes"].tap()
        let edit = app.buttons["Edit"]
        XCTAssertTrue(edit.waitForExistence(timeout: 5))
        edit.tap()
        let status = app.buttons["itemStatus"]
        XCTAssertTrue(status.waitForExistence(timeout: 5))
        XCTAssertEqual(status.value as? String, "Published")
        XCTAssertEqual(app.buttons["changeItemPublication"].label, "Unpublish")
        XCTAssertTrue(app.buttons["changeItemPublication"].isEnabled)
        XCTAssertTrue(app.buttons["saveItem"].isEnabled)
        app.buttons["Cancel"].tap()
    }
    func testOfflineCacheAndSyncDetails() {
        let app = launch(offline: true)
        XCTAssertTrue(app.staticTexts["Offline · reading your saved content"].exists)
        XCTAssertFalse(app.buttons["addItem"].isEnabled)
        app.tabBars.buttons["Settings"].tap()
        let sync = app.buttons["syncNow"]
        XCTAssertTrue(sync.waitForExistence(timeout: 5))
        let lastSync = app.descendants(matching: .any)["lastSuccessfulSync"]
        XCTAssertTrue(lastSync.exists)
        XCTAssertGreaterThanOrEqual(lastSync.frame.minY, sync.frame.maxY)
        let timestamp = lastSync.value as? String
        XCTAssertNotNil(timestamp)
        XCTAssertNotEqual(timestamp, "Not yet")
        XCTAssertTrue(app.staticTexts["Items"].exists)
        XCTAssertTrue(app.staticTexts["Tags"].exists)
        let cursor = app.descendants(matching: .any)["syncCursor"]
        XCTAssertEqual(cursor.label, "Sync cursor")
        XCTAssertEqual(cursor.value as? String, "Saved")
        XCTAssertTrue(app.staticTexts["App version"].exists)
        XCTAssertFalse(app.staticTexts["Pages in last sync"].exists)
    }
    func testFeedOffersReconnectAndKeepsCachedItemsVisible() {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-fixtures", "--ui-needs-reconnect"]
        app.launch()
        let reconnect = app.buttons["reconnectNow"]
        XCTAssertTrue(reconnect.waitForExistence(timeout: 15))
        XCTAssertTrue(reconnect.isEnabled)
        XCTAssertTrue(app.staticTexts["Your connection needs a new sign-in."].exists)
        XCTAssertTrue(app.buttons["open-item-one"].exists)
    }
    func testChannelNameAndDomainAndFullDetailsAreAvailableOffline() {
        let app = launch(offline: true)
        let fullName = "Field Notes from the Coast and the Inland Valleys"
        let domain = "ui-tests.invalid"
        let switcher = app.buttons["instanceSwitcher"]
        XCTAssertEqual(switcher.value as? String, fullName)
        switcher.tap()
        XCTAssertTrue(app.navigationBars["Your instances"].waitForExistence(timeout: 5))
        let instance = app.buttons.matching(NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@", fullName, domain)).firstMatch
        XCTAssertTrue(instance.exists)
        app.buttons["Done"].tap()
        app.tabBars.buttons["Settings"].tap()
        let channel = app.buttons["channelDetails"]
        XCTAssertTrue(channel.waitForExistence(timeout: 5))
        XCTAssertTrue(channel.label.contains(fullName))
        XCTAssertTrue(channel.label.contains(domain))
        channel.tap()
        let title = app.staticTexts["fullChannelName"]
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        XCTAssertEqual(title.label, fullName)
        XCTAssertEqual(app.staticTexts["fullChannelDescription"].label, "A collection of field observations, reading notes, and small discoveries.")
        app.buttons["Done"].tap()
        XCTAssertTrue(channel.waitForExistence(timeout: 5))
    }
}
