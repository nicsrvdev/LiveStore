# Phase 7 计划 — UI 完整实现

> 基线：main `b38b97c`（CI 全绿，Release Archive IPA 已产出）。盘点结论（2026-12-08 三路只读审计）：
> Phase 7 不是换皮，是**接线工程**。组件层 35 个基本够用；底层能力都在（vendored SideSign
> 含完整登录/2FA/Anisette、minimuxer core 启动 API、安装管线双目标、步进卡模型、历史/健康
> Store），缺的是宿主侧会话/存储/UI 接线层，以及源/更新/手势三块尚无服务支撑的功能。
> 原型 Space `sideone-yuan-xing`（磁盘源码 `~/workspace/ts-spaces/sideone-yuan-xing/index.html`）
> 为 UI 唯一设计依据；phase0 四份 UI 文档为其解析。UI 改动后原型 Space 同步（不加演示标签）。
> 铁律 D-09 与 CI 防重犯五条全程适用；0 Verified 直到 Phase 8 真机。

## 现状要点（审计证据摘要）

- 壳：单页无 TabView，NavigationStack 以 Home 为根；但各屏用 `NavigationLink` 直跳绕过
  `AppRouter.path`，深链与 UI 跳转两套。`UI/Views/AppRootView.swift` 为死代码。
- 首页/侧载/证书/回环是真数据；健康页全硬编码 unknown、源页/历史页/About 致谢纯 Pending
  空态；设置详情绝大多数开关是本地假状态（不持久化、不生效）；20 处 pending 死端行、
  8 处禁用行。UI 层不引用任何 Feature Store，`RefreshCenterStoreImpl`（历史/步进卡）未注入。
- 步进卡：模型 `StepProgress.swift` 齐全，但 MyApps 渲染旧 7 步表、`currentStepIndex` 恒 nil，
  管线从未调 `advance(stage:)`。
- 登录接缝：`PortalSessionProvider` 协议在、消费侧全就绪，**无生产实现**，DI 两处传 nil。
  vendored SideSign 含 GrandSlam SRP 登录 + 2FA 回调 + Anisette 三模式 + Codable 会话模型。
- 配对接缝：`MinimuxerLoopbackProvider.connect()` 不启动 core；配对文件导入/存储完全不存在；
  刷新管线不调 connect。minimuxer `core.start(pairingFile:mountPath:preferred:)` 现成。
- D-11：管线 `.guest`/`.sideloaded` 双通，但 UI 三入口全写死 `.sideloaded`，guest 目标
  UI 不可达；侧载计数可查 `DatabaseStack.activeSideloadedApps().count`；开关不存在。
- 深链：`livestore-launch` host 未处理（生产者已在发，桌面图标点客人应用被丢弃）；
  `LCSharedUtils.launchToGuestAppWithURL:` 已实现且桥接头可见，修复一处 case。
- 原生窗口：决策函数 native 模式落回虚拟窗口+日志；base `MultitaskAppWindow.swift` 301 行
  可 vendor 约 240 行（RelaunchManager 已在 DockSupport，不重复）；缺 appView WindowGroup、
  SceneDelegate、openWindow 注入。
- 扇形：真实三段手势已 vendor 并接线在 dock 内；Home 的 `AppFanSwitch` 是点按空态占位，
  与真实扇形并存；另有纯逻辑 `FanQuickSwitchMachine` 双份实现（仅测试引用）。
- Widget/Legacy：无扩展 target；Info.plist 已声明 `INIntentsSupported` 指向不存在的实现。
  base Widget 约 1900 行 + 发布侧（widget_data.json）新工程完全没有；Legacy 是主 App 内
  handler + 2 个 intentdefinition，非独立 appex。
- i18n：非测试代码硬编码中文字符串 434 行 / 46 文件（Services 148、Runtime 72、Automation 56…），
  多为 error/reason 经 localizedDescription 进弹窗；xcstrings 现 354 key en+zh-Hans 全覆盖；
  `LS()` 在 UI 层，下层引用违反模块依赖方向，需下层本地化通道。
- P2-5：`recordInstallation` 无直接测试。P2-9：SourceManager 无实现、清理逻辑不存在、
  自身 nightly feed 尚不存在（CI 只发 IPA tag，不产 feed json）——白名单随 SourceManager
  落地同处定义 `ownFeedURLs`，own ∩ foreign = ∅ 单测钉死。
