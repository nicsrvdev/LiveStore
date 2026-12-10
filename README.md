# LiveStore

> **个人自用项目。** 本项目与 LiveContainer、SideStore 两个原项目及其作者
> **没有任何关系**，不是官方分支，也不受原作者支持。**请不要因为本项目
> 去原项目仓库提 Issue、Discussion 或 PR**；本项目的问题与原作者无关。

LiveStore 是对 **LiveContainer** 与 **SideStore** 的统一重构：把两者的
功能做进同一个独立 App，一个 Bundle ID（`com.livestore.app`）、一个
主入口，最低 iOS 17.5。当前仍在开发中，尚未完成真机验收。

## 重构说明

- 不是把两个 App 拼在一起，也不是换壳：SideStore 的签名、源、刷新等
  功能转为 App 内部的原生模块，LiveContainer 的容器运行、多任务与
  访客启动能力完整保留。
- 统一数据模型、状态、配置、日志与任务调度；成熟底层组件（签名引擎、
  访客启动核心、回环连接等）原样复用，只重构应用边界。
- **全新安装**：不迁移旧 LiveContainer / SideStore 的数据，首次使用需
  重新登录 Apple ID、重新配置。
- **证书统一**：同一份证书存入统一 Keychain，既签容器内应用，也签
  侧载应用，不再有「从 SideStore 导入/刷新证书」这类操作。
- **通用回环**：回环连接不绑定任何特定 VPN/代理工具，任意能提供本地
  回环的工具均可，地址在 App 内配置。

## 相对原版的新增功能与修改

界面与交互：

- 单页首页，无底部标签栏；顶部健康药丸、左上角「+」打开源与导入、
  设置收进右上角齿轮。
- 设置只有「容器设置」「签名设置」两个大分类，默认展开，子分类内嵌。
- 扇形快速切换：边缘药丸滑动召唤扇形图标坞，分三段手势选择、打开、
  返回主 App，当前应用带呼吸光。
- 可拖动的下载进度圆圈，吸附边缘只显示百分比，点按展开详情。
- 健康结论按四项核心真实测量给出（全过绿、失败红、未确定橙），
  不硬编码假状态。
- 标准 i18n，简体中文与英文。

签名、安装与刷新：

- 安装时可选择装为侧载应用或容器应用（源内、文件、链接导入均可）；
  侧载名额满时自动装入容器。
- 刷新历史与「上次刷新」记录；刷新过程单张步进卡显示进度。
- 源内更新列表，只列有新版本的 App，可逐个或全部更新。
- 四步蜂窝续签工作流（Begin / Continue / Finish + Step），供快捷指令
  在锁屏下完成续签；应用内蜂窝刷新走快捷指令转跳，Wi-Fi 直接刷新。
- 续签通知与到期提醒，点按通知直达对应页面；自动续签可配置间隔。
- 回环探活严格判定：连接被拒绝不算就绪，触发端口重新发现，失败时
  给出真实原因，不误报成功。
- 对端选择缓存优先，并提供可自定义的排除 IP 列表。
- 快捷指令动作（续签全部应用统一入口：Wi-Fi 直接续签、
  蜂窝返回步骤由快捷指令开关数据后继续续签；安装 IPA 等）
  与桌面小组件。

安全与工程：

- 修复 IPA 解压路径穿越（zip-slip）与 Bundle ID 路径穿越问题。
- 证书只存 Keychain，不再明文保存证书与密码。
- 全部标识改名清理：Bundle ID、App Group、钥匙串组、URL Scheme、
  Mach 服务名等与原项目完全分离，可与原版共存。

## 构建

需要 macOS + Xcode 16：

```sh
open LiveStore.xcodeproj
```

或命令行：

```sh
xcodebuild -project LiveStore.xcodeproj -scheme LiveStore -configuration Debug build
```

## 致谢

本项目站在以下开源项目与作者的工作之上，感谢他们：

- [LiveContainer](https://github.com/LiveContainer/LiveContainer) 及其作者
  —— 容器运行、访客启动与多任务能力。
- [SideStore](https://github.com/SideStore/SideStore) 团队
  —— 签名、安装、源与刷新功能。
- Chris (LitRitt) —— 资源设计。
- 开源组件：minimuxer、litehook、SideSign、CodeSignKit、AnisetteKit、
  RemotePairingKit、GSACryptoKit、ZIPFoundation、swift-crypto、
  swift-asn1、libdeflate 等。

再次说明：致谢不代表关联。原作者不对本项目负责，请勿打扰。

## 许可证

[AGPL-3.0](LICENSE)，与所基于的开源项目保持一致。
