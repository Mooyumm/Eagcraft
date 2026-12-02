import SwiftUI
import Combine
#if canImport(Sparkle)
import Sparkle
#endif

/// Sparkle owns scheduling, persisted preferences, signature validation and installation.
/// The updater replaces the app bundle only; library data lives outside that bundle.
@MainActor
final class AppUpdateController: NSObject, ObservableObject {
    static let shared = AppUpdateController()
    @Published private(set) var isAvailable = false
    @Published private(set) var canCheck = false
    @Published private(set) var automaticChecks = false
    @Published private(set) var automaticDownloads = false
    @Published private(set) var lastCheck: Date?
    @Published private(set) var status = ""
    @Published private(set) var hasError = false

    var version: String {
        let info = Bundle.main.infoDictionary ?? [:]
        return "\(info["CFBundleShortVersionString"] as? String ?? "开发版")（构建 \(info["CFBundleVersion"] as? String ?? "—")）"
    }

    #if canImport(Sparkle)
    private var controller: SPUStandardUpdaterController!
    #endif

    private override init() {
        super.init()
        #if canImport(Sparkle)
        controller = SPUStandardUpdaterController(startingUpdater: false, updaterDelegate: self, userDriverDelegate: nil)
        let updater = controller.updater
        updater.publisher(for: \.canCheckForUpdates).assign(to: &$canCheck)
        updater.publisher(for: \.automaticallyChecksForUpdates).assign(to: &$automaticChecks)
        updater.publisher(for: \.automaticallyDownloadsUpdates).assign(to: &$automaticDownloads)
        updater.publisher(for: \.lastUpdateCheckDate).assign(to: &$lastCheck)
        do {
            try updater.start()
            isAvailable = true
        } catch {
            hasError = true
            status = "更新服务未能启动：\(error.localizedDescription)"
        }
        #else
        status = "命令行开发版不支持自动更新，请使用 Xcode 构建的完整应用。"
        #endif
    }

    func checkForUpdates() {
        guard canCheck else { return }
        hasError = false
        status = "正在检查更新…"
        #if canImport(Sparkle)
        controller.checkForUpdates(nil)
        #endif
    }

    func setAutomaticChecks(_ enabled: Bool) {
        #if canImport(Sparkle)
        controller.updater.automaticallyChecksForUpdates = enabled
        #endif
    }

    func setAutomaticDownloads(_ enabled: Bool) {
        #if canImport(Sparkle)
        controller.updater.automaticallyDownloadsUpdates = enabled
        #endif
    }

    func restoreDefaults() {
        setAutomaticChecks(true)
        setAutomaticDownloads(false)
    }
}

#if canImport(Sparkle)
extension AppUpdateController: SPUUpdaterDelegate {
    func updater(_ updater: SPUUpdater, didFindValidUpdate item: SUAppcastItem) {
        hasError = false
        status = "发现新版本 \(item.displayVersionString)"
    }

    func updaterDidNotFindUpdate(_ updater: SPUUpdater) {
        hasError = false
        status = "暂时没有可安装的新版本"
    }

    func updater(_ updater: SPUUpdater, didAbortWithError error: Error) {
        // A successful check with no newer release is not a network/install failure.
        let underlying = error as NSError
        guard underlying.domain != SUSparkleErrorDomain || underlying.code != SUError.noUpdateError.rawValue else { return }
        hasError = true
        status = "更新未完成：\(error.localizedDescription)"
    }
}
#endif

struct SoftwareUpdateSettingsView: View {
    @ObservedObject private var updates = AppUpdateController.shared

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Text("软件更新").font(.system(size: 15, weight: .semibold))
                HStack {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("当前版本").font(.system(size: 12, weight: .medium))
                        Text(updates.version).font(.system(size: 12)).foregroundStyle(Color.eagleSecondary)
                    }
                    Spacer()
                    Button("检查更新", action: updates.checkForUpdates)
                        .buttonStyle(.borderedProminent)
                        .disabled(!updates.canCheck)
                }
                VStack(alignment: .leading, spacing: 14) {
                    Toggle("自动检查更新", isOn: Binding(get: { updates.automaticChecks }, set: updates.setAutomaticChecks))
                    Text("每天检查一次新版本，也可以随时手动检查。")
                        .font(.system(size: 11)).foregroundStyle(Color.eagleSecondary)
                    Divider()
                    Toggle("自动下载并安装更新", isOn: Binding(get: { updates.automaticDownloads }, set: updates.setAutomaticDownloads))
                        .disabled(!updates.automaticChecks)
                    Text("后台下载已签名的更新，在退出应用时安装；需要重启时会提示。关闭后可手动选择下载和安装。")
                        .font(.system(size: 11)).foregroundStyle(Color.eagleSecondary)
                }
                .disabled(!updates.isAvailable)
                .padding(14)
                .background(Color.eagleField, in: RoundedRectangle(cornerRadius: 9))
                if let date = updates.lastCheck {
                    Text("上次检查：\(date.formatted(date: .abbreviated, time: .shortened))")
                        .font(.system(size: 11)).foregroundStyle(Color.eagleSecondary)
                }
                if !updates.status.isEmpty {
                    Text(updates.status)
                        .font(.system(size: 12))
                        .foregroundStyle(updates.hasError ? Color.orange : Color.eagleSecondary)
                        .textSelection(.enabled)
                }
                Text("更新设置即时生效。更新会保留素材库、文件夹、标签和 AI 配置。")
                    .font(.system(size: 11)).foregroundStyle(Color.eagleSecondary)
                Link("查看版本记录", destination: URL(string: "https://github.com/Mooyumm/Eagcraft/releases")!)
                    .font(.system(size: 12))
            }
            .padding(24)
        }
    }
}
