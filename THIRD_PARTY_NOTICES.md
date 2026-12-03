# Third-Party Notices / 第三方开源组件版权声明

本项目（InkStone 青砚集开源版）本体采用 MIT License 发布，同时内嵌了以下第三方开源组件。各组件的原始版权与开源协议均完全归属原作者所有。

---

## 1. rubyzip 2.4.1（隔离命名版：`InkZip` / `inkzip`）

- **上游项目**：[rubyzip/rubyzip](https://github.com/rubyzip/rubyzip) (v2.4.1)
- **存放路径**：`src/InkStone_Manager/vendor/rubyzip-2.4.1/`
- **开源协议**：BSD-2-Clause / Ruby License（与 Ruby 同协议）
- **版权归属**：Copyright (c) Rubyzip Authors (Alexander Simonov, Alan Harper, Thomas Sondergaard, Technorama Ltd., Tatsuki Sugiura et al.)
- **修改说明**：
  > SketchUp 所有插件共享同一个全局 Ruby 运行时命名空间。为防止与其他已安装插件中不同版本的 `Zip` 常量产生加载冲突，本目录内仅将上游 `rubyzip 2.4.1` 的模块与文件路径重命名为 `InkZip` / `inkzip`。**除命名空间隔离重命名外，未修改任何原有功能逻辑，原始版权完全归属 Rubyzip 提供方。**

---

## 2. sqlite3-ruby (1.6.9 / 2.10.2) & SQLite

- **上游项目**：[sparklemotion/sqlite3-ruby](https://github.com/sparklemotion/sqlite3-ruby) 与 [SQLite](https://www.sqlite.org/)
- **存放路径**：
  - `src/InkStone_Manager/vendor/sqlite3-1.6.9-x64-mingw32/`（Windows，SketchUp 2022–2023 / Ruby 2.7）
  - `src/InkStone_Manager/vendor/sqlite3-2.10.2-x64-mingw-ucrt/`（Windows，SketchUp 2024–2026 / Ruby 3.2 及 SketchUp 2027 / Ruby 3.4）
  - *注：本发布包未预置 macOS 平台的 `sqlite3` 原生二进制文件，macOS 用户可按 `README.md` 自行下载放置。*
- **开源协议**：
  - `sqlite3-ruby`：**BSD-3-Clause License**（Copyright (c) 2004-2024, Jamis Buck, Luis Lavena, Aaron Patterson, Mike Dalessio, et al.）
  - 内嵌原生二进制中的 `SQLite`：**Public Domain**
- **完整协议文本**：详见各目录内的 `LICENSE` / `LICENSE-DEPENDENCIES` 文件。

---

## 3. hanzi_to_pinyin 2.0.1

- **上游项目**：[wxianfeng/hanzi_to_pinyin](https://github.com/wxianfeng/hanzi_to_pinyin) (v2.0.1)
- **存放路径**：`src/InkStone_Manager/vendor/hanzi_to_pinyin-2.0.1/`
- **开源协议**：**MIT License**（Copyright (c) 2011 wxianfeng）
- **完整协议文本**：详见 `src/InkStone_Manager/vendor/hanzi_to_pinyin-2.0.1/LICENSE.txt`。

---

## 4. 前端开源库

存放于 `src/InkStone_Manager/ui/js/`：

- **Vue.js** (`vue.min.js`) — **MIT License** (Copyright (c) Yuxi (Evan) You)
- **SortableJS** (`Sortable.min.js`) — **MIT License** (Copyright (c) AllRubaXa & SortableJS Contributors)
- **Vue.Draggable** (`vuedraggable.umd.min.js`) — **MIT License** (Copyright (c) David Desmaisons)
