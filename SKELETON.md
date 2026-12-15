# ClipStage macOS 工程结构

本工程交付 macOS 菜单栏应用。其他平台各自维护应用包。Package.swift 的非 macOS 分支只提供共享领域模型，供其他工程引用。

| SwiftPM 目标 | 目录 | 职责 |
| --- | --- | --- |
| ClipStageCore | Sources/ClipStageCore | 内容模型、采集规则、搜索、保留策略、SHA-256 指纹、滚动位移 |
| ClipStageStore | Sources/ClipStageStore | Store.swift 中的 GRDB 迁移、资产与记录管理 |
| ClipStageKit | Sources/ClipStageKit | 剪贴板、权限、热键、窗口采集、图像处理、拼接 |
| ClipStageUI | Sources/ClipStageUI | AppKit 主面板、预览、悬浮对比、截图编辑、设置 |
| ClipStage | Sources/ClipStage | 应用入口、单实例、生命周期和按需验收入口 |
| ClipStageChecks | Sources/ClipStageChecks | 独立断言程序 clipstage-checks |

## 本地验证

- 执行 `swift build -c release` 和 `swift run clipstage-checks` 验证构建与领域逻辑。持久化指纹由 Fingerprint.digest(assets:) 生成，保持原有分帧格式。
- 执行 `mkdir -p build && swift run ClipStage --self-test --render` 使用合成数据、临时数据库和独立剪贴板检查 AppKit 窗口。
- `Scripts/build_app.sh qa` 与 `Scripts/build_app.sh qa-store` 生成带 DEVICE_CHECK 的本地 Release 验收包。前者使用独立接收进程，后者在沙盒中验证仅复制路径。二者使用单独的应用标识，授权结果不能代表安装版。
- 独立版和商店版的构建、授权重置范围、更新回滚及逐项验收见 [README](README.md)。本机的更新演练命令会重置两项授权，请勿把它当成普通构建命令。

## 关键约束

截图在 AppKit 屏幕坐标与左上原点的像素坐标之间转换。长图锁定单个窗口，匹配不可靠时保留已经确认的部分。回贴前再次核验目标进程和剪贴板代次。商店沙盒不发送自动粘贴事件。

## 0.2.5 内测验证（2026-12-15）

首批源码的 Release 构建、128 项检查和 Release 自测通过。设置重置使用会话指定的偏好域，OCR 与翻译复制使用会话剪贴板。缩略图目录在写入时收紧为 0700，新写 PNG 为 0600。Release 自测依赖 DesignChecks，保留该入口。已有 0.2.5 DMG 早于本批修复。M1 仅内测，常驻能耗降至旧版 1% 的目标移至 M2。

## 0.2.5 第二批稳定性验证（2026-12-15）

第二批合计 132 项检查，在首批 128 项基础上新增多资产指纹固定向量、分块取消、非法正则及无文本输入四项。忽略正则仅匹配纯文本，包括从富文本提取的字符串。非法规则只记录序号，后续规则继续生效。

首次查询可共享内容超过 15 秒会释放截图入口，中断后丢弃迟到结果。重置会取消排队的截图任务。系统 PNG 编码调用返回后才能响应取消，随后按 1 MiB 分块检查指纹计算是否已取消。长图到达 5 分钟时提示是否保留已拼接部分。系统授权挂起、睡眠唤醒和五分钟弹窗仍待真机验收。

A3 延后拆分。普通 Release 的 AppDelegate 自测仍调用 DesignChecks.swift 中的面板交互夹具及 exerciseDesign 渲染流程。直接加 DEBUG 或 DEVICE_CHECK 条件会破坏 Release 自测，需要先将自测入口和夹具一起拆到独立目标。

第三批（2026-12-15）由 HistoryListView 管理列表选择，MainPanel 和 Workspace 共享菜单、底栏与快捷键动作，Store 在单个事务中批量移入记录。StageWindow 的独立预览窗使用系统内容布局区域避让标题栏。DesignChecks 验证多选和预览窗控件，独立检查程序累计 133 项。