- rebrand：用户可见残留仅 JITServiceImpl 2 行解释性文案，随 i18n 处理；5 行协议/路径标识
  属 D-19 域不动。

## 波次划分（每波提交推送、CI 绿再进下一波）

### Wave 1 — 接缝闭环（登录 + 配对 + 深链）
- 深链 `livestore-launch` → `LCSharedUtils.launchToGuestApp(with:)`；多宿主 scheme
  （livestore2/3）放宽判定与否在实现时核实生产者后定，报告明说。
- `PairingFileStore`：内容存宿主沙盒 Application Support + `NSFileProtectionComplete`
  （含私钥，不放 App Group）；导入入口（连接配置页 fileImporter + 深链 pairing host +
  .plist 文件打开同路径），`PairingFileParser.parse` 校验后落盘；`connect()` 内幂等
  `core.start(...)`（mountPath 用 RuntimePaths，preferred 读 Configuration）；导入新文件
  `reinitializePairingData`；刷新管线注入前补 `connect()`；启动后 `fetchUDID()` 回写
  `Configuration.lcDeviceUDID`。无线配对（wirelessPair + PIN UI）API 现成，本波做导入
  路径，无线配对列 Wave 4 高级页一并接（不静默删功能，FEATURE_MAPPING 标注）。
- `AccountSessionService`：实现 `PortalSessionProvider` + `SigningCenterStore`
  （协议补 `signIn`）；Anisette 模式按 Configuration（customAnisetteURL 覆盖、默认远程
  `https://ani.sidestore.io`——Info.plist 已有此地址；useOnDeviceAnisette 语义实现时核实
  base 行为）；`authenticate` + 2FA continuation UI 桥（受信任设备/SMS/语音按枚举渲染）；
  `fetchTeams` 选团队（免费团队优先，无则第一个）；会话+ADI blob+teamID 存 Keychain
  （仿 KeychainCertificateStore，独立 service，WhenUnlockedThisDeviceOnly），密码不落盘，
  过期返回 nil 触发重登；登录后顺带 `registerDevice`（UDID 来自配对接缝，未真机验证标注）。
  账户页登录行 + Apple ID/密码 sheet、已登录显示名称+团队 ID、退出登录按
  keep*AfterLogout 清理。DI 两处传入同一实例。
- 测试：会话存取/过期、配对文件校验/存储、connect 幂等、深链 launch 路由。

### Wave 2 — UI 接线一（健康/历史/步进卡/About/设置壳）
- About：真实 App 图标、Bundle 派生 `Version 1.0 (N)`、致谢三行、GitHub 行保留；
  设置页版本行同改。删死代码 AppRootView。
- 健康页接真结论：进页跑健康检查、四核行 + ipsec 条件行、横幅三变体、重新检查；
  首页健康药丸与健康页同源（AppState 写入方接通）、药丸固定置顶不随滚动、去规格外排序按钮。
- 历史页接 `RefreshCenterStoreImpl.history`（注入 + 行渲染 + 空态）；刷新头改读
  historyHeader（含方式·时间·成败）；证书无数据隐藏横幅（不常驻 Pending 卡），
  AppCertBanner 补红色过期变体。
- 步进卡接模型：AppStepCard 改吃 `StepProgressState`（废 7 步表）、Store 注入 MyApps、
  管线调 `advance(stage:)`、单刷也出卡、空闲隐藏、下载步进卡、finish 后清卡；
  单卡一任务。下载细线/圆圈进度写入方核实并接通（下载管线写 AppState）。
- 设置壳：两大类可折叠 + 状态持久化、大类头换 LC/SS 真实图标、单行子分类内联判定
  （只有一个设置项的子分类直接内联渲染）。

### Wave 3 — UI 接线二（首页交互 + D-11）
- 首页「+」底部 sheet（detents，安装入口）；SideStore 跳转图标换真实图标。
- D-11 三件套：Configuration 新键（默认开）+ 签名设置开关行 + 选择 sheet +
  判定助手（关→容器；开且活动侧载 <3→弹选择；≥3→容器），接文件导入/链接导入
  两汇合点；深链链接导入无 UI 上下文——暂存待安装请求、前台呈现选择（不定直达容器，
  保持与文件/链接同一套判断）；源内入口随 Wave 4 源服务接同一助手。
