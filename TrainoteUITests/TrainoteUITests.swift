import XCTest

final class TrainoteUITests: XCTestCase {
  private var app: XCUIApplication!

  override func setUpWithError() throws {
    continueAfterFailure = false
    app = XCUIApplication()
    app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN", "-appearance.language", "zh-Hans", "-ui-testing"]
    app.launch()
  }

  func testMainTabsAreAvailable() {
    XCTAssertTrue(app.tabBars.buttons["今日"].exists)
    XCTAssertTrue(app.tabBars.buttons["训练"].exists)
    XCTAssertTrue(app.tabBars.buttons["饮食"].exists)
    XCTAssertTrue(app.tabBars.buttons["趋势"].exists)
    XCTAssertTrue(app.tabBars.buttons["恢复"].exists)
    XCTAssertEqual(app.tabBars.buttons.count, 5)
    XCTAssertTrue(app.buttons["today.library"].exists)
  }

  func testCanStartBlankWorkoutAndResumeIt() {
    startBlankWorkout()
    XCTAssertTrue(app.navigationBars["进行中"].waitForExistence(timeout: 5))
  }

  func testExerciseSampleCanPauseAndPlayAndOtherExercisesKeepInstructions() {
    app.buttons["today.library"].tap()
    replaceText(in: app.searchFields.firstMatch, with: "push-up")
    app.searchFields.firstMatch.typeText("\n")
    let sample = app.buttons["exerciseLibrary.item.0662"]
    // Variations precede the ordinary push-up in the bundled catalog; List is lazy.
    for _ in 0..<12 where !sample.exists || !sample.isHittable { app.swipeUp() }
    XCTAssertTrue(sample.waitForExistence(timeout: 5))
    sample.tap()
    let toggle = app.buttons["exerciseAnimation.toggle"]
    XCTAssertTrue(toggle.waitForExistence(timeout: 5))
    let ready = NSPredicate(format: "enabled == true")
    expectation(for: ready, evaluatedWith: toggle)
    waitForExpectations(timeout: 10)
    if toggle.value as? String == "播放中" { toggle.tap() }
    XCTAssertEqual(toggle.value as? String, "已暂停")
    toggle.tap()
    XCTAssertEqual(toggle.value as? String, "播放中")
    toggle.tap()
    XCTAssertEqual(toggle.value as? String, "已暂停")
    let screenshot = XCTAttachment(screenshot: app.screenshot())
    screenshot.name = "俯卧撑离线动态演示"
    screenshot.lifetime = .keepAlways
    add(screenshot)
    reveal(app.buttons["exercise.sources"])
    app.buttons["exercise.sources"].tap()
    XCTAssertTrue(app.navigationBars["帮助与说明"].waitForExistence(timeout: 3))
    app.navigationBars.buttons.element(boundBy: 0).tap()
    XCTAssertTrue(app.navigationBars["动作详情"].waitForExistence(timeout: 3))
    app.navigationBars.buttons.element(boundBy: 0).tap()
    XCTAssertTrue(toggle.waitForNonExistence(timeout: 5))
    XCTAssertTrue(app.navigationBars["动作详情"].waitForNonExistence(timeout: 3))
    let library = app.navigationBars["资料库"]
    let libraryList = app.collectionViews.firstMatch
    let libraryReady = XCTNSPredicateExpectation(
      predicate: NSPredicate { _, _ in
        guard library.exists, libraryList.exists else { return false }
        let screen = self.app.frame
        let navigationFrame = library.frame
        let listFrame = libraryList.frame
        // AX can round screen-edge coordinates by a fraction of a point.
        return screen.insetBy(dx: -1, dy: -1).contains(navigationFrame)
          && screen.insetBy(dx: -1, dy: -1).contains(listFrame)
          && navigationFrame.width >= screen.width * 0.9
          && listFrame.width >= screen.width * 0.9
      }, object: nil)
    let libraryResult = XCTWaiter.wait(for: [libraryReady], timeout: 5)
    if libraryResult != .completed {
      UITestTextInput.recordDiagnostics("Returning to library", field: app.searchFields.firstMatch, in: app)
    }
    XCTAssertEqual(libraryResult, .completed,
      "Returning from the sample must restore the full library before editing search")
    replaceText(in: app.searchFields.firstMatch, with: "3/4 sit-up")
    app.searchFields.firstMatch.typeText("\n")
    app.buttons["exerciseLibrary.item.0001"].tap()
    XCTAssertFalse(app.staticTexts["exerciseAnimation.notCollected"].exists)
    XCTAssertFalse(app.buttons["exerciseAnimation.toggle"].exists)
    XCTAssertTrue(app.staticTexts["分类"].exists)
    for _ in 0..<4 where !app.staticTexts["动作说明"].exists { app.swipeUp() }
    XCTAssertTrue(app.staticTexts["动作说明"].exists)
  }

