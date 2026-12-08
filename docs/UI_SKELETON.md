# LiveStore UI 骨架 — Phase 1 交付文档（docs/UI_SKELETON.md）

> Phase 1 UI 骨架负责人交付。工作目录 `~/workspace/LiveStore-unified/`。
> 设计唯一依据：`~/workspace/goals/sideone-merged-lc-ss-app/refactor/phase0/`
>（`UI_SPECIFICATION.md`、`SCREEN_INVENTORY.md`、`NAVIGATION_MAP.md`、
> `COMPONENT_GUIDELINES.md`）；未自行重新设计。
> 决策：Bundle ID `com.livestore.app`；最低 iOS 17.5；单页应用、无底部标签栏。
> 本 agent 只负责 `UI/` 与本文档；未引用 `App/` 或 `Features/` 的类型；
> 未 commit、未设 remote、未 push。

> **2026-12-09 现状修正（批次 3 P11）**：本文是 Phase 1 骨架的历史记录，
> 以下提及已过时——`AppRootView.swift` 已删除（Wave 2 删死代码），当前根视图
> 是 `App/ContentRootView.swift`（单页壳 + NavigationStack，DI 注入各
> ViewModel）；`AppFanSwitch` 占位已删除（真实扇形在多任务 Dock 内，
> `Runtime/MultitaskSupport/LCFanQuickSwitch.swift`）；Views 已扩至
> AccountSignInView / SourceDetailView / SettingsSubpages /
> InstallTargetChoiceView / LoopbackConfigView 等，设置 15 分类、子页与
> 真绑定见 `docs/PHASE7_PLAN.md` 与 `docs/FEATURE_MAPPING.md`。下文
> AppRootView/AppFanSwitch 提及均为 Phase 1 当时状态，保留作历史对照。

## 1. UI 结构

```
UI/
├── Components/            # 35 个文件：34 个组件 + AppTheme（设计 token）
│   ├── AppTheme.swift     # 颜色/字号 token + LS() 本地化入口（支持文件，非组件）
│   ├── AppGlassRoundButton.swift
│   ├── AppTextBack.swift
│   ├── AppGroupCard.swift
│   ├── AppListRow.swift          # 含 13 种变体槽（见 §2）
│   ├── AppSectionTitle.swift
│   ├── AppFootnote.swift
│   ├── AppCard.swift             # 列表 + 网格变体
│   ├── MyAppRow.swift
│   ├── AppRefreshHeader.swift
│   ├── AppStepCard.swift         # 4 种流程静态步骤表，无 chip
│   ├── AppDownloadLine.swift
│   ├── AppDownloadCircle.swift
│   ├── AppFanSwitch.swift        # [已删除 Wave 3] 点按占位；真实扇形在多任务 Dock 内
│   ├── AppSearchBar.swift
│   ├── AppToggle.swift           # 开态原型绿 #34c759，待确认
│   ├── AppSegmentedControl.swift
│   ├── AppStepper.swift          # 带数字显示（Phase 1 补）
│   ├── AppSlider.swift
│   ├── AppColorDot.swift
│   ├── AppPillButton.swift       # 含禁用态 + 门控说明
│   ├── AppDashedAddButton.swift
│   ├── AppDaysBadge.swift        # 绿/橙两态；0–1 天/已过期标待定
│   ├── AppHealthStatusText.swift
│   ├── AppHistoryStatusIcon.swift
│   ├── AppHealthBanner.swift     # 绿/红/橙三态，红橙有独立渐变
│   ├── AppCertBanner.swift       # 橙色；已过期红变体待定
│   ├── AppHintRow.swift
│   ├── AppInstallNote.swift
│   ├── AppCategoryHeader.swift
│   ├── AppAboutHeader.swift
│   ├── AppBottomCount.swift
│   ├── AppEmptyState.swift       # 统一空态 + Pending 占位载体
│   ├── AppErrorView.swift        # 统一错误态（非原型设计）
│   └── AppSheet.swift            # AppAlert / confirmationDialog / sheet 统一包装（非原型设计）
├── Views/                 # 10 个文件：AppRootView + 9 屏 + 动态详情屏
│   ├── AppRootView.swift         # [已删除 Wave 2] 当时 NavigationStack 根；现为 App/ContentRootView.swift
│   ├── HomeView.swift            # Screen 1 首页（本地 HomeViewModel）
│   ├── MyAppsView.swift          # Screen 2 我的应用（本地 MyAppsViewModel）
│   ├── SettingsView.swift        # Screen 3 设置
│   ├── CategoryDetailView.swift  # Screen 4 设置详情（14 分类动态单屏，本地 ViewModel）
│   ├── AboutView.swift           # Screen 5 关于
│   ├── HealthView.swift          # Screen 6 健康检查（本地 HealthViewModel）
│   ├── SourcesView.swift         # Screen 7 软件源
│   ├── InstallView.swift         # Screen 8 安装（本地 InstallViewModel）
│   └── HistoryView.swift         # Screen 9 刷新记录
└── Strings/
    └── Localizable.xcstrings     # 243 个 key，en + zh-Hans 全覆盖（生成脚本 /tmp/gen_strings.py）
```