- 三击底部计数显隐 Hidden Apps（先核实 DB hidden 字段，缺则补模型字段+过滤）；
  计数改总数；提示行关闭持久化；布局/排序持久化。
- 长按应用菜单 + 卡片点按启动客人应用 + 真实应用图标（客人/侧载行，图标来源
  GuestAppRecord/App 记录，缺图标才占位）。
- 下载圆圈：拖动、边缘吸附只显 %、展开胶囊、位置持久化、X 真取消（下载服务取消 API
  核实后接）；多任务入口。
- 删 Home `AppFanSwitch` 占位（真实扇形在 dock 内）；双份状态机收敛
  （FanQuickSwitchMachine 标注规格测试或删除，报告说明）。

### Wave 4 — 设置真开关 + 源服务 + 死端行清理
- 15 分类开关/步进/滑杆/分段逐项绑 Configuration 并生效（多任务模式/舞台/PiP/dock 宽度、
  续签通知、自动刷新、静默、外观、JIT 工具选择、开发者、Beta 等）；诊断三指上滑×3
  解锁手势（诊断行默认隐藏，解锁后显示）。
- SourceManager 实现：源持久化、官方源种子行（LiveStore 自更新源）、添加软件源流程、
  源详情/删除、源内应用列表与安装（接 D-11 助手）、更新检测区（MyApps「更新」分区
  真数据）；P2-9 `ownFeedURLs` 白名单与清理逻辑同处定义 + 单测钉死 own ∩ foreign = ∅；
  nightly feed 产出与否（CI 生成 feed json）不在本波改 workflow，feed URL 常量先定义、
  清理逻辑对自身 feed 免疫，报告明说 feed 产出缺口。
- 高级页死端行逐行接真页：配对文件管理（Wave 1 存储的 UI）、连接配置（已有回环页，
  改真跳转）、Anisette 服务器（列表/自定义/离线模式，复用 vendored AnisetteDataManager）、
  描述文件管理、证书管理、备份与恢复、网络发现 mDNS、SideJITServer、开发者门户、
  用户自定义；技术页错误日志/存储浏览器；存储页存储/数据管理；JIT 工具行。
  无服务支撑的行不许保留假 chevron——要么接真页，要么去掉 chevron 并在
  FEATURE_MAPPING 如实标注状态。

### Wave 5 — 原生窗口宿主 + Widget/Legacy intent
- vendor base `MultitaskAppWindow.swift` 约 240 行（不含已落地的 RelaunchManager）：
  DataManager 三字段改接新工程状态（enableMultipleWindow 读 Configuration、
  pidCallback 直传、mainWindowOpened 找等价状态）；LiveStoreApp 加 `appView`
  WindowGroup + 主组 id（启动序列只在主组跑）；轻量 SceneDelegate + openWindow 注入；
  `LCMultitaskLauncher` native 分支真调用（ObjC→Swift @objc 可见性核实）；
  closeAppOnStage 发 `MultitaskCloseWindowRequested`；点已运行应用切原生窗
  （openExistingAppWindow 等价物）；xcstrings 补 3 键。
- Widget 扩展 target：vendor AltWidget 约 1900 行适配（数据改读新工程发布的
  widget_data.json + 图标缓存，发布侧新写约 200 行从 InstalledApp 记录组装 snapshot）；
  pbxproj 新 target 参照 LiveProcess 接法（SDKROOT=iphoneos、xcconfig、Embed、例外集
  双向语义核实）；validate.py 同步组清单与 EXPECTED_DIRS 更新；verify_ipa.py EXPECTED
  扩 widget appex（scripts/ci 验收脚本，非 workflow 本体，改动报告明说）。
- Legacy intent：2 个 intentdefinition 进主 target + codegen 设置 + 2 handler 改接
  RefreshService/DatabaseStack + AppDelegate handlerFor 分发；Info.plist 声明与实现对齐。
- FEATURE_MAPPING Widget/Legacy 两行 Pending → Implemented。

### Wave 6 — i18n 统一 + P2-5 + 收尾
- 下层本地化通道：Core 放本地化入口（key+参数），Services/Runtime/Automation/App/
  Signing/Network/Features 的 434 行硬编码中文逐文件迁移到 xcstrings（en+zh-Hans），
  日志行豁免口径在计划执行时定并写明（纯日志不进 xcstrings，但 validate 防回潮检查
  须能区分）；validate.py key 完整性检查扩到全仓自有源码；新增硬编码中文防回潮检查。
