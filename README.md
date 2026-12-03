# InkStone 青砚集开源版 (Open Source Edition)

**InkStone 青砚集开源版** — 青砚 SketchUp 管理器 本地开源版（由青砚工作室 / InkStone Studio 出品），自 `v0.6.0` 起作为 100% 纯本地离线插件管理器正式开源。

> 官方网站：<https://inkstone.online>  
> 更新日志：[CHANGELOG.md](CHANGELOG.md)

---

## 核心特性

- **100% 纯本地离线运行**：无账号系统、无在线仓库、无后台联网请求，所有配置与插件元数据均保存在本地 SQLite 数据库中。
- **插件工作集与工具栏收纳**：通过多标签页与自定义工具集，将分散的 SketchUp 工具栏统一收纳至紧凑侧边栏，支持拖拽排序、自定义图标与自定义命令名称。
- **按需热加载与启用/禁用管理**：支持禁用插件（重命名后缀）以加快 SketchUp 启动速度，同时在侧边栏保留离线工具栏预览，点击图标时自动按需热加载目标插件及其前置依赖。
- **统一插件视图**：集中管理本地 RBZ 安装包、散装插件与系统插件，支持拖拽安装 `.rbz`、彻底卸载、体积计算、工具栏收纳反查、前置依赖指定与一键批量检测。
- **沙箱隔离模式（实验功能）**：支持在独立沙箱目录中安装与测试插件，不污染主 `Plugins` 目录。
- **深度搜索与拼音匹配**：支持按插件名、工具栏名、命令提示及中文拼音快速定位命令。
- **窗口位置重置工具**：内置 `Ink 重置所有窗口` 命令，一键找回多屏切换后跑到屏幕外的对话框窗口。

---

## 支持环境

| 操作系统 | 支持的 SketchUp 版本 | 内置 Ruby 版本 | SQLite3 驱动状态 |
| --- | --- | --- | --- |
| **Windows (x64)** | SketchUp 2022 – 2023 | Ruby 2.7 | ✅ 已内置 `vendor/sqlite3-1.6.9-x64-mingw32` |
| **Windows (x64)** | SketchUp 2024 – 2026 | Ruby 3.2 | ✅ 已内置 `vendor/sqlite3-2.10.2-x64-mingw-ucrt` |
| **Windows (x64)** | SketchUp 2027 | Ruby 3.4 | ✅ 已内置 `vendor/sqlite3-2.10.2-x64-mingw-ucrt` |
| **macOS (Apple Silicon / Intel)** | SketchUp 2022 – 2027 | Ruby 2.7 / 3.2 / 3.4 | ⚠️ 本体支持 macOS，但**未预置 macOS 版 `sqlite3` 驱动**，需自行放置（见下方说明） |

### macOS 用户使用说明（自行配置 `sqlite3` 驱动）

青砚集代码本体完整支持 macOS（包括 macOS 图标 PDF 转换、窗口位置重置及按平台/Ruby 版本自动匹配 `sqlite3` 的加载逻辑），但为控制发布包体积与维护范围，开源仓库中**未放置 macOS 平台的 `sqlite3` 原生二进制文件**。

如果你需要在 macOS 上使用青砚集，只需按以下 3 步自行放入对应版本的 `sqlite3` gem，无需修改任何插件代码：

1. **确认本机芯片架构与目标 SketchUp 内置 Ruby 版本**：
   - Apple Silicon（M1/M2/M3/M4 等）：平台标识为 `arm64-darwin`
   - Intel Mac：平台标识为 `x86_64-darwin`
   - 各 SketchUp 版本的内置 Ruby 版本与推荐 `sqlite3` gem 版本：
     - **SketchUp 2022 – 2023（Ruby 2.7）**：下载 `sqlite3` `1.6.9`（最后一个含 Ruby 2.7 预编译二进制的 1.x 版本）
     - **SketchUp 2024 – 2026（Ruby 3.2）** / **SketchUp 2027（Ruby 3.4）**：下载 `sqlite3` `2.10.2` 或最新 `2.x`（同时内含 Ruby `3.2` 与 `3.4` 的 `.bundle` 驱动）