每个 View 自带本地 ViewModel（定义在 `UI/Views` 内，仅含占位 UI 态：
搜索文字、布局/排序、开关本地值、步进器/滑杆值、展开态等），
真实业务接线留到 Phase 2+，接线点写在各文件注释里。
导航与布局本身真实可用：搜索框可输入过滤空态、布局切换可切换列表/网格空态、
开关可切换本地状态——这些是 UI 态，不算业务数据。

## 2. 组件清单 — 与 COMPONENT_GUIDELINES §9 一一对应

| §9 组件 | Phase 1 文件 | 实现次数 | 备注 |
|---|---|---|---|
| 毛玻璃圆按钮 | `AppGlassRoundButton.swift` | 1 | 首页顶部栏与内页返回共用 |
| 文字返回 | `AppTextBack.swift` | 1 | 仅我的应用、设置 |
| 分组列表 | `AppGroupCard.swift` | 1 | |
| 列表行 | `AppListRow.swift` | 1 | 13 种变体槽：plain / danger / link / keyValue / textOnly / icon / toggle / valuePicker / check / stepper / slider / segmented / colorDot；另有 `pending` 胶囊槽与 `showsDivider` |
| 分区标题 | `AppSectionTitle.swift` | 1 | |
| 脚注 | `AppFootnote.swift` | 1 | |
| 应用卡 | `AppCard.swift` | 1 | 列表 + 网格变体；不可点（原型无详情页，见 §5） |
| 我的应用行 | `MyAppRow.swift` | 1 | |
| 刷新头 | `AppRefreshHeader.swift` | 1 | |
| 步骤卡 | `AppStepCard.swift` | 1 | done/current/todo/failed 四态；刷新 7 步 / 下载 4 步 / 直连 4 步 / 蜂窝 6 步静态步骤表 |
| 下载细线 | `AppDownloadLine.swift` | 1 | `progress == nil` 时调用方隐藏 |
| 下载圆圈 | `AppDownloadCircle.swift` | 1 | 44pt，进度环 + 百分比；点按展开/取消；拖拽吸附留 Phase 2 |
| 扇形快切 | `AppFanSwitch.swift` | 1 | 点按开关外观；三段式滑动手势留 Phase 3 |
| 搜索框 | `AppSearchBar.swift` | 1 | |
| 开关 | `AppToggle.swift` | 1 | 开态原型绿 #34c759，待确认（见 §4） |
| 分段控件 | `AppSegmentedControl.swift` | 1 | |
| 步进器 | `AppStepper.swift` | 1 | 带数字显示（原型无数字位，Phase 1 补） |
| 滑杆 | `AppSlider.swift` | 1 | 滑杆 + 值文字 |
| 颜色点 | `AppColorDot.swift` | 1 | 颜色选择器原型未定义，点按 Pending |
| 实心 pill 按钮 | `AppPillButton.swift` | 1 | 含禁用态 + 门控说明（`gateNote`） |
| chip | — | **0** | 演示工具，Phase 1 已删除（仅 2 处注释提及删除原因） |
| 虚线添加按钮 | `AppDashedAddButton.swift` | 1 | 含禁用态 + 门控说明 |
| 剩余天数徽章 | `AppDaysBadge.swift` | 1 | 绿（>2 天）/ 橙（==2 天）；0–1 天/已过期标待定灰 pill |
| 健康状态文字 | `AppHealthStatusText.swift` | 1 | ok 绿 / bad 红 / unk 橙 / checking 灰 |
| 历史状态图标 | `AppHistoryStatusIcon.swift` | 1 | 成功绿 ✓ / 失败红 ✕ |
| 健康横幅 | `AppHealthBanner.swift` | 1 | 绿/红/橙三态，各有独立渐变（见 §5） |
| 证书横幅 | `AppCertBanner.swift` | 1 | 橙色；已过期红变体待定 |
| 提示行 | `AppHintRow.swift` | 1 | |
| 安装说明条 | `AppInstallNote.swift` | 1 | inline 展开；真实流程留 Phase 2+ |
| 大类头 | `AppCategoryHeader.swift` | 1 | |
| 关于头 | `AppAboutHeader.swift` | 1 | |
| 底部计数 | `AppBottomCount.swift` | 1 | 计数由真实列表派生；隐藏段无数据时不显示 |
| 空态卡 | `AppEmptyState.swift` | 1 | 统一空态；Pending 占位载体 |
| （§9 外，任务要求）统一错误态 | `AppErrorView.swift` | 1 | 非原型设计，按 iOS 规范补 |
| （§9 外，任务要求）弹窗包装 | `AppSheet.swift` | 1 | alert / confirmationDialog / sheet 统一包装，非原型设计 |

