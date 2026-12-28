import Foundation

/// THLNTFS v2.0 跨 Target 共享常量（主应用与 FSKit 扩展共用）
public enum AppConstants {
    public static let mainAppBundleId = "com.never88gone.thlntfs"
    public static let extensionBundleId = "com.never88gone.thlntfs.filesystem"
    public static let settingsKeyPrefix = "com.never88gone.thlntfs"
    public static let appGroupId = "group.com.never88gone.thlntfs"
    public static let deviceNamePattern = #"^disk\d+(?:s\d+)+$"#
    public static let minimumMacOSVersion = "15.4"

    // 官方支持与联系方式统一配置
    public static let officialWebsiteURL = "https://www.thltv.com/"
    public static let supportEmail = "support@thltv.com"
    public static let supportMailtoURL = "mailto:support@thltv.com"
    public static let telegramChannelURL = "https://t.me/tanghulutvos"

    /// 验证设备名是否为合法分区标识符（例如 disk4s1，禁止整盘 disk0）
    public static func validateDevice(_ device: String) -> Bool {
        device.range(of: deviceNamePattern, options: .regularExpression) != nil
    }
}
