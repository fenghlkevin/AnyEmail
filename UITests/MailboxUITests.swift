import XCTest

final class MailboxUITests: XCTestCase {
  @MainActor private func capture(_ name: String) {
    let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
  }

  @MainActor func testFoldersAndReply() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchEnvironment["ANYEMAIL_UI_TEST"] = "1"
    app.launch()
    let menu = app.buttons["显示邮箱文件夹"]
    XCTAssertTrue(menu.waitForExistence(timeout: 10))
    menu.tap()
    let all = app.buttons["全部账号"]
    let work = app.buttons["公司邮箱"]
    let inbox = app.buttons["folder-all-全部收件箱"]
    XCTAssertTrue(inbox.waitForExistence(timeout: 3))
    XCTAssertTrue(inbox.isSelected)
    XCTAssertEqual(all.value as? String, "已展开")
    for label in ["公司邮箱", "个人邮箱", "订阅邮箱"] {
      XCTAssertEqual(app.buttons[label].value as? String, "已收起")
    }
    capture("AllAccounts")
    all.tap()
    XCTAssertFalse(inbox.exists)
    work.tap()
    let workInbox = app.buttons.matching(NSPredicate(format: "identifier ENDSWITH %@", "-收件箱"))
      .firstMatch
    XCTAssertTrue(workInbox.waitForExistence(timeout: 3))
    for title in ["星标邮件", "草稿箱", "已发送", "已归档", "已删除"] {
      XCTAssertTrue(
        app.buttons.matching(NSPredicate(format: "identifier ENDSWITH %@", "-" + title)).firstMatch
          .exists)
    }
    capture("WorkAccount")
    workInbox.tap()
    let letter = app.buttons.matching(
      NSPredicate(format: "identifier BEGINSWITH 'mail-' AND label CONTAINS '京都初雪'")
    ).firstMatch
    XCTAssertTrue(letter.waitForExistence(timeout: 3))
    XCTAssertFalse(
      app.buttons.matching(NSPredicate(format: "label CONTAINS '安吉徒步'")).firstMatch.exists)
    letter.tap()
    let reply = app.buttons["回复"].firstMatch
    XCTAssertTrue(reply.waitForExistence(timeout: 3))
    capture("Reading")
    reply.tap()
    let account = app.buttons["切换发件账号"].firstMatch
    XCTAssertTrue(account.waitForExistence(timeout: 3))
    XCTAssertEqual(account.value as? String, "zhou@studio.example")
    XCTAssertEqual(app.textFields["收件人"].value as? String, "xia@example.com")
    XCTAssertTrue((app.textViews.firstMatch.value as? String)?.contains("京都系列") == true)
    app.buttons["关闭"].firstMatch.tap()
    if app.frame.width >= 665 {
      XCTAssertTrue(app.buttons["专注阅读"].waitForExistence(timeout: 3))
      let grip = app.descendants(matching: .any)["调整邮件列表宽度"].firstMatch
      XCTAssertTrue(grip.waitForExistence(timeout: 3))
      grip.doubleTap()
      let width = letter.frame.width
      let point = grip.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
      point.press(forDuration: 0.25, thenDragTo: point.withOffset(CGVector(dx: 55, dy: 0)))
      XCTAssertGreaterThan(letter.frame.width, width + 15)
      grip.doubleTap()
      letter.doubleTap()
      XCTAssertTrue(app.buttons["退出专注"].waitForExistence(timeout: 3))
      app.buttons["退出专注"].tap()
      XCTAssertTrue(letter.waitForExistence(timeout: 3))
    }
    app.buttons["回复全部"].firstMatch.tap()
    XCTAssertTrue(app.textFields["抄送"].waitForExistence(timeout: 3))
    XCTAssertEqual(app.textFields["收件人"].value as? String, "xia@example.com")
    app.buttons["关闭"].firstMatch.tap()
    let back = app.buttons["返回列表"]
    if back.exists { back.tap() }
    menu.tap()
    XCTAssertTrue(workInbox.isSelected)
    all.tap()
    inbox.tap()
    let personal = app.buttons.matching(
      NSPredicate(format: "identifier BEGINSWITH 'mail-' AND label CONTAINS '安吉徒步'")
    ).firstMatch
    XCTAssertTrue(personal.waitForExistence(timeout: 3))
  }

  @MainActor func testLocalSyncSettings() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchEnvironment["ANYEMAIL_UI_TEST"] = "1"
    app.launch()
    XCTAssertTrue(app.buttons["显示邮箱文件夹"].waitForExistence(timeout: 10))
    app.buttons["显示邮箱文件夹"].tap()
    app.buttons["管理账号"].tap()
    XCTAssertTrue(app.segmentedControls.buttons["同步"].firstMatch.waitForExistence(timeout: 5))
    capture("Accounts")
    app.segmentedControls.buttons["同步"].firstMatch.tap()
    let toggle = app.switches["cloud-switch"].firstMatch
    XCTAssertTrue(toggle.waitForExistence(timeout: 5))
    XCTAssertFalse(toggle.isEnabled)
    XCTAssertFalse(app.buttons["cloud-sync-now"].isEnabled)
    capture("SyncSettings")
    app.segmentedControls.buttons["签名"].firstMatch.tap()
    app.buttons["新建签名"].firstMatch.tap()
    XCTAssertTrue(app.buttons["返回"].firstMatch.waitForExistence(timeout: 3))
    app.buttons["返回"].firstMatch.tap()
    app.segmentedControls.buttons["账号"].firstMatch.tap()
    app.buttons["添加邮箱"].firstMatch.tap()
    XCTAssertTrue(app.textFields["邮箱地址"].waitForExistence(timeout: 5))
    XCTAssertFalse(app.textFields["IMAP 端口"].exists)
    capture("NewAccount")
    app.descendants(matching: .any)["server-details"].firstMatch.tap()
    XCTAssertTrue(app.textFields["IMAP 端口"].waitForExistence(timeout: 5))
    XCTAssertEqual(app.textFields["IMAP 端口"].value as? String, "993")
    app.segmentedControls.buttons["POP3"].firstMatch.tap()
    XCTAssertTrue(app.textFields["POP3 端口"].waitForExistence(timeout: 5))
    XCTAssertEqual(app.textFields["POP3 端口"].value as? String, "995")
    XCTAssertEqual(app.textFields["SMTP 端口"].value as? String, "465")
    capture("ServerDetails")
    app.buttons["返回"].firstMatch.tap()
    XCTAssertTrue(app.buttons["添加邮箱"].waitForExistence(timeout: 3))
  }
}
