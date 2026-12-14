# 上课与教案 Markdown 提速记录

2026-12-14，1.2612141226（1308）。基线提交 `5f069b1`，Mac arm64，独立 WKWebView 900 × 900，启用 `lessonMode = true`、受保护 H3 行列表与 13 级编号模板（`levelPrefixes`）。适用于上课模式与教案母本沉浸编辑。

## 来源与商业发布

沿用项目既有 MIT 许可依赖 `@lezer/common 1.5.7`、`@lezer/markdown 1.8.2`、`@lezer/highlight 1.2.5` 与 CodeMirror 6（允许商业闭源分发，随附版权与许可文本，见 `ATeaching/ImmersiveMarkdown.bundle/THIRD-PARTY-NOTICES.txt`），未引入任何 GPL/AGPL 等传染性开源依赖。所有增量重解析与不可变子树缓存均为项目内自研实现。

## 定位与迭代

1. **基线实测（`performance.py --lesson`）**：
   - `连续20000`（28 万字）：首删除 34.85 ms（P95 43 ms）、连续退格 32.48 ms（P95 43 ms）、向前删除 29.35 ms（P95 42 ms）、选区删除 22 ms，解析占 95% 以上。
   - `标题长文`（28 万字）：中删除 47.90 ms、尾删除 48.00 ms、连续退格 48.10 ms（P95 50 ms）、选区删除 46 ms。
   - `列表`（5000 项）：尾删除 16.95 ms（解析 14.40 ms + 装饰 1.75 ms）、连续退格 P95 17 ms。
   - `编号`（2 万项）：尾删除 22.80 ms（解析 20.75 ms + 装饰 6.30 ms）、连续退格 P95 22 ms。
   - `章节`（5000 节）：尾删除 5.80 ms（解析 3.75 ms + 装饰 1.55 ms）。
2. **第一轮：为上课/教案模式启用局部增量重解析**：
   - 在 `Tools/ImmersiveMarkdown/editor.js` 中将 `trackOrdinaryEdit` 与 `ordinaryReuse` 从「仅普通模式」扩展至 `lessonMode`（仅 `singleListTableMode` 除外）。
   - 复测结果：`列表` 尾删除解析降至 0.00 ms（总耗时 16.95 → 4.50 ms），`编号` 尾删除解析降至 0.00 ms（总耗时 22.80 → 6.90 ms）；但暴露出两个新根因：
     1. 装饰阶段耗时突出：`编号` 尾删装饰 6.30 ms、`列表` 尾删装饰 3.30 ms、`章节` 装饰 2.05 ms。
     2. `连续20000` 与 `标题长文` 仍触发 37–40 ms 全量解析。
3. **第二轮：标题与列表序号改为 Lezer 不可变子树 O(log N) 缓存**：
   - 定位到 `editor.js` 中 `headingPrefixOrdinal` 每次按键全量 `tree.iterate`，`listPrefixOrdinal` 每次按键调用 `list.getChildren("ListItem")` 遍历 2 万项。
   - 改为基于 Lezer 持久化不可变 `Tree` 节点的 `WeakMap` 子树汇总缓存（`headingSubtreeCache` / `listSubtreeCache`），每次编辑仅沿 O(log N) 路径计算序号，未改动子树 O(1) 命中。
   - 复测结果：`编号` 尾删除 6.90 → **1.85 ms（P95 3 ms）**、连续退格 **0.88 ms（P95 2 ms）**；`列表` 尾删除 4.50 → **2.15 ms（P95 3 ms）**、连续退格 **1.40 ms（P95 3 ms）**；`章节` 中删除 5.85 → **2.80 ms（P95 3 ms）**、向前删除 **0.78 ms（P95 1 ms）**。
4. **第三轮：消除 `protectClassroomHierarchy` 提前触发全量解析**：
   - 定位到 `hierarchy.js` 的 `protectClassroomHierarchy` 是 `transactionFilter`（先于 `transactionExtender` 执行），在访问 `tr.state`（第 308 行行首输入校验与第 329 行 `classroomNormalization`）时，提前触发了 `tr.newDoc` 的解析，导致 `trackOrdinaryEdit` 尚未写入 `replacements` 缓存就回退全量解析（10 万行行首输入达 98.80–101.75 ms）。
   - 在 `ordinary-incremental.js` 导出 `prepareOrdinaryReuse(tr)`，并在 `protectClassroomHierarchy` 入口及 `repair` 合成事务前调用。
   - 复测结果：10 万行（140 万 UTF-16 字符）`连续100000` 首输入 98.80 → **1.15 ms**、中输入 101.75 → **1.35 ms**、首删除 **0.90 ms**、尾删除 **0.95 ms**、连续退格 **0.93 ms（P95 1 ms）**、向前删除 **1.30 ms（P95 2 ms）**、选区删除 **2.00 ms**；28 万字 `标题长文` 连续退格 48.10 → **0.87 ms（P95 1 ms）**、选区删除 46 → **1.00 ms**。

## 最终实测汇总（1308）

- 语法与高亮一致性：`node check-incremental.mjs`（2520 次编辑）与 `node check-highlight.mjs`（651 组可见区）全通过。
- 上课/教案模式（`lessonMode = true` + 受保护 H3 + 13 级编号）关键删除与编辑指标：
  - `连续500`（7 千字）：连续退格 1.22 ms，向前删除 1.28 ms，选区删除 2.00 ms。
  - `连续20000`（28 万字）：连续退格 1.07 ms（P95 2 ms），向前删除 1.12 ms（P95 2 ms），选区删除 3.00 ms。
  - `连续100000`（140 万字）：连续退格 **0.93 ms（P95 1 ms）**，向前删除 **1.30 ms（P95 2 ms）**，选区删除 **2.00 ms**。
  - `标题长文`（28 万字）：连续退格 **0.87 ms（P95 1 ms）**，选区删除 **1.00 ms**。
  - `列表`（5000 项）：连续退格 **1.40 ms（P95 3 ms）**，向前删除 **1.45 ms（P95 2 ms）**。
  - `编号`（2 万项）：连续退格 **0.88 ms（P95 2 ms）**，向前删除 **0.90 ms（P95 2 ms）**。
  - `章节`（5000 节）：连续退格 **1.08 ms（P95 3 ms）**，向前删除 **0.78 ms（P95 1 ms）**。
- Swift 侧：`ImmersiveMarkdownEditor.publishSource()` 不可变 `NSString` 快照与 `NodeMarkdownImageResourceManager.hasMarkdownImageStash` 对上课与教案模式同样生效；H3 保护、UUID/母本溯源、错落卡片、墨迹与下课导出均保持原逻辑不变。macOS Debug 构建通过。
