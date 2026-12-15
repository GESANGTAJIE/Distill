# 0009 — 正式 App 图标

- 日期：2026-12-15
- 设计 / 评审：Opus
- 状态：完成（真机 M-69 至 M-71 通过）

## 背景与目标

App 没有图标，菜单栏用的是占位波形。用户定稿了 2b 方案（分成两块的字母 D），要求接进当前 App，并把文件、规范和交接说明都放进项目。原计划放在 M5（计划 0004），因为设计已定稿，提前做。

完成的定义：访达、通知和「隐私与安全性」里显示新图标；菜单栏显示单色的 D；后来的人只看 `docs/mac-app/icon/README.md` 就知道怎么用、怎么改。

## 设计

- **唯一来源**是 `docs/mac-app/icon/final/*.svg`。`scripts/export-icon.sh` 把它们导出到 `mac/App/Assets.xcassets/`：`AppIcon.appiconset`（10 个尺寸；16 和 32 px 用小尺寸版，其余用主图标）和 `menubar-icon.imageset`（模板图，保留矢量）。
- `MenuBarIcon.swift` 换图片名；「有问题时右下角加小圆点」的做法不变，圆点由 5 pt 改为 4 pt（见评审）。`waveform-bold` 不再被引用，删除。Phosphor 许可证保留（其他图标仍在用）。
- App 现在是菜单栏形态（`LSUIElement`），程序坞里不显示。M3 有主窗口后，程序坞会直接用同一个图标。
- 界面规格更新在 `docs/mac-app/design.md`。

### 失败模式

| 环节 | 怎么坏 | 用户看到什么 | 怎么防 |
|---|---|---|---|
| 菜单栏图片名写错或没编进 App | `NSImage(named:)` 返回空，代码会退成一张空白图 | 菜单栏什么都没有，像是 App 没启动 | Mac 闸门编译后检查成品里有 `AppIcon` 和 `menubar-icon`，没有就失败 |
| 改了菜单栏 SVG 没有重新导出 | App 仍是旧图 | 图标不一致 | Mac 闸门比对菜单栏 SVG 与来源是否一致；PNG 靠导出脚本和 README 说明 |
| 小圆点挖掉弧面后认不出 D | 有问题时图标变形 | 以为换了 App | 渲染正常 / 有问题 × 深 / 浅四张图人工看 |
| 系统缓存旧图标 | 访达或通知里仍是空白图标 | 以为没生效 | 写进真机用例：重新登录后再看 |

## 任务与归属

| 任务 | 内容 | 执行（模型） | 状态 |
|---|---|---|---|
| T1 | 图标设计、规范、文件整理（`docs/mac-app/icon/`）与设计文档 | 主会话（Opus） | 完成 |
| T2 | `scripts/export-icon.sh`、`mac/App/Assets.xcassets`、`MenuBarIcon.swift`、工程设置、`scripts/check-mac.sh` 的图标检查 | implementer（Sonnet） | 完成 |
| T3 | 评审 | 主会话（Opus） | 完成 |
| T4 | 圆点改为 4 pt；提交推送 | chore（Haiku） | 完成 |

## 验收标准

1. `scripts/export-icon.sh` 连续运行两次，`git status` 没有新差异。
2. 编译出的 App 含 `AppIcon` 与 `menubar-icon`；故意改错名字时 Mac 闸门会失败。
3. 菜单栏图标在深浅背景、有无问题时都能认出 D。
4. 代码和资源里不再有 `waveform-bold`（原型 `icons.js` 除外，它是设计稿记录）。
5. `scripts/check.sh` 与 `scripts/check-mac.sh` 全绿。

## 测试计划

- 闸门：上面第 2 条的成品检查。
- Mac（`docs/mac-checklist.md`）：M-69 至 M-71。

## 评审

- 结论：PASS（真机项用户 2026-12-15 确认通过）
- 独立复核：重跑 `scripts/check-mac.sh` 全绿；从编译出的 App 读取系统实际会显示的图标，256、64、32、16 px 都正确；`source/` 重新生成的 SVG 与 `final/` 逐字节一致。负向验证由实现代理完成：改错菜单栏图标名、改动 SVG，闸门都会失败；「缺 AppIcon」走同一段检查，没有单独验证。
- 问题清单：
  1. 有问题时的小圆点（5 pt）是按原来的波形图标定的，换成 D 后咬掉弧面右下角，看起来像 R → 比较了五种大小和位置，改为 4 pt，图标尺寸不变。
- 日期：2026-12-15
