import Foundation

/// THLNTFS v2.0 跨 Target 共享常量（主应用与 FSKit 扩展共用）
public enum AppConstants {
    public static let mainAppBundleId = "com.never88gone.thlntfs"
    public static let extensionBundleId = "com.never88gone.thlntfs.filesystem"
    public static let settingsKeyPrefix = "com.never88gone.thlntfs"
    public static let appGroupId = "group.com.never88gone.thlntfs"
    public static let deviceNamePattern = #"^disk\d+(?:s\d+)+$"#

    /// 验证设备名是否为合法分区标识符（例如 disk4s1，禁止整盘 disk0）
    public static func validateDevice(_ device: String) -> Bool {
        device.range(of: deviceNamePattern, options: .regularExpression) != nil
    }
}