## 3. 导航结构 — 与 NAVIGATION_MAP 33 条跳转的对应

根（Phase 1 当时）：`AppRootView`（`NavigationStack`，初始 `HomeView`）；现为 `App/ContentRootView.swift`。
返回一律按真实导航栈（各内页返回按钮只做 `dismiss()`），
不照搬原型写死的返回目标（原型简化，见 NAVIGATION_MAP §5）。
因此健康屏从技术页进入时返回技术页（原型写死回首页，已纠正），
刷新记录屏从高级进入时返回高级（原型写死回我的应用，已纠正）。

| # | 起点 → 终点 | 实现位置 |
|---|---|---|
| 1 | 首页 ＋ → 安装 | `HomeView.topBar` NavigationLink |
| 2 | 首页「模块 ›」→ 安装 | `HomeView.appsSectionHeader` NavigationLink |
| 3 | 首页灯泡 → 我的应用 | `HomeView.topBar` NavigationLink |
| 4 | 首页健康药丸 → 健康 | `HomeView.topBar` NavigationLink |
| 5 | 首页齿轮 → 设置 | `HomeView.topBar` NavigationLink |
| 6 | 我的应用文字返回 → 首页 | `MyAppsView` AppTextBack + dismiss |
| 7 | 我的应用刷新头 → 刷新记录 | `MyAppsView.refreshHeader` + `navigationDestination` |
| 8 | 我的应用「全部刷新」→ 刷新流程（屏内步骤卡） | `MyAppsView` AppPillButton，接线注释；Phase 1 无假刷新 |
| 9 | 设置文字返回 → 首页 | `SettingsView` AppTextBack + dismiss |
| 10–23 | 设置 14 子分类行 → 设置详情 | `SettingsView` NavigationLink → `CategoryDetailView(kind:)` |
| 24 | 设置「关于 LiveStore」→ 关于 | `SettingsView` NavigationLink → `AboutView` |
| 25 | 技术 → 健康检查 | `CategoryDetailView.techContent` + `navigationDestination` |
| 26 | 高级 → 查看刷新记录 | `CategoryDetailView.advancedContent` + `navigationDestination` |
| 27 | 设置详情返回 → 设置 | `CategoryDetailView` AppGlassRoundButton + dismiss |
| 28 | 关于返回 → 设置 | `AboutView` + dismiss |
| 29 | 健康返回 → 上一屏 | `HealthView` + dismiss |
| 30 | 安装返回 → 上一屏 | `InstallView` + dismiss |
| 31 | 安装「从源内安装」→ 源 | `InstallView.entryRow` NavigationLink |
| 32 | 源返回 → 上一屏 | `SourcesView` + dismiss |
| 33 | 刷新记录返回 → 上一屏 | `HistoryView` + dismiss |

10 个逻辑屏：Home / MyApps / Settings / CategoryDetail（14 分类动态单屏，
内容边界以 SCREEN_INVENTORY §4 为准）/ About / Health / Sources /
Install / History + 账户子页（`CategoryDetailKind.account`，第 10 逻辑屏）。

