import XCTest

@MainActor
final class THLNTFSUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)"]
        app.launch()
        dismissSystemNotificationPromptIfNeeded()
        app.activate()
    }

    private func dismissSystemNotificationPromptIfNeeded() {
        let unc = XCUIApplication(bundleIdentifier: "com.apple.UserNotificationCenter")
        guard unc.exists else { return }
        let allowBtn = unc.buttons.matching(
            NSPredicate(format: "title IN {'允许', '好', '不允许', 'Allow', 'OK', \"Don't Allow\"}")
        ).firstMatch
        if allowBtn.waitForExistence(timeout: 2) {
            allowBtn.click()
        }
    }

    override func tearDownWithError() throws {
        app?.terminate()
    }

    private func waitMainWindow() -> XCUIElement {
        dismissSystemNotificationPromptIfNeeded()
        let win = app.windows.firstMatch
        XCTAssertTrue(win.waitForExistence(timeout: 10), "主管理窗口未能及时显示")
        dismissSystemNotificationPromptIfNeeded()
        return win
    }

    /// 1. 验证主窗口侧边栏原生列表选择、上下方向键键盘导航、搜索过滤及刷新稳定性
    func testSidebarKeyboardNavigationSearchAndRefresh() throws {
        let win = waitMainWindow()

        let titleEl = win.staticTexts["volume_detail_title"]
        XCTAssertTrue(titleEl.waitForExistence(timeout: 10), "右侧详情卷名标题缺失")

        // 统计左侧列表中的磁盘行（外置盘 + 内置盘至少 1 个）
        let rows = win.descendants(matching: .any).matching(
            NSPredicate(format: "identifier BEGINSWITH 'sidebar_row_'")
        )
        XCTAssertGreaterThanOrEqual(rows.count, 1, "侧边栏应至少展示 1 个真实磁盘")

        if rows.count >= 2 {
            // 先测试鼠标点击第二行、再点回第一行
            let firstTitle = titleEl.value as? String ?? titleEl.label
            let secondRow = rows.element(boundBy: 1)
            secondRow.click()
            let clickDeadline = Date().addingTimeInterval(3)
            var secondTitle = titleEl.value as? String ?? titleEl.label
            while secondTitle == firstTitle && Date() < clickDeadline {
                RunLoop.current.run(until: Date().addingTimeInterval(0.1))
                secondTitle = titleEl.value as? String ?? titleEl.label
            }
            XCTAssertNotEqual(secondTitle, firstTitle, "点击侧边栏第二行后详情页应切换")

            // 点回第一行并确认详情页切回，再测试向下/向上方向键键盘导航
            rows.element(boundBy: 0).click()
            let backClickDeadline = Date().addingTimeInterval(3)
            while (titleEl.value as? String ?? titleEl.label) != firstTitle && Date() < backClickDeadline {
                RunLoop.current.run(until: Date().addingTimeInterval(0.1))
            }
            XCTAssertEqual(titleEl.value as? String ?? titleEl.label, firstTitle, "点击首行后详情页应恢复首盘")

            // 按下方向键直接通过焦点控件切换下一磁盘，再按上方向键返回首盘
            let targetControl = win.outlines.firstMatch.exists ? win.outlines.firstMatch : rows.element(boundBy: 0)
            targetControl.typeKey(.downArrow, modifierFlags: [])
            let keyDeadline = Date().addingTimeInterval(4.0)
            var afterDownTitle = titleEl.value as? String ?? titleEl.label
            while afterDownTitle == firstTitle && Date() < keyDeadline {
                RunLoop.current.run(until: Date().addingTimeInterval(0.1))
                afterDownTitle = titleEl.value as? String ?? titleEl.label
            }
            XCTAssertNotEqual(afterDownTitle, firstTitle, "按下方向键后详情页应切换到下一磁盘")

            targetControl.typeKey(.upArrow, modifierFlags: [])
            let upDeadline = Date().addingTimeInterval(4.0)
            var backTitle = titleEl.value as? String ?? titleEl.label
            while backTitle != firstTitle && Date() < upDeadline {
                RunLoop.current.run(until: Date().addingTimeInterval(0.1))
                backTitle = titleEl.value as? String ?? titleEl.label
            }
            XCTAssertEqual(backTitle, firstTitle, "按上方向键应切回原磁盘")
        }

        // 测试搜索框过滤与清除按钮
        let searchField = win.textFields["sidebar_search_field"]
        XCTAssertTrue(searchField.waitForExistence(timeout: 3), "侧边栏搜索框不存在")
        searchField.click()
        searchField.typeText("disk")
        XCTAssertGreaterThanOrEqual(rows.count, 1, "搜索 'disk' 后应能匹配至少一个设备")

        let clearBtn = win.buttons["sidebar_search_clear"]
        if clearBtn.exists {
            clearBtn.click()
        } else {
            searchField.typeKey("a", modifierFlags: .command)
            searchField.typeKey(.delete, modifierFlags: [])
        }

        // 点击刷新按钮确保主界面无崩溃并保持就绪
        let refreshBtn = win.buttons["sidebar_refresh_button"]
        XCTAssertTrue(refreshBtn.exists)
        refreshBtn.click()
        XCTAssertTrue(titleEl.waitForExistence(timeout: 5))
    }

    /// 2. 非破坏性验证卷标重命名模态窗（空值/超 32 字符/非法字符校验）及安全取消
    func testRenameVolumeSheetValidationWithoutMutatingDisk() throws {
        let win = waitMainWindow()

        // 查找已挂载且非只读的 NTFS 盘（例如 Win10），仅验证弹窗校验逻辑不实际提交重命名
        let renameBtn = win.buttons["volume_rename_button"]
        XCTAssertTrue(renameBtn.waitForExistence(timeout: 8))
        guard renameBtn.isEnabled else {
            throw XCTSkip("当前未挂载可写外置 NTFS 卷，跳过重命名表单输入校验")
        }

        let originalTitle = win.staticTexts["volume_detail_title"].value as? String
            ?? win.staticTexts["volume_detail_title"].label

        renameBtn.click()

        let textField = app.textFields["rename_text_field"]
        XCTAssertTrue(textField.waitForExistence(timeout: 5), "重命名输入框未出现")
        let confirmBtn = app.buttons["rename_confirm_button"]
        XCTAssertTrue(confirmBtn.exists)

        // 2a. 清空与纯空格 -> 确认按钮应禁用
        textField.click()
        textField.typeKey("a", modifierFlags: .command)
        textField.typeText("   ")
        XCTAssertFalse(confirmBtn.isEnabled, "纯空格卷标应禁用确认重命名按钮")

        // 2b. 超过 32 字符 -> 显示字符计数及错误提示，且确认按钮禁用
        let tooLong = String(repeating: "A", count: 33)
        textField.typeKey("a", modifierFlags: .command)
        textField.typeText(tooLong)
        let charCount = app.staticTexts["rename_char_count"]
        XCTAssertTrue(charCount.exists)
        let countText = (charCount.value as? String ?? "") + " " + charCount.label
        XCTAssertTrue(countText.contains("33/32"), "字符计数应反映 33/32，实际为: \(countText)")
        XCTAssertTrue(app.staticTexts["rename_validation_error"].waitForExistence(timeout: 2), "超过 32 字符应显示校验错误")
        XCTAssertFalse(confirmBtn.isEnabled, "超过 32 字符应禁用确认按钮")

        // 2c. 包含禁止字符 '/' -> 显示校验错误且禁用确认按钮
        textField.typeKey("a", modifierFlags: .command)
        textField.typeText("Win/10")
        XCTAssertTrue(app.staticTexts["rename_validation_error"].waitForExistence(timeout: 2), "含 '/' 字符应显示校验错误")
        XCTAssertFalse(confirmBtn.isEnabled, "包含非法字符应禁用确认按钮")

        // 2d. 输入合法新名恢复确认按钮可用，随后点“取消”不实际改盘
        textField.typeKey("a", modifierFlags: .command)
        textField.typeText("Win10_Check")
        XCTAssertTrue(confirmBtn.isEnabled, "合法名称应恢复确认按钮可用状态")

        let cancelBtn = app.buttons["取消"]
        XCTAssertTrue(cancelBtn.exists)
        cancelBtn.click()

        XCTAssertFalse(textField.waitForExistence(timeout: 1), "点击取消后重命名弹窗应关闭")
        let afterTitle = win.staticTexts["volume_detail_title"].value as? String
            ?? win.staticTexts["volume_detail_title"].label
        XCTAssertEqual(afterTitle, originalTitle, "取消操作不得更改真实磁盘卷标")
    }

    /// 3. 验证偏好设置：32 MiB 块缓存、macOS 15.4+、三项联系方式入口与中英语言即时切换
    func testPreferencesTabsAndLiveLanguageSwitching() throws {
        let win = waitMainWindow()

        let settingsBtn = win.buttons["sidebar_settings_button"]
        XCTAssertTrue(settingsBtn.waitForExistence(timeout: 5))
        settingsBtn.click()

        // 等待包含偏好设置控件的窗口出现
        let langPicker = app.popUpButtons["语言切换选择器"]
        XCTAssertTrue(langPicker.waitForExistence(timeout: 8), "偏好设置-常规页语言切换选择器未出现")

        // 定位偏好设置窗口
        let prefsWin = app.windows.allElementsBoundByIndex.first { w in
            w.popUpButtons["语言切换选择器"].exists
        } ?? app.windows.element(boundBy: 1)

        // 3a. 切换到“驱动性能”检查 32 MiB 缓存标签
        let driverTab = prefsWin.descendants(matching: .any).matching(
            NSPredicate(format: "label CONTAINS '驱动' OR title CONTAINS '驱动' OR label CONTAINS 'Driver' OR title CONTAINS 'Driver'")
        ).firstMatch
        XCTAssertTrue(driverTab.waitForExistence(timeout: 3), "驱动性能选项卡未找到")
        driverTab.click()

        let cache32 = prefsWin.staticTexts["driver_metric_32 MiB"]
        XCTAssertTrue(cache32.waitForExistence(timeout: 3), "驱动性能页应展示 32 MiB LRU 块缓存")

        // 3b. 切换到“诊断与关于”验证 macOS 15.4+ 与官网/邮箱/Telegram 入口
        let aboutTab = prefsWin.descendants(matching: .any).matching(
            NSPredicate(format: "label CONTAINS '诊断' OR title CONTAINS '诊断' OR label CONTAINS 'About' OR title CONTAINS 'About'")
        ).firstMatch
        XCTAssertTrue(aboutTab.waitForExistence(timeout: 3), "诊断与关于选项卡未找到")
        aboutTab.click()

        let minOS = prefsWin.staticTexts["about_min_os"]
        XCTAssertTrue(minOS.waitForExistence(timeout: 3), "关于页应显示最低系统要求")
        let minOSText = (minOS.value as? String ?? "") + " " + minOS.label
        XCTAssertTrue(minOSText.contains("15.4+"), "最低系统要求应包含 15.4+，实际为: \(minOSText)")

        XCTAssertTrue(
            prefsWin.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'thltv.com' OR value CONTAINS 'thltv.com'")).firstMatch.exists,
            "关于页应显示官网与支持邮箱"
        )
        XCTAssertTrue(
            prefsWin.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'tanghulutvos' OR value CONTAINS 'tanghulutvos'")).firstMatch.exists,
            "关于页应显示 Telegram 频道入口"
        )

        // 3c. 切回“常规”测试实时切换英文后再切回“跟随系统 / System Default”
        let generalTab = prefsWin.descendants(matching: .any).matching(
            NSPredicate(format: "label == '常规' OR title == '常规' OR label == 'General' OR title == 'General'")
        ).firstMatch
        XCTAssertTrue(generalTab.waitForExistence(timeout: 3))
        generalTab.click()

        langPicker.click()
        let englishMenuItem = langPicker.menuItems.matching(
            NSPredicate(format: "title CONTAINS 'English' OR label CONTAINS 'English'")
        ).firstMatch
        XCTAssertTrue(englishMenuItem.waitForExistence(timeout: 3))
        englishMenuItem.click()

        let enAboutTab = prefsWin.descendants(matching: .any).matching(
            NSPredicate(format: "label CONTAINS 'Diagnostics & About' OR title CONTAINS 'Diagnostics & About'")
        ).firstMatch
        XCTAssertTrue(enAboutTab.waitForExistence(timeout: 5), "切换为 English 后选项卡应立即变为英文")

        // 精准匹配弹窗内的 “System Default” / “跟随系统”，避免误触顶部 Apple 菜单的 "System Information"
        langPicker.click()
        let systemMenuItem = langPicker.menuItems.matching(
            NSPredicate(format: "title == 'System Default' OR title == '跟随系统' OR label == 'System Default' OR label == '跟随系统'")
        ).firstMatch
        if systemMenuItem.waitForExistence(timeout: 2) {
            systemMenuItem.click()
        } else {
            app.typeKey(.escape, modifierFlags: [])
        }
    }

    /// 4. 验证菜单栏 Popover（兼容 FSKit 已就绪主视图与未开启扩展引导视图）及主窗口关闭后驻留与唤起
    func testMenuBarPopoverAndWindowReopenLifecycle() throws {
        let win = waitMainWindow()
        let mainSearchField = app.textFields["sidebar_search_field"]
        XCTAssertTrue(mainSearchField.waitForExistence(timeout: 5), "主窗口内应显示侧边栏搜索框")

        // 验证菜单栏图标存在并可点开弹出卡片（无论扩展是否开启均含“打开主管理窗口 / Open Main Window”按钮）
        let statusItem = app.statusItems.firstMatch
        XCTAssertTrue(statusItem.waitForExistence(timeout: 8), "菜单栏 StatusItem 未就绪")
        statusItem.click()

        let popoverDialog = app.dialogs.firstMatch
        let openMainInPopover = popoverDialog.descendants(matching: .any).matching(
            NSPredicate(
                format: "label CONTAINS '打开主管理窗口' OR label CONTAINS 'Open Main Window' OR title CONTAINS '打开主管理窗口' OR title CONTAINS 'Open Main Window'"
            )
        ).firstMatch
        if !popoverDialog.waitForExistence(timeout: 3) {
            statusItem.click()
        }
        XCTAssertTrue(
            popoverDialog.waitForExistence(timeout: 5) && openMainInPopover.waitForExistence(timeout: 5),
            "点击菜单栏图标后 Popover 卡片应展示“打开主管理窗口”按钮/链接，当前菜单弹窗树: \(app.dialogs.debugDescription)"
        )

        // 验证菜单栏卡片中不含任何旧版 microVM/NFS 字样
        let legacyText = popoverDialog.staticTexts.matching(
            NSPredicate(format: "label CONTAINS[c] 'microVM' OR value CONTAINS[c] 'microVM'")
        ).firstMatch
        XCTAssertFalse(legacyText.exists, "菜单栏弹窗不得残留旧版 microVM 文案")

        // 先按 ESC 收起菜单栏 Popover；若当前焦点在后台窗口则再点击一次菜单栏图标原生 toggle 收起
        app.typeKey(.escape, modifierFlags: [])
        if popoverDialog.waitForExistence(timeout: 1) {
            statusItem.click()
        }
        XCTAssertFalse(popoverDialog.waitForExistence(timeout: 3), "收起菜单栏图标后 Popover 应关闭")

        // 关闭当前主窗口（应隐藏主窗口并继续在菜单栏驻留，不退出进程）
        let closeBtn = win.buttons[XCUIIdentifierCloseWindow]
        XCTAssertTrue(closeBtn.exists)
        closeBtn.click()
        XCTAssertFalse(mainSearchField.waitForExistence(timeout: 3), "点击关闭按钮后主窗口应隐藏")
        let settleDeadline = Date().addingTimeInterval(2)
        while app.state == .runningForeground && Date() < settleDeadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
        XCTAssertTrue(
            app.state == .runningBackground || app.state == .runningForeground,
            "关闭主窗口后进程应保持菜单栏后台/活跃驻留，不应退出，实际 state=\(app.state.rawValue)"
        )

        // 重新点开菜单栏 Popover 并点击“打开主管理窗口”，验证主窗口恢复显示并回到前台激活状态
        statusItem.click()
        if !openMainInPopover.waitForExistence(timeout: 3) {
            statusItem.click()
        }
        XCTAssertTrue(openMainInPopover.waitForExistence(timeout: 5), "菜单栏弹窗中应有打开主管理窗口入口")
        openMainInPopover.click()
        XCTAssertTrue(mainSearchField.waitForExistence(timeout: 5), "点击后应重新显示主管理窗口")
        let fgDeadline = Date().addingTimeInterval(3.0)
        while app.state != .runningForeground && Date() < fgDeadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
        XCTAssertEqual(app.state, .runningForeground, "重新打开主窗口后应恢复前台激活状态")
    }
}