2. **从 RubyGems 下载对应的预编译 `.gem` 包并解压**：
   ```bash
   # 示例 1：Apple Silicon Mac + SketchUp 2024~2027 (Ruby 3.2 / 3.4)
   gem fetch sqlite3 -v 2.10.2 --platform arm64-darwin
   mkdir -p sqlite3-2.10.2-arm64-darwin
   tar -xf sqlite3-2.10.2-arm64-darwin.gem -O data.tar.gz | tar -xzf - -C sqlite3-2.10.2-arm64-darwin

   # 示例 2：Apple Silicon Mac + SketchUp 2022~2023 (Ruby 2.7)
   gem fetch sqlite3 -v 1.6.9 --platform arm64-darwin
   mkdir -p sqlite3-1.6.9-arm64-darwin
   tar -xf sqlite3-1.6.9-arm64-darwin.gem -O data.tar.gz | tar -xzf - -C sqlite3-1.6.9-arm64-darwin

   # Intel Mac 用户将上述命令中的 arm64-darwin 替换为 x86_64-darwin 即可
   ```

3. **放置到插件 `vendor` 目录**：
   将解压后的目录整体放入 `src/InkStone_Manager/vendor/`（已安装用户为 SketchUp `Plugins/InkStone_Manager/vendor/`）中，确保目录结构形如：
   ```text
   InkStone_Manager/vendor/sqlite3-2.10.2-arm64-darwin/
   └── lib/
       ├── sqlite3.rb
       └── sqlite3/
           ├── 3.2/sqlite3_native.bundle
           └── 3.4/sqlite3_native.bundle
   ```
   重启 SketchUp 后，[src/InkStone_Manager/Ink_main.rb](src/InkStone_Manager/Ink_main.rb) 会自动根据当前 `RUBY_PLATFORM` 与 `RUBY_VERSION` 匹配并加载对应驱动。

---

## 安装与打包方式