## 4. 颜色与字号 — 与系统语义色的冲突登记

按 UI_SPECIFICATION §3–§5：背景/分组/文字用系统语义色，
主色 `#007aff`；字号按 §4 层级；深浅模式跟随系统，无应用内切换入口。
原型色板中与系统语义色冲突处以系统语义色为准，登记如下：

| 原型变量/值 | Phase 1 采用 | 说明 |
|---|---|---|
| `--bg` `#f2f2f7` / 深色 `#000000` | `Color(.systemGroupedBackground)` | 值与系统色一致，改用语义色以跟随系统 |
| `--bg-elev` `#ffffff` / 深色 `#1c1c1e` | `Color(.secondarySystemGroupedBackground)` | 同上 |
| `--bg-inset` `#e9e9ee` / 深色 `#2c2c2e` | `Color(.systemFill)` | 内嵌灰（搜索框/分段/滑杆轨道） |
| `--label` `#111114` / 深色 `#f5f5f7` | `Color(.label)` | |
| `--label-2` `rgba(60,60,67,.62)` | `Color(.secondaryLabel)` | |
| `--label-3` `rgba(60,60,67,.40)` | `Color(.tertiaryLabel)` | |
| `--sep` `rgba(60,60,67,.14)` | `Color(.separator)` | |
| `--accent` `#007aff` | 保留 `#007aff`（`AppColors.accent`） | 无冲突 |
| `--green` `#34c759` / 开关开态绿 | 保留 `#34c759` | **待确认**：原型开态明确是绿色（非系统蓝）。Phase 1 沿用原型绿，不默改系统蓝；是否改回系统蓝由 srv 在 Phase 2+ 定夺，只改 `AppColors.toggleOn` 一处。`AppToggle.swift` 注释已标注 |
| `--orange` / `--red` | 保留 `#ff9500` / `#ff3b30` | 状态色，语义色无对应 |
| `--glass` 毛玻璃底 | `.ultraThinMaterial` | SwiftUI 规范实现，替代 CSS `backdrop-filter` |
| 健康横幅绿渐变 `#2fb350 → #1f9d43` | 保留原渐变 | 品牌/状态渐变，非结构色 |
| 剩余天数徽章、证书横幅、安装说明条、虚线按钮底色 | 保留原型 rgba 值 | 状态/提示色，非结构色 |
| 分组阴影 `0 1px 2px rgba(0,0,0,.05)` | 保留 | |

## 5. 原型缺口 → Phase 1 处理方式对照表

