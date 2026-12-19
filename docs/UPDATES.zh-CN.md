# 软件更新

Xcode 主应用集成 Sparkle 2.10.1。设置 → 软件更新提供当前版本、手动检查、自动检查、自动下载并安装、上次检查与错误提示。默认每天自动检查，自动下载安装默认关闭；开关即时保存。

更新源为 `https://raw.githubusercontent.com/Mooyumm/Eagcraft/main/updates/appcast.xml`。仅使用 Sparkle 校验通过的 Ed25519 签名包，解压之前验证签名。更新替换应用包，素材目录、索引、偏好与钥匙串留在原处。网络失败后可以手动重试。

当前源码为灵感库 1.4（构建 14），主程序和 Safari 扩展使用相同版本。[GitHub Releases](https://github.com/Mooyumm/Eagcraft/releases/tag/v1.4.0) 提供手动安装包和源码，自动更新源仍为空。旧版 1.3（构建 12）安装包未集成更新器，需手动安装新构建。GitHub 上的 `v0.1.0-preview` 安装包不能用作 1.4 更新包。

## 维护发布

1. 每次发布递增主 App 和 Safari Extension 的 `CURRENT_PROJECT_VERSION`，保证主 App 的值大于此前 feed 内所有构建号。发布版本使用 Developer ID 签名和公证；Debug 的 library-validation 例外仅用于本地临时签名，不用于正式发行。
2. 签名私钥在 macOS 登录钥匙串，Sparkle account 为 `com.mooyumm.Eagcraft.sparkle`。仓库仅存公钥。妥善备份私钥，不能生成新私钥后直接替换已有公钥。
3. 从 Xcode 的 Sparkle package artifacts 或官方 Sparkle 2.10.1 发行包取得 `bin` 工具目录。打包时保留 symlink 和权限：

   ```sh
   SPARKLE_BIN=/path/to/Sparkle/bin bash scripts/prepare-update.sh \
     /path/to/InspirationLibrary.app v1.4-build14 /tmp/eagcraft-build14
   ```

   脚本校验 bundle ID、构建号、签名公钥与应用代码签名，生成 zip、签名 appcast 和校验和；不会自动发布。
4. 把 zip 和校验和上传到对应的 GitHub Release。确认下载 URL 可访问、文件大小及 SHA-256 一致后，检查新 appcast 的版本、最低 macOS、下载 URL、`sparkle:edSignature`。再将生成的 appcast 替换 `updates/appcast.xml` 并提交到 `main`。不要手工编造签名，也不要把私钥或个人素材上传。
5. 用隔离测试库验证旧构建发现新版、下载、签名校验、重启与构建号变化。正式发布前还要验证最低支持系统；失败或取消不得删除素材。

SwiftPM 命令行入口只用于开发与测试，不捆绑 Sparkle；设置页会说明该运行方式不支持更新。完整更新功能需要 Xcode app bundle。

## AI 标签

默认规则侧重画风和构图，两者合计占大多数；其余补充配色、光影、质感，纯主体名词最多一个。只依据图像可见特征，不猜测画派、艺术家或年代。仅旧版默认提示词与空值自动迁移，用户自定义提示词保留。存量已完成的标签不自动重跑，重新识别或新素材识别使用当前规则。
