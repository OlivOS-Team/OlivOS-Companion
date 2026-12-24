# 数据与运行目录

应用启动时会先根据是否处于便携模式确定数据目录，之后实例、设置和 WebView2 都围绕该目录工作。实现见 `lib/core/app_paths.dart`。

## 目录

### Windows 安装版

- 实例列表：`%APPDATA%\com.olivosteam\olivos_companion\instances.json`
- 主题设置：`%APPDATA%\com.olivosteam\olivos_companion\settings.json`
- WebView2 profile：`%LOCALAPPDATA%\com.olivosteam\olivos_companion\WebView2`
- 自动登录密码：系统安全存储（Windows DPAPI），不写入 `instances.json`

WebView2 使用 `LocalAppData`，避免把可写 profile 放进只读的安装目录，也避免通过漫游配置同步。

### Windows 便携版

便携版由 exe 同目录的 `portable.flag` 识别：

- 实例与设置：`<exe 目录>\userdata\`
- WebView2 profile：`<exe 目录>\userdata\WebView2`
- 自动登录密码：仍然使用系统安全存储；Windows 上由 DPAPI 绑定当前用户
- 便携版不会执行旧 `SharedPreferences` 数据迁移

把便携目录复制到其他 Windows 用户或其他电脑后，密码需要重新输入。

### Android / iOS / macOS

数据由 `path_provider` 返回的应用支持目录管理；密码通过 `flutter_secure_storage` 使用各平台安全存储。

## 本地 OlivOS 实例目录

本地实例的源码、运行时、缓存与实例数据与上述小型配置分开存放，默认路径按平台惯例。桌面平台可在设置的本地实例路径项中覆盖（`settings.json` 的 `localStorage`：`sourcesDir`、`instancesDir`、`runtimeDir`、`cacheDir`），每实例创建时也可单独指定实例目录。Android 完整版将本地实例目录固定在应用私有数据目录的默认位置，设置弹窗与创建/导入对话框不提供目录修改入口，服务层也会忽略传入的自定义实例目录；旧版本已保存的目录覆盖与已有实例目录保持不变（仅禁止修改，不迁移、不清空）。

- **Windows 安装版**：`<安装目录>\userdata\olivos\`；安装器为 `{app}\userdata` 授予当前用户修改权限，升级时重新应用，卸载不删除数据。
- **Windows 便携版**：`<exe 目录>\userdata\olivos\`。
- **macOS**：`~/Library/Application Support/com.olivosteam.olivos_companion/olivos/`。
- **Linux**：`$XDG_DATA_HOME/com.olivosteam.olivos_companion/olivos/`（默认 `~/.local/share/...`）。
- **Android**：应用私有数据目录下的 `olivos/`。

默认子目录结构：`sources/<tag>/`（源码快照）、`runtimes/`（托管 Python 与 uv）、`cache/`（下载与包缓存）、`instances/<id>/`（`data/`、`venv/`、`logs/`）。

实例配置只持久化 `data/conf/config.json` 中的覆盖项；建立新实例时不再生成 `data/conf/basic.json`，每次启动都以当前运行版本内置的 OlivOS 默认配置为基线，WebUI 监听地址与端口遵循实例的 OlivOS 配置（`conf/basic.json` + `conf/config.json`，未配置时 OlivOS 默认使用 127.0.0.1:20480）；Companion 在启动前检查端口冲突，必要时修正并写回 `config.json`，语言同样写入实例 `config.json` 的 `system.language`（启动前同步）。已有实例目录中的 `data/conf/basic.json` 不会被自动修改或迁移，OlivOS 仍会读取它。

## 迁移行为

- 实例数据从旧版 `SharedPreferences`（`instances.v1`）迁移到 `instances.json`，仅在非便携模式首次读取时执行。
- 如果 `instances.json` 损坏，会尝试回退到旧 `SharedPreferences` 数据；回退失败则返回空列表，不会覆盖已有文件。
- 主题设置独立存放在 `settings.json`，与实例数据分开。
- WebView2 profile 位置由当前安装模式决定；切换安装版/便携版后，首次打开实例可能需要重新登录 OlivOS WebUI。

## 本地实例运行数据包

本地实例卡片菜单的「导出运行数据」会把实例 `data/` 下的核心运行数据打包为 `.zip`，根目录包含清单 `olivos-instance-data.json`（格式 `olivos-companion-instance-data`，版本 1，记录实例名、tag、运行方式等）。

- 包含：`conf/**`（排除 `conf/webui_auth.json`、`conf/webui_token.txt`）、`plugin/app/**`、`plugin/conf/**`、`plugin/data/**`、`data/**`（排除 `data/webui/listen.json`）。
- 不包含：`lib/**`、`logfile/**`、`plugin/cache/**`、`plugin/tmp/**`、`_MEI*`、临时/锁文件、符号链接，以及实例根目录的源码、`venv/`、`runtime/`、`bootstrap.py`、`logs/`。
- 压缩包可能包含账号配置等敏感信息，不额外加密，请妥善保管。导出时若实例正在运行会先停止；导出使用临时文件写完再原子重命名。
- 导入会校验清单、版本、路径安全、重复条目、符号链接、大小/文件数限制，解压到暂存目录后提升为实例 `data/`；目标实例目录必须不存在或为空。导入时会生成新的实例 ID、端口与密码，重置 `conf/webui_auth.json`，并立即准备所选运行方式的源码快照或 Release CLI 成品；任何一步失败都会清理本次创建的目录与运行文件。旧压缩包中的 `webui_auth.json`、`webui_token.txt`、`data/webui/listen.json` 会被忽略。

## userdata 文件管理器

右上角更多菜单的「文件管理器」仅在桌面三平台与 Android 完整版显示：

- Windows 安装版管理 `<安装目录>\userdata\`，便携版管理 `<exe>\userdata\`；macOS/Linux/Android 管理应用数据根目录。若本地实例的源码/实例/运行时/缓存目录被配置到上述根目录之外，会在文件管理器中作为快捷入口显示并纳入允许根。
- 所有路径操作限制在允许根目录内，并解析符号链接防止逃逸；`instances.json`、`settings.json`、`flutter_secure_storage.dat`、`WebView2/`、`local-runtime-service.json` 等应用关键路径只允许浏览、预览和下载，不能修改、覆盖或删除。
- 运行中的本地实例所占用路径禁止写入/删除/重命名；有本地实例运行时，共享的 `sources/`、`runtimes/`、`cache/` 中的内容禁止删除或重命名。删除/重命名 `instances/`、`sources/` 等路径会在确认框中给出可能使实例失效的警告（文件管理器不会同步修改 `instances.json` 或设置）。

## 清理与重置

退出应用后删除对应数据目录即可重置实例和主题设置；删除 WebView2 profile 会同时清除 OlivOS WebUI 的 Cookie 和会话。自动登录密码由系统安全存储管理：Windows 上随数据目录中的安全存储文件删除，Android/iOS/macOS 可能需要在系统钥匙串或凭据设置中清理。