  func testCatalogSearchUpdatesAndClearsInLibraryAndPicker() {
    app.buttons["today.library"].tap()
    let firstLibraryItem = app.buttons["exerciseLibrary.item.0001"]
    XCTAssertTrue(firstLibraryItem.waitForExistence(timeout: 5))
    let search = app.searchFields.firstMatch
    replaceText(in: search, with: "BÉNCH")
    XCTAssertTrue(app.buttons["exerciseLibrary.item.0025"].waitForExistence(timeout: 5))
    replaceText(in: search, with: "跑步")
    XCTAssertTrue(app.buttons["exerciseLibrary.item.0685"].waitForExistence(timeout: 5))
    XCTAssertFalse(app.buttons["exerciseLibrary.item.0025"].exists)
    // Use the actual clear control; typeText("") does not delete selected text.
    search.buttons.firstMatch.tap()
    XCTAssertTrue(firstLibraryItem.waitForExistence(timeout: 5))
    // The active system search UI covers the tab bar. Dismiss it before switching;
    // iOS versions expose this control as Close or Cancel in the system language.
    let closeSearch = app.buttons.matching(NSPredicate(
      format: "label IN {'关闭', '取消', 'Close', 'Cancel'}")).firstMatch
    XCTAssertTrue(closeSearch.waitForExistence(timeout: 3))
    closeSearch.tap()
    XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5))
    startBlankWorkout()
    app.buttons["workout.addExercise"].tap()
    XCTAssertTrue(app.buttons["exercisePicker.item.0001"].waitForExistence(timeout: 5))
    replaceText(in: app.searchFields.firstMatch, with: "bench")
    let bench = app.buttons["exercisePicker.item.0025"]
    XCTAssertTrue(bench.waitForExistence(timeout: 5))
    bench.tap()
    XCTAssertTrue(app.navigationBars["进行中"].waitForExistence(timeout: 5))
    XCTAssertTrue(app.textFields.matching(NSPredicate(
      format: "identifier BEGINSWITH 'strengthSet.weight.'")).firstMatch.exists)
  }

  func testCanCompleteStrengthWorkout() {
    startBlankWorkout()
    app.buttons["workout.addExercise"].tap()
    app.buttons["exercisePicker.item.0001"].tap()
    XCTAssertFalse(app.textFields["cardio.duration"].exists)
    app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'strengthSet.complete.'"))
      .firstMatch.tap()
    app.buttons["workout.finish"].tap()

    XCTAssertTrue(app.staticTexts["已完成"].waitForExistence(timeout: 3))
    XCTAssertFalse(app.buttons["training.startBlank"].waitForExistence(timeout: 2))
  }

  func testCanCompleteCardioWorkout() {
    startBlankWorkout()
    app.buttons["workout.addExercise"].tap()
    replaceText(in: app.searchFields.firstMatch, with: "跑步")
    app.buttons["exercisePicker.item.0685"].tap()
    XCTAssertFalse(
      app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'strengthSet.complete.'"))
        .firstMatch.exists
    )
    replaceText(in: app.textFields["cardio.duration"], with: "10")
    app.buttons["workout.finish"].tap()

    XCTAssertTrue(app.staticTexts["已完成"].waitForExistence(timeout: 3))
  }

  func testCanCreateAndStartRoutine() {
    app.tabBars.buttons["今日"].tap()
    app.buttons["today.library"].tap()
    app.buttons["训练模板"].tap()
    app.buttons["routine.create"].tap()
    app.buttons["routine.addExercise"].tap()
    app.buttons["exercisePicker.item.0001"].tap()
    app.buttons["routine.save"].tap()

    let edit = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'routine.edit.'"))
      .firstMatch
    XCTAssertTrue(edit.waitForExistence(timeout: 3))
    edit.tap()
    XCTAssertTrue(app.navigationBars["编辑训练模板"].waitForExistence(timeout: 3))
    app.buttons["routine.save"].tap()
    let start = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'routine.start.'"))
      .firstMatch
    XCTAssertTrue(start.waitForExistence(timeout: 3))
    start.tap()

    XCTAssertTrue(app.navigationBars["进行中"].waitForExistence(timeout: 5))
    app.navigationBars.buttons.element(boundBy: 0).tap()
    XCTAssertTrue(app.buttons["routine.continueWorkout"].waitForExistence(timeout: 3))
    XCTAssertFalse(start.isEnabled)
    app.buttons["routine.continueWorkout"].tap()
    XCTAssertTrue(app.navigationBars["进行中"].waitForExistence(timeout: 3))
  }

  func testFoodEntryCanBeAddedEditedAndDeleted() {
    openDirectFoodEditor()
    replaceText(in: app.textFields["nutrition.entry.name"], with: "测试早餐")
    replaceText(in: app.textFields["nutrition.entry.perUnit.calories"], with: "650")
    app.buttons["nutrition.entry.save"].tap()

    let row = app.buttons.matching(NSPredicate(format: "label CONTAINS '测试早餐'"))
      .firstMatch
    XCTAssertTrue(row.waitForExistence(timeout: 3))
    revealFoodRow(row)
    row.tap()
    XCTAssertTrue(app.navigationBars["编辑饮食"].waitForExistence(timeout: 5))
    replaceText(in: app.textFields["nutrition.entry.name"], with: "测试早午餐")
    app.buttons["nutrition.entry.save"].tap()

    let editedRow = app.buttons.matching(NSPredicate(format: "label CONTAINS '测试早午餐'"))
      .firstMatch
    XCTAssertTrue(editedRow.waitForExistence(timeout: 3))
    revealFoodRow(editedRow)
    editedRow.swipeLeft()
    app.buttons["删除"].tap()
    app.alerts.buttons["删除"].tap()
    XCTAssertFalse(editedRow.exists)
  }

  func testCommonFoodCanBeReused() {
    openDirectFoodEditor()
    replaceText(in: app.textFields["nutrition.entry.name"], with: "测试香蕉")
    replaceText(in: app.textFields["nutrition.entry.perUnit.calories"], with: "650")
    let savePreset = app.switches["nutrition.entry.savePreset"]
    reveal(savePreset)
    savePreset.coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: 0.5)).tap()
    XCTAssertEqual(savePreset.value as? String, "1")
    app.buttons["nutrition.entry.save"].tap()

    app.buttons["nutrition.add"].tap()
    app.buttons["nutrition.entry.sources"].tap()
    app.buttons["nutrition.add.preset"].tap()
    app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'foodPreset.log.'"))
      .firstMatch.tap()
    reveal(app.buttons["nutrition.preset.log"])
    app.buttons["nutrition.preset.log"].tap()
    XCTAssertTrue(app.navigationBars["记录常用食物"].waitForNonExistence(timeout: 5))
    let rows = app.buttons.matching(NSPredicate(format: "label CONTAINS '测试香蕉'"))
    // Materialize both saved rows below the summary before checking the List's count.
    for _ in 0..<4 where rows.count < 2 { app.swipeUp() }
    let updated = XCTNSPredicateExpectation(
      predicate: NSPredicate { _, _ in rows.count == 2 }, object: nil)
    XCTAssertEqual(XCTWaiter.wait(for: [updated], timeout: 5), .completed)
    XCTAssertEqual(rows.count, 2)

    app.buttons["nutrition.add"].tap()
    replaceText(in: app.textFields["nutrition.entry.name"], with: "保留的草稿")
    app.buttons["nutrition.entry.sources"].tap()
    app.buttons["nutrition.add.preset"].tap()
    app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'foodPreset.log.'"))
      .firstMatch.tap()
    reveal(app.buttons["nutrition.preset.log"])
    app.buttons["nutrition.preset.log"].tap()
    XCTAssertTrue(app.staticTexts["nutrition.entry.draftRetained"].waitForExistence(timeout: 3))
    XCTAssertEqual(app.textFields["nutrition.entry.name"].value as? String, "保留的草稿")
    app.navigationBars.buttons["取消"].tap()
    app.alerts.buttons["放弃草稿"].tap()
    for _ in 0..<4 where rows.count < 3 { app.swipeUp() }
    XCTAssertEqual(rows.count, 3)
    XCTAssertFalse(app.buttons.matching(NSPredicate(format: "label CONTAINS '保留的草稿'")).firstMatch.exists)
  }

  func testPersistentDataSurvivesRelaunch() {
    app.terminate()
    app = XCUIApplication()
    app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN", "-appearance.language", "zh-Hans", "-ui-testing-persistent"]
    app.launch()
    // Persistent launches use the real notice store, including its first-launch gate.
    let agree = app.buttons["notice.agree"]
    if agree.waitForExistence(timeout: 3) { agree.tap() }
    XCTAssertTrue(app.tabBars.buttons["饮食"].waitForExistence(timeout: 5))
    let uniqueName = "重启记录-\(UUID().uuidString.prefix(8))"

    openDirectFoodEditor()
    replaceText(in: app.textFields["nutrition.entry.name"], with: uniqueName)
    replaceText(in: app.textFields["nutrition.entry.perUnit.calories"], with: "650")
    app.buttons["nutrition.entry.save"].tap()
    app.terminate()
    app.launch()
    XCTAssertTrue(app.tabBars.buttons["饮食"].waitForExistence(timeout: 5))
    XCTAssertFalse(app.buttons["notice.agree"].exists)
    app.tabBars.buttons["饮食"].tap()

    XCTAssertTrue(
      app.buttons.matching(NSPredicate(format: "label CONTAINS %@", uniqueName)).firstMatch
        .waitForExistence(timeout: 3)
    )
  }

  func testSettingsCanOpenNutritionGoal() {
    app.buttons["today.settings"].tap()
    XCTAssertTrue(app.navigationBars["设置"].waitForExistence(timeout: 3))
    app.buttons["每日营养目标"].tap()
    XCTAssertTrue(app.navigationBars["营养目标"].waitForExistence(timeout: 3))
    XCTAssertTrue(app.buttons["goal.save"].exists)
    app.buttons["goal.save"].tap()
    XCTAssertTrue(app.buttons["已保存"].exists)
  }

  func testAboutShowsPrivacyAndSupportLinks() {
    app.buttons["today.settings"].tap()
    XCTAssertTrue(app.navigationBars["设置"].waitForExistence(timeout: 3))
    for identifier in ["settings.privacyPolicy", "settings.supportWebsite"] {
      let link = app.descendants(matching: .any)[identifier]
      XCTAssertTrue(link.waitForExistence(timeout: 3))
      XCTAssertTrue(link.isHittable)
    }
    reveal(app.buttons["Trainote 与数据来源"])
    app.buttons["Trainote 与数据来源"].tap()

    XCTAssertTrue(app.navigationBars["帮助与说明"].waitForExistence(timeout: 3))
    XCTAssertTrue(app.buttons["help.license.THIRD_PARTY_NOTICES"].exists)
  }

  private func startBlankWorkout() {
    app.tabBars.buttons["训练"].tap()
    app.buttons["training.start"].tap()
    app.buttons["training.startBlank"].tap()
  }

  private func openDirectFoodEditor() {
    app.tabBars.buttons["饮食"].tap()
    app.buttons["nutrition.add"].tap()
    XCTAssertTrue(app.buttons["nutrition.entry.save"].waitForExistence(timeout: 3))
  }

  private func revealFoodRow(_ row: XCUIElement) {
    // XCTest's implicit scroll can finish after its tap coordinates were computed.
    // Materialize the complete row above the floating tab bar before any gesture.
    for _ in 0..<4 {
      if row.isHittable && row.frame.maxY < app.tabBars.firstMatch.frame.minY - 8 { break }
      app.swipeUp()
    }
    XCTAssertTrue(row.isHittable)
    XCTAssertLessThan(row.frame.maxY, app.tabBars.firstMatch.frame.minY - 8)
  }

  private func reveal(_ element: XCUIElement) {
    for _ in 0..<8 {
      if element.exists && element.isHittable { return }
      app.swipeUp()
    }
  }

  private func replaceText(in field: XCUIElement, with value: String) {
    UITestTextInput.replace(field, with: value, in: app)
  }
}