### 普通用户安装（推荐：直接下载 `.rbz` 安装包）
1. 前往本仓库右侧 **[Releases](https://github.com/InkStone-online/InkStone-Manager/releases)** 页面，下载最新版本的 `InkStone_Manager_v*.rbz` 安装包；
2. 打开 SketchUp，进入 **扩展程序 → 扩展程序管理器 → 安装扩展程序**；
3. 选择下载好的 `.rbz` 文件并确认安装，重启 SketchUp 即可使用。

### 开发者源码调试与本地打包
本仓库采用标准的 `src/` 分层结构，`src/` 内仅包含实际加载到 SketchUp `Plugins` 目录的插件文件：

```text
├── src/
│   ├── InkStone_Manager.rb       # SketchUp 扩展引导入口
│   └── InkStone_Manager/         # 插件核心源码、UI 与 vendored 依赖
├── scripts/
│   └── build_rbz.rb              # 跨平台一键打包 .rbz 脚本
├── .github/workflows/release.yml # 推送 v* 标签自动打包并发布至 Releases
├── README.md
├── CHANGELOG.md
├── LICENSE
└── THIRD_PARTY_NOTICES.md
```

- **直接调试**：将 `src/` 目录下的 `InkStone_Manager.rb` 和 `InkStone_Manager/` 复制到 SketchUp 的 `Plugins` 目录后重启 SketchUp。
- **一键打包 `.rbz`**：在仓库根目录运行（使用项目内置的 `InkZip`，无需额外安装 gem）：
  ```bash
  ruby scripts/build_rbz.rb
  ```
  打包产物默认生成在 `dist/InkStone_Manager_v<version>.rbz`。

---

## 关于前置拦截助手 (`!_ink_start_helper.rb`)

首次运行青砚集时，插件会在 SketchUp 的 `Plugins` 目录下自动生成并加载一个名为 `!_ink_start_helper.rb` 的纯本地脚本（因文件名以 `!` 开头，SketchUp 会优先加载它）。

- **作用原理**：通过 Ruby `Module#prepend` 温和拦截 `UI::Toolbar.new`、`UI.menu`、`Sketchup::Menu#add_item` 和 `#add_submenu`，仅用于记录其他第三方插件在启动阶段注册的工具栏对象与菜单路径，供青砚集进行离线工具栏预览和插件归属识别。
- **安全与透明**：该脚本完全开源，源码模板直接位于 [src/InkStone_Manager/Ink_main.rb](src/InkStone_Manager/Ink_main.rb) 的 `deploy_ui_catcher_if_needed` 方法中，不含任何加密、联网或远程代码逻辑。

---

## 本地插件联动与对外 API

### 与青砚工具栏（`InkToolbar`）自动联动

青砚集内置对兄弟扩展 `InkToolbar::API` 的纯本地按需检测。当本机同时安装了青砚工具栏（`InkToolbar`）时，青砚集会自动激活以下协同能力（未安装时完全隐藏、无任何影响）：

- 在工具栏图鉴与侧边栏中收纳并执行 `InkToolbar` 提供的 SketchUp 原生工具栏与自定义工作流工具栏；
- 在「添加工具栏」与「管理界面 → 工具集」中显示 **「+ 新建 Flow」** 入口与「自定义工具栏」筛选；
- 跨插件双向工具高亮同步。

### 对外本地 API（默认关闭）

青砚集同时保留了一组面向同机其他 SketchUp 插件的**纯本地元数据与热启动 API**，方便外部工具栏或快捷启动器读取已纳管插件的信息，并在需要时按需热加载目标插件。

### 如何开启 API

出于最小权限与隔离原则，该组 API **默认关闭**。如需启用（例如与本机其他兼容工具栏扩展联动），有两种方式：

1. **在设置界面中开启（推荐）**：打开青砚集 **菜单 → 设置 → 功能**，开启 **「对外提供本地 API 接口」** 开关即可实时生效。
2. **代码级强制开启**：也可以将 [src/InkStone_Manager/Ink_main.rb](src/InkStone_Manager/Ink_main.rb) 中的 `EXTERNAL_API_ENABLED` 常量设为 `true`。

### API 列表

所有方法均挂载在 `InkStone::PluginsManager` 模块上（开关关闭时安全返回 `{}` 或 `false`）：

| 方法签名 | 返回值 | 说明 |
| --- | --- | --- |
| `get_all_managed_toolbars_map` | `Hash` | 返回所有已缓存工具栏的映射表（以工具栏名为键，包含归属引导脚本名 `:script` 及原子图标数组 `:icons` 或旧版 `:previews`） |
| `get_all_plugins_registry` | `Hash` | 返回全量插件元数据注册表（以引导脚本名为键，包含 `:name`、`:loader_script_name`、`:toolbars`、`:menu_commands`、`:status`、`:source`、`:icon`） |
| `load_plugin_by_script(loader_script_name)` | `Boolean` | 根据引导脚本文件名（如 `"example_plugin.rb"`）按需热加载对应插件 |
| `load_plugin_by_toolbar(toolbar_name)` | `Boolean` | 根据工具栏名称反查归属插件并触发按需热加载 |
| `ensure_plugin_loaded_by_toolbar(toolbar_name)` | `Boolean` | `load_plugin_by_toolbar` 的语义别名 |
| `toggle_managed_plugin_state(script_name, is_enabled)` | `Boolean` | 静默切换指定插件的启用/禁用状态（`is_enabled` 为 `true`/`false`） |
| `execute_managed_command(unique_id)` | `Boolean` | 根据管理器捕获的命令 `unique_id` 执行命令（若插件未加载，会自动走懒加载并执行） |

#### 调用示例

```ruby
if defined?(InkStone::PluginsManager) && InkStone::PluginsManager.external_api_enabled?
  # 1. 读取所有纳管工具栏映射
  toolbars = InkStone::PluginsManager.get_all_managed_toolbars_map

  # 2. 读取全量插件注册表
  registry = InkStone::PluginsManager.get_all_plugins_registry

  # 3. 按工具栏名或引导文件名热加载目标插件
  InkStone::PluginsManager.load_plugin_by_toolbar("My Plugin Toolbar")
  InkStone::PluginsManager.load_plugin_by_script("my_plugin.rb")
end
```

---

## 开源协议与第三方版权

- 本项目自身代码采用 **[MIT License](LICENSE)** 开源（Copyright © 2024-2026 InkStone Studio）。
- 项目内嵌了 `rubyzip`（为防止与其他 SketchUp 插件冲突，仅做命名空间隔离改名为 `InkZip`，未修改原有功能，原始版权仍归属提供方）、`sqlite3-ruby` / `SQLite`、`hanzi_to_pinyin`、`Vue.js`、`SortableJS`、`Vue.Draggable` 等第三方开源组件，详细许可与版权声明请参阅 **[THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)**。