- P2-5：recordInstallation 直接测试（upsert 幂等、字段刷新、非法 ID 拒绝、expiry nil
  不覆盖）。
- rebrand 收尾：JITServiceImpl 2 行文案随 i18n 改；用户可见文案 grep LiveContainer/
  SideStore 清零（ani.sidestore.io 与 D-19 协议标识除外）。
- FEATURE_MAPPING 全面核对更新（190 行状态与真实实现对齐，仍 0 Verified）；
  PROGRESS.md 记各波文件/接口/测试/CI；原型 Space 与代码同步核对。

## vendor 与新写边界
- vendor（复用成熟实现，D-09）：SideSign 登录/2FA/Anisette（已在仓内，只接线）、
  minimuxer core（D-17 原样，只调 API）、base MultitaskAppWindow、base AltWidget、
  base Legacy intentdefinition/handler 骨架。
- 新写（宿主边界层）：AccountSessionService、PairingFileStore、D-11 判定助手、
  SourceManager 实现、widget 发布侧、下层本地化通道、设置绑定层。
- 不碰：`.github/workflows/`；Dependencies/minimuxer 内部；已验收模块无理由不改。

## 专项（2026-12-08 晚，srv 指令）：蜂窝冷启动探活语义修正

来源：replycore fork 代码 + 真机控制台日志定性——蜂窝冷启动守护进程未在
49152 监听，TCP 探活被 RST 瞬间拒绝，旧探活语义把「被拒绝」算 reachable，
注入门假通、Bonjour 端口重新发现永不触发、真连接连死端口 3 次全拒报
ProfileInstall InternalError（device socket io failed）；WiFi 开关一次能刷
是因为守护进程 WiFi 时已监听。LiveStore 不照搬旧语义，专项修正：

- 三态探针 `LoopbackProbeResult`（reachable/refused/unreachable），安装/注入
  前就绪门 `ensureLoopbackReadyForInstall` 只有真连上放行；宿主探针弃用
  fork `testDeviceConnection`（RST 算通）作就绪证据，保留 `isReady`
  UDID 真握手快捷路径。健康 ping 同改：refused 不算通，文案区分未监听
  与不可达。
- 被拒绝/不可达时一次 Bonjour 端口重新发现 + 等待递增重试（总预算约
  10–15 秒，并发合并、只发现一次）。fork 无公开强制再发现入口（公开
  `network.refreshEndpoint()` 只是缓存优先轮询，强制版内部专用），宿主侧
  NWBrowser 浏览 `_remotepairing._tcp`（Info.plist 已声明），发现端口写
  `lastDiscoveredRemotePairingPort` + 会话端点 + gateway 热更新。
- 发现不到诚实报错 `NetworkError.daemonNotListening`（文案含开一次 Wi-Fi
  再关的提示，xcstrings en+zh-Hans），不报误导性 ProfileInstall 错误。
- 安装连接类失败（profileInstall+socket io failed、noDevice、noConnection、
  notReachable、muxerNotListening、connect）先走一次同一就绪门再重试一次，
  不再同死端口盲重试 3 次；非连接类立即抛错。
- 测试 `Tests/ProbeRecoveryTests` 钉死三条路径 + 健康 ping；validate.py
  加防回潮检查（refused 计入就绪 / testDeviceConnection 作证据拦截，
  负测试验证）。minimuxer fork 内部一行未改（D-17）；其内部探针与
  override 可达回调仍把 RST 算通（其信号自下节决定起已不再被模式
  判定消费）——注入门是兜底。真机验证属 Phase 8。

## 专项（2026-12-08 22:45，srv 决定）：蜂窝不做直刷，应用内走转跳

srv 原话：「LiveStore先不做蜂窝数据直接刷新目前还没找个好的方案。
如果在应用内用蜂窝数据刷新我们还是采取转跳的方式」。背景：replycore
蜂窝冷启动守护进程不监听、探活假通未找到根治方案；此前「必须保留
Silent / override 直刷」对 LiveStore 的要求被本决定覆盖（replycore
fork 不受影响）。探活修补（被拒绝≠就绪 + 端口重新发现 + 诚实报错）
保留，Wi-Fi 与转跳路径同样受益。