enum UITestTextInput {
  static func recordDiagnostics(_ context: String, field: XCUIElement, in app: XCUIApplication) {
    XCTContext.runActivity(named: context) { activity in
      let observations = """
        app: \(app.frame)
        field: exists=\(field.exists), enabled=\(field.isEnabled), hittable=\(field.isHittable), frame=\(field.frame)
        viewport: \(inputViewport(for: field, in: app))
        navigation: \(app.navigationBars.allElementsBoundByIndex.map { "\($0.identifier): \($0.frame)" })
        tabs: \(app.tabBars.allElementsBoundByIndex.map { "\($0.identifier): \($0.frame), hittable=\($0.isHittable)" })
        keyboards: \(app.keyboards.allElementsBoundByIndex.map { "\($0.frame), hittable=\($0.isHittable)" })
        lists: \(app.collectionViews.allElementsBoundByIndex.map { "\($0.frame)" })
        \(app.debugDescription)
        """
      let trace = XCTAttachment(string: observations)
      trace.lifetime = .keepAlways
      activity.add(trace)
      let screenshot = XCTAttachment(screenshot: app.screenshot())
      screenshot.lifetime = .keepAlways
      activity.add(screenshot)
    }
  }

  private static func inputViewport(for field: XCUIElement, in app: XCUIApplication) -> CGRect {
    inputViewport(isSearch: field.elementType == .searchField, screen: app.frame, in: app)
  }