| 缺口（来源） | Phase 1 处理 |
|---|---|
| 弹窗/确认框/sheet（UI_SPECIFICATION §8：原型全文无 modal/sheet/dialog/confirm/alert） | **已按 iOS 规范补**：`AppSheet.swift` 提供 alert / confirmationDialog / sheet 统一包装；注释与本文档写明“非原型设计”。危险操作（删除证书、退出登录）Phase 1 为禁用态 + 门控说明，确认流程待 Phase 2+ 用本包装接线 |
| 空状态（§8：除搜索无结果与暂无更新外均无空态） | **已按 iOS 规范补**：统一 `AppEmptyState`，各业务数据区均以它 + FEATURE_INVENTORY 引用 + Pending 呈现 |
| 错误态（COMPONENT_GUIDELINES §7.3：无网络错误页/重试按钮/表单校验） | **已按 iOS 规范补**：统一 `AppErrorView`（图标 + 文案 + 可选重试按钮，无重试动作时不显示按钮） |
| 加载态（§7.4：无 spinner/骨架屏，只有进度类） | **标注 Pending 待 Phase 2+**：进度类（细线/圆圈/步骤卡）已实现；spinner/骨架屏未在原型中出现，Phase 1 不新造，待业务加载状态机定夺 |
| 健康红/橙横幅（§8：只在脚注提及，未渲染） | **已按脚注规则补**：`AppHealthBanner` 红渐变 +「Action Required」+ 中文说明、橙渐变 +「结论未定」+ 中文说明；**不得只改文字沿用绿色渐变**——三态各有独立渐变。HealthView 默认 undetermined（橙），因 Phase 1 无真实检查结果 |
| 健康脚注数字不一致（SCREEN_INVENTORY §6：脚注说“四项核心检查”，上方列出五项） | **标注 Pending 待 Phase 2+**：保留原型脚注原文；结论规则以 FEATURE_INVENTORY §2 四核 verdict 为准，待定夺后修正文案 |
| 有更新徽章/行样式（§6.5：更新区只有空态） | **标注 Pending 待 Phase 2+**：MyAppsView 更新区为 Pending 空态（§6 · 应用更新检测） |
| 应用详情页（§8：应用卡不可点） | **标注 Pending 待 Phase 2+**：`AppCard` 不加跳转，不编造详情页；待决策后接线 |
| 源详情页（§8：源行有 chevron 但无跳转） | **标注 Pending 待 Phase 2+**：SourcesView 源列表为 Pending 空态，死端 chevron 已去掉；添加源按钮禁用 + 门控说明 |
| 模块管理页（Screen 8：说明条提到「模块」中管理，原型不存在） | **标注 Pending 待 Phase 2+**：InstallView 脚注已标注；首页「模块 ›」文案与目标不匹配的存疑已在 `HomeView` 注释登记 |
| 应用列表/源/历史为空的空态 | **已按 iOS 规范补**：统一 `AppEmptyState`（见上） |
| 0–1 天/已过期剩余天数态（§6.1 未定义） | **标注 Pending 待 Phase 2+**：`AppDaysBadge` 对 ≤1 天渲染可见的“待定”灰 pill，不编造红/灰态 |
| 证书已过期红色横幅（§2.9 未定义） | **标注 Pending 待 Phase 2+**：`AppCertBanner` 只实现橙色警告变体，不编造红色样式 |
| 颜色选择器（§3.5：点按后的选择器未出现） | **标注 Pending 待 Phase 2+**：`AppColorDot` 只做颜色点外观，行标注 Pending |
| 多任务三段式滑动手势（§8：原型只有点按） | **标注 Pending 待 Phase 3**：`AppFanSwitch` 只实现点按开关外观；手势、弧线、触觉反馈留 Phase 3 按真实手势规范实现，注释写明 |
| 下载圆圈拖拽吸附与位置持久化（§5.2） | **标注 Pending 待 Phase 2**：点按展开/取消已实现；拖拽跟随、松手吸附、位置持久化留 Phase 2 按真实下载状态机实现 |
| 首页灯泡图标语义错误（§8：灯泡/问号形图标却指向“我的应用”） | **存疑待复核**：Phase 1 暂用 `square.stack` 图标，`HomeView` 注释已登记，待 srv 复核后定夺 |
| 首页「模块 ›」文案与目标不匹配（§8：可能是旧命名残留） | **存疑待定夺**：保留原型文案，`HomeView` 注释已登记 |
| 步进器无数字显示位（§3.3） | **已按 Phase 1 补**：`AppStepper` 中间显示当前值 + 单位 |
| 步骤卡取消按钮（§8：原型步骤卡上没有取消按钮） | **标注 Pending 待 Phase 2+**：步骤卡无取消按钮；如需取消需新增设计并登记 |
| 账户页无登录入口/头像/证书列表（§4.9） | **标注 Pending 待 Phase 2+**：账户子页为 Pending 空态，不填演示账户值；退出登录禁用 + 门控说明 |
| 高级死端行（§4.13：连接配置/Anisette/配对文件等只有行标题） | **标注 Pending 待 Phase 2+**：10 行去 chevron + Pending 胶囊；脚注说明其为蜂窝续签关键入口 |
| 诊断死端行（§4.14：开发者选项/实验性功能无实际入口） | **标注 Pending 待 Phase 2+**：去 chevron + Pending 胶囊；脚注说明需 debug 入口 |
| 搜索（仅首页有；设置/源/历史均无搜索） | **按原型**：只在首页实现搜索框；其他屏不补搜索 |

## 6. 占位规则执行情况

- 每个屏的业务数据区均以 `AppEmptyState` + `FEATURE_INVENTORY §<节> · <原功能名>` + Pending 呈现；
  死端行要么去掉 chevron 并标注 Pending（`AppListRow(pending: true)` 行尾胶囊），
  要么 disabled 配门控说明（`isDisabled` + `gateNote` / `AppFootnote`）。