- 模式判定新顺序：Wi-Fi 直刷（4 步）> 四步工作流会话（快捷指令
  开关数据，锁屏续签，srv 未说动、保留原样）> TurnOffData /
  TurnOnData 转跳（6 步）。Silent 与 override 两条直刷分支及
  「直接尝试」回退一并删除——非 Wi-Fi 直连尝试即蜂窝直刷。
- Silent 开关的 Configuration 键与访问器删除，无 UI 入口，旧值
  残留也无人读取；设置里不存在能打开直刷的开关（设置「静默」
  分类是静默切换应用，与蜂窝刷新无关，未动）。override 对端 IP
  保留为回环端点（连接）配置，其可达信号不再参与模式判定。
  `isCellularRefreshEnabled` 存储保留但不再作判定门，Wave 4 绑定
  前须先定语义，不得绑成假开关、不得恢复直刷。
- 步进卡直连 4 步只剩 Wi-Fi，蜂窝走 6 步转跳形态（开关步出现）；
  `refreshDirect` 步序删除。auto-renew 在蜂窝下恒为开关模式、
  整轮跳过，绝不直刷。刷新历史的 silentCellular / directLoopback
  取值仅保留读旧记录，不再产生新记录。
- FEATURE_MAPPING 静默蜂窝刷新与 override 直连刷新两行标
  Cancelled（主动暂缓，非功能丢失）；validate.py 加防回潮检查
  （自有代码不得再出现 Silent / override 直刷判定标识）。

## 诚实接缝（Phase 7 后仍待 Phase 8 真机）
登录/2FA 真机流程、配对注入、锁屏四步、蜂窝转跳刷新（Silent/override 直刷已按 srv 2026-12-08 决定取消）、原生窗口多场景、
扇形手感、Widget 数据刷新、Legacy intent 快捷指令触发——全部 Implemented 后仍
0 Verified，真机验收 Phase 8。

## 执行记录：批次 1/2/3 与 D-20 并行方式（2026-12-09 补记）

Wave 1–6 主线落地后，后续工作改按**批次并行**推进（D-20）：协调者派多个工人
子代理并行，各自在独立 worktree/分支、只改分配文件、本地提交（nicsrvdev、
英文信息），工人不派子代理、不推送；协调者串行合并（按序 rebase/cherry-pick、
全量 validate.py、解冲突、每批一次推送、CI 绿才进下一批，不在红 main 上叠推）。
共享文件（pbxproj、Localizable.xcstrings、DI 接线、validate.py）单人负责或在
串行合并步编辑；无法无重叠拆分的工作显式排队。

- **批次 1**：源服务（SourceManager 官方种子/更新/安装交接）、原生窗口宿主
  （MultitaskAppWindow + appView WindowGroup）、Legacy intent（2 个
  intentdefinition + handler）、i18n 首切片、设置真绑定收尾；合并提交含
  DI/window group/legacy/strings 接线。
- **批次 2**：Widget 扩展 target（LiveStoreWidget + 数据发布侧
  WidgetDataPublisher，启动/刷新/安装发布 widget_data.json）、i18n 全切片
  （Services/Runtime/Automation/Network/Signing/Features/Core/App 逐层
  LocalizedText 化 + 硬编码中文防回潮）、IPA 验收扩 widget appex 与
  entitlements 校验。
- **批次 3**：文档收尾（FEATURE_MAPPING 190 行逐行对代码核对、本文补记、
  UI_SKELETON 历史提及修正）及各工人分配的收尾项；状态口径不变——
  Implemented 不等于 Verified，0 Verified 直到 Phase 8 真机。

### Linux CI

脚本/文档类改动走 Linux-only validation workflow（批次 2 落地）：在 Linux
runner 上跑 validate.py 等静态校验，不占 macOS 构建队列；Swift 编译与 IPA
归档仍走 macOS workflow。改 scripts/ 或纯文档时先过 Linux 校验，合并推送后
仍以 macOS CI 全绿为准进下一批。

### 失败重试规则（srv 2026-12-09）

失败后继续重试，但**禁止原样重提同一任务/同一修复**：每次重试必须带新信息
（认证日志的精确错误行、根因定位、同类问题批量扫描）。同一方向连败两次先停
下来诊断根因；第三次失败停工，向 srv 报告阻塞与选项，不无限循环。队列超时
类 CI 取消仍自动重跑（基础设施问题，非任务失败）。工人派发同理：失败任务
不得原样重派。