  private static func inputViewport(isSearch: Bool, screen: CGRect, in app: XCUIApplication) -> CGRect {
    var viewport = screen.insetBy(dx: 8, dy: 8)
    if !isSearch, app.navigationBars.firstMatch.exists {
      viewport.origin.y = max(viewport.minY, app.navigationBars.firstMatch.frame.maxY)
    }
    let bottom: CGFloat
    if app.keyboards.firstMatch.exists {
      bottom = app.keyboards.firstMatch.frame.minY - (isSearch ? 0 : 80)
    } else if !isSearch, app.tabBars.firstMatch.exists {
      bottom = app.tabBars.firstMatch.frame.minY - 8
    } else {
      bottom = screen.maxY - 8
    }
    viewport.size.height = max(0, bottom - viewport.minY)
    return viewport
  }

  private static func focus(_ field: XCUIElement, in app: XCUIApplication) -> Bool {
    // Keep XCTest's normal path intact. Geometry polling is only an AX fallback.
    if field.isHittable {
      field.tap()
      return true
    }
    let screen = app.frame
    let isSearch = field.elementType == .searchField
    var viewport = inputViewport(isSearch: isSearch, screen: screen, in: app)
    // Scroll only an offscreen form row. AX hittability can remain false for a fully
    // visible SwiftUI input; blindly swiping in that case moves the correct target away.
    for _ in 0..<4 {
      let frame = field.frame
      guard !frame.isEmpty, !isSearch else { break }
      if frame.maxY > viewport.maxY { app.swipeUp() }
      else if frame.minY < viewport.minY { app.swipeDown() }
      else { break }
      viewport = inputViewport(isSearch: isSearch, screen: screen, in: app)
      if field.isHittable {
        field.tap()
        return true
      }
    }
    var previousFrame: CGRect? = field.frame
    var stableSince = Date()
    let visible = XCTNSPredicateExpectation(
      predicate: NSPredicate { _, _ in
        // AX queries can be slow on CI. Poll only the target frame, using the
        // viewport snapshot above, so two observations fit the existing timeout.
        let frame = field.frame
        guard !frame.isEmpty, viewport.contains(frame) else {
          previousFrame = nil
          return false
        }
        if previousFrame != frame {
          previousFrame = frame
          stableSince = Date()
          return false
        }
        return Date().timeIntervalSince(stableSince) >= 0.5
      }, object: nil)
    guard XCTWaiter.wait(for: [visible], timeout: 5) == .completed else {
      recordDiagnostics("Input is not fully visible and stationary", field: field, in: app)
      XCTFail("Input field must be fully visible and stationary: \(field.identifier), \(field.frame)")
      return false
    }
    let currentScreen = app.frame
    let currentViewport = inputViewport(isSearch: isSearch, screen: currentScreen, in: app)
    let frame = field.frame
    guard field.isEnabled, frame == previousFrame, currentViewport.contains(frame) else {
      recordDiagnostics("Input moved before focus", field: field, in: app)
      XCTFail("Input field moved before focus: \(field.identifier)")
      return false
    }
    if field.isHittable {
      field.tap()
    } else {
      // Use only the observed, fully visible frame. Keyboard appearance and exact
      // read-back below still prove that this specific input acquired the responder.
      app.coordinate(withNormalizedOffset: .zero)
        .withOffset(CGVector(dx: frame.midX - currentScreen.minX, dy: frame.midY - currentScreen.minY)).tap()
    }
    return true
  }