- 未使用任何模拟业务数据：无演示应用名、无假剩余天数、无假刷新记录、
  无假账户信息、无假时间。`AppStepCard` 的流程定义只做静态步骤表，
  流程切换 chip 已删除（0 次实现）。
- 无实际作用的按钮：原型死端行已全部处理（见 §5 与各 View 注释）；
  禁用按钮均配门控说明。
- 每个占位可见地标注 Pending，无静默空白。
  例外（Phase 1 当时）：`AppRootView` 是纯导航壳，无业务数据区，故无 `AppEmptyState` 占位，
  其文件头注释已说明并含 Pending 字样。

## 7. 自查结果（2026-12-07 22:57 后，Phase 1 交付前运行）

| 检查项 | 方法 | 结果 |
|---|---|---|
| Swift 大括号平衡 | Python 逐文件括号栈检查（剔除字符串/注释） | 45 个 Swift 文件，**0 个不平衡** |
| 演示数据 | 全文 grep `Reloc\|Roam\|Gnoix\|Self Sign\|8KX2M4PQ7T\|boxtools\|成功 3 个\|今天 06:00\|Version 1.0 (53)` | **0 处真实演示数据**；仅注释中出现“演示”一词（说明禁止/来源），无演示值 |
| chip 实现次数 | grep `struct .*Chip\|class .*Chip` | **0 次**；`chip` 一词仅在 2 处注释中出现（说明删除原因） |
| 越界引用 | grep `AppState\|AppRouter\|Features/\|import Features` | **0 处类型引用**；仅注释中出现 `Core/Container` 作为接线点说明 |
| Pending 标注 | 每 View grep `pending`（不区分大小写） | About 2、AppRootView 2、CategoryDetailView 20、HealthView 6、HistoryView 1、HomeView 2、InstallView 1（含渲染文案中的 Pending）、MyAppsView 3、SettingsView 1、SourcesView 1 |
| 组件目录对照 | 逐项核对 COMPONENT_GUIDELINES §9 | 全部 1 次实现；chip 0 次；另增 `AppErrorView`、`AppSheet`（任务要求，§9 外）、`AppTheme`（支持文件） |
| 导航对照 | 逐项核对 NAVIGATION_MAP 33 条 | 33/33 已实现（见 §3；#8 全部刷新为屏内流程，无跳转） |
| 字符串覆盖 | 生成脚本断言每个 `LS("...")` key（含 InstallView 动态 key）均有 en/zh 翻译 | **243 个 key，en + zh-Hans 全覆盖，0 缺失，0 多余** |
| 构建验证 | 本机无 Swift/Xcode 工具链（`which swift` 无结果） | **未做编译验证**——需在有 Xcode 的环境做首次编译；见 §8 阻塞问题 |

## 8. 阻塞问题 / 待 parent 决策

1. **无 Swift 工具链，无法编译验证。** 本机 `swift`/`swiftc`/`xcodebuild` 均不存在，
   自查只覆盖括号平衡与 grep；45 个 Swift 文件的编译正确性未经验证。
   建议：由有 Xcode 的 agent/环境做首次编译，重点检查 `AppListRow` 泛型
   `Trailing` 枚举的 `Binding` 关联值、`AppStepCard` 的 `stepLine`、
   `CategoryDetailView` 的 `ForEach(id: \.element)` 与 `InstallView` 的元组类型。
2. **开关开态绿色待确认**（`AppColors.toggleOn`，原型绿 #34c759）：是否改回系统蓝，
   需 srv 定夺；改动只涉及一处。
3. **首页灯泡图标语义存疑**（UI_SPECIFICATION §8）：Phase 1 暂用 `square.stack`，
   待 srv 复核图标语义。
4. **首页「模块 ›」文案与目标不匹配存疑**：保留原型文案，待 Phase 2+ 决策是否改名。
5. **健康脚注“四项核心检查”与五项核心行数字不一致**：保留原型原文，待 Phase 2+ 定夺。
6. **本地 git 仓库有其他 agent 的未跟踪目录**（`App/`、`Core/`、`Features/` 等，
   另有 `.gitignore`、`xcconfigs/`）：本 agent 未碰这些目录；未 commit、未设 remote。
   提醒：`git status` 显示的未跟踪内容不全是本 agent 的，提交时请按 agent 分工甄别。