  static func replace(_ field: XCUIElement, with value: String, in app: XCUIApplication) {
    XCTAssertTrue(field.waitForExistence(timeout: 3))
    guard focus(field, in: app) else { return }
    // hasFocus describes system focus, not the iOS text-input first responder.
    // Wait for the keyboard after a center tap; typeText and read-back verify the target.
    let keyboard = app.keyboards.firstMatch
    if !keyboard.waitForExistence(timeout: 3) {
      // Reopened searchable sheets can finish presenting before acquiring a text responder.
      // Reacquire the still-visible field once, then require the keyboard and exact read-back.
      guard focus(field, in: app) else { return }
    }
    guard keyboard.waitForExistence(timeout: 5) else {
      XCTFail("Keyboard did not appear for input: \(field.identifier)")
      return
    }
    // Search bars stay pinned beside the keyboard; scrolling their results cannot move the field.
    // Only form rows need to move above a keyboard accessory before text selection.
    if field.elementType != .searchField {
      var didScroll = false
      for _ in 0..<4 {
        let safeBottom = app.keyboards.firstMatch.frame.minY - 80
        if field.frame.maxY < safeBottom { break }
        let origin = app.coordinate(withNormalizedOffset: .zero)
        let start = origin.withOffset(CGVector(dx: app.frame.width * 0.15, dy: safeBottom - 20))
        let end = origin.withOffset(CGVector(dx: app.frame.width * 0.15, dy: safeBottom - 220))
        start.press(forDuration: 0.05, thenDragTo: end)
        didScroll = true
      }
      // A second tap on an already focused empty field opens AutoFill's editing menu.
      // Reacquire focus only when scrolling actually moved this form row.
      if didScroll && field.isHittable && field.frame.maxY < keyboard.frame.minY - 60 {
        field.tap()
      }
    }

    let current = field.value as? String ?? ""
    // Numeric SwiftUI fields can expose "0" as both their value and placeholder.
    // It is still a real bound value and must be selected before replacement.
    let hasNumericValue = Double(current.replacingOccurrences(of: ",", with: "")) != nil
    if !current.isEmpty && (current != field.placeholderValue || hasNumericValue) {
      field.press(forDuration: 1.1)
      let selectAll = app.buttons.matching(
        NSPredicate(format: "label IN {'Select All', '全选'}")
      ).firstMatch
      let menuSelectAll = app.menuItems.matching(
        NSPredicate(format: "label IN {'Select All', '全选'}")
      ).firstMatch
      let selection: XCUIElement
      if selectAll.waitForExistence(timeout: 2) {
        selection = selectAll
      } else if menuSelectAll.waitForExistence(timeout: 2) {
        selection = menuSelectAll
      } else {
        XCTFail("Select All is unavailable for nonempty field: \(field.identifier)")
        return
      }
      selection.tap()
      guard selection.waitForNonExistence(timeout: 5) else {
        XCTFail("Select All did not finish for field: \(field.identifier)")
        return
      }
    }

    // Preserve the selection by typing into the current responder. The exact
    // target field is still checked below after input has settled.
    app.typeText(value)
    if field.elementType == .searchField {
      // A searchable sheet can replace its AX search element while filtering. Query the
      // complete value afresh instead of polling a snapshot captured midway through typing.
      let entered = app.searchFields.matching(NSPredicate(format: "value == %@", value)).firstMatch
      XCTAssertTrue(entered.waitForExistence(timeout: 10), "Search input must equal: \(value)")
      return
    }
    var actual = field.value as? String ?? ""
    func matchesExpected(_ text: String) -> Bool {
      if let expected = Double(value),
        let observed = Double(text.replacingOccurrences(of: ",", with: ""))
      {
        return abs(observed - expected) <= 0.000_001
      }
      return text == value
    }
    if !matchesExpected(actual) {
      // Event synthesis can finish before the bound value/AX snapshot settles. Observe only:
      // never append a missing suffix, retype the phrase, or accept a prefix as success.
      let started = Date()
      var observations = ["0s: \(actual)"]
      let readBack = XCTNSPredicateExpectation(
        predicate: NSPredicate { _, _ in
          let observed = field.value as? String ?? ""
          if observed != actual && observations.count < 32 {
            observations.append("\(Date().timeIntervalSince(started))s: \(observed)")
          }
          actual = observed
          return matchesExpected(actual)
        }, object: nil)
      _ = XCTWaiter.wait(for: [readBack], timeout: 10)
      // The outer waiter can interrupt an in-flight AX query and leave its cached value empty.
      // Read independently after observation ends before asserting the field's current value.
      actual = field.value as? String ?? ""
      if !matchesExpected(actual) {
        XCTContext.runActivity(named: "Text input did not reach the expected value") { activity in
          let trace = XCTAttachment(
            string:
              "expected: \(value)\nactual: \(actual)\nobservations: \(observations)\nfield: \(field.identifier), \(field.frame), hittable=\(field.isHittable)\nkeyboard present: \(keyboard.exists)"
          )
          trace.lifetime = .keepAlways
          activity.add(trace)
          let screenshot = XCTAttachment(screenshot: app.screenshot())
          screenshot.lifetime = .keepAlways
          activity.add(screenshot)
        }
      }
    }
    if let expectedNumber = Double(value),
      let actualNumber = Double(actual.replacingOccurrences(of: ",", with: ""))
    {
      XCTAssertEqual(actualNumber, expectedNumber, accuracy: 0.000_001)
    } else {
      XCTAssertEqual(actual, value)
    }
    if app.buttons["收起键盘"].exists {
      app.buttons["收起键盘"].tap()
      XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5))
    } else if app.keyboards.count > 0 && app.buttons["完成"].exists,
      field.identifier.hasPrefix("nutrition.") || field.identifier.hasPrefix("foodPreset.")
        || field.identifier.hasPrefix("mealTemplate.")
    {
      app.buttons["完成"].firstMatch.tap()
      XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5))
    }
  }
}
