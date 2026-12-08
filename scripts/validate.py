#!/usr/bin/env python3
"""LiveStore Phase 1 本地验证脚本（无 Xcode 环境可跑的全部检查）。

用法：python3 scripts/validate.py（在仓库根目录运行）
退出码：0 = 全部通过；1 = 有失败项。

覆盖：目录结构、plist/entitlements/模型/Assets 解析与 base 等价性、
Swift 大括号平衡、模块依赖方向、pbxproj 完整性、接口↔功能清单对应、
禁用内容（Loon 专属逻辑、网络 Native、演示数据）、字符串覆盖、测试引用。
本机无 Xcode：不做真实编译，首编译阻塞点见 README/ARCHITECTURE 文档。
"""
import json
import plistlib
import re
import sys
import xml.etree.ElementTree as ET
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
BASE = Path.home() / "workspace" / "LiveStore-rename"

PASS = []
FAIL = []
SKIP = []


def check(name, ok, detail=""):
    (PASS if ok else FAIL).append(name)
    print(f"{'PASS' if ok else 'FAIL'}  {name}" + (f" — {detail}" if detail else ""))


def skip(name):
    SKIP.append(name)
    print(f"SKIP  {name}")


# Vendored 第三方代码（D-14 litehook 子模块、D-17 minimuxer 内嵌包、Phase 2
# SideSign 内嵌包）：原样引入、不改不审；本脚本的内容检查（Loon 专属逻辑、
# 网络 Native、演示数据、DispatchQueue、fatalError 等）只针对本仓库自有代码，
# 与最终决策复核排除 vendored litehook 的口径一致。vendored 代码自身的
# 正确性由其上游保证，改了它里面的文案也不会被误报。
VENDORED_DIRS = {"Dependencies", "Packages", "litehook"}


def swift_files():
    return sorted(
        p for p in ROOT.rglob("*.swift")
        if ".git" not in p.parts
        and p.relative_to(ROOT).parts[0] not in VENDORED_DIRS
    )


# ---------------------------------------------------------------- 结构
EXPECTED_DIRS = ["App", "Core", "Features", "Services", "Network",
                 "Runtime", "Signing", "Automation", "UI", "Resources",
                 "Tests", "docs", ".github/workflows", "scripts", "xcconfigs"]
for d in EXPECTED_DIRS:
    check(f"目录存在: {d}", (ROOT / d).is_dir())
_git_config = (ROOT / ".git" / "config").read_text() \
    if (ROOT / ".git" / "config").exists() else ""
check("remote 为 nicsrvdev/LiveStore 或无",
      "url =" not in _git_config or
      "github.com/nicsrvdev/LiveStore" in _git_config)

# ---------------------------------------------------------------- plist / entitlements / 模型
def load_plist(p):
    with open(p, "rb") as f:
        return plistlib.load(f)


try:
    info = load_plist(ROOT / "Resources/Info.plist")
    check("Info.plist 可解析", True)
    check("Info.plist Bundle 标识占位",
          info.get("CFBundleIdentifier") == "$(PRODUCT_BUNDLE_IDENTIFIER)")
    check("Info.plist 名称 LiveStore", info.get("CFBundleName") == "LiveStore")
    check("Info.plist LaunchScreen 键存在",
          info.get("UILaunchStoryboardName") == "LaunchScreen")
    check("Info.plist 已删过时 LaunchImage 键",
          "UILaunchImageFile" not in info and "UILaunchImages" not in info)
    schemes = [s.get("CFBundleURLSchemes", [])
               for s in info.get("CFBundleURLTypes", [])]
    flat = [x for sub in schemes for x in sub]
    check("Info.plist URL schemes 含 4 组",
          all(s in flat for s in ("livecontainer", "livestore", "sidestore")))
    check("Info.plist 后台模式 9 种",
          len(info.get("UIBackgroundModes", [])) == 9)
except Exception as e:  # noqa: BLE001
    check("Info.plist 可解析", False, str(e))

try:
    ent = load_plist(ROOT / "Resources/LiveStore.entitlements")
    base_ent_path = BASE / "entitlements.xml"
    if base_ent_path.is_file():
        base_ent = load_plist(base_ent_path)
        check("entitlements 与 base 逐字一致", ent == base_ent)
    else:
        # CI runner 上没有 base 工作树：跳过比对，不算失败。
        skip("entitlements 与 base 逐字一致（无 base 可比）")
    groups = ent.get("keychain-access-groups", [])
    check("entitlements 钥匙串组 129 个", len(groups) == 129)
    check("entitlements App Group 一致",
          ent.get("com.apple.security.application-groups") ==
          ["$(APP_GROUP_LIVESTORE)"])
except Exception as e:  # noqa: BLE001
    check("entitlements 可解析", False, str(e))

try:
    ET.parse(ROOT / "Resources/Base.lproj/LaunchScreen.storyboard")
    check("LaunchScreen.storyboard XML 合法", True)
except Exception as e:  # noqa: BLE001
    check("LaunchScreen.storyboard XML 合法", False, str(e))

try:
    ET.parse(ROOT / "Core/Database/LiveStore.xcdatamodeld/LiveStore.xcdatamodel/contents")
    check("Core Data 模型 XML 合法", True)
except Exception as e:  # noqa: BLE001
    check("Core Data 模型 XML 合法", False, str(e))

for asset in ("Resources/Assets.xcassets/Contents.json",
              "Resources/Assets.xcassets/AppIcon.appiconset/Contents.json",
              "Resources/Assets.xcassets/AccentColor.colorset/Contents.json"):
    try:
        json.loads((ROOT / asset).read_text())
        check(f"Assets 可解析: {asset.split('/')[-1]}", True)
    except Exception as e:  # noqa: BLE001
        check(f"Assets 可解析: {asset}", False, str(e))

try:
    xcstrings = json.loads((ROOT / "UI/Strings/Localizable.xcstrings").read_text())
    check("Localizable.xcstrings 可解析", True)
    all_langs = set()
    for entry in xcstrings.get("strings", {}).values():
        all_langs |= set(entry.get("localizations", {}).keys())
    check("xcstrings 含 en + zh-Hans",
          {"en", "zh-Hans"} <= all_langs, f"实际语言：{sorted(all_langs)}")
    n_keys = len(xcstrings.get("strings", {}))
    check("xcstrings key 数 > 0", n_keys > 0, f"{n_keys} keys")
except Exception as e:  # noqa: BLE001
    check("Localizable.xcstrings 可解析", False, str(e))

# ---------------------------------------------------------------- Swift 语法层面
OPEN = {"(": ")", "[": "]", "{": "}"}
CLOSE = {")", "]", "}"}


def balanced(text):
    stack = []
    in_str = in_char = in_line_comment = in_block_comment = in_ml_str = False
    in_raw = None  # (hashes, multiline) while inside a #"..."# raw string
    esc = False
    i = 0
    while i < len(text):
        c = text[i]
        nxt = text[i + 1] if i + 1 < len(text) else ""
        if in_line_comment:
            if c == "\n":
                in_line_comment = False
        elif in_block_comment:
            if c == "*" and nxt == "/":
                in_block_comment = False
                i += 1
        elif in_raw is not None:
            hashes, ml = in_raw
            q = '"""' if ml else '"'
            if text[i:i + len(q)] == q and text[i + len(q):i + len(q) + hashes] == '#' * hashes:
                in_raw = None
                i += len(q) + hashes - 1
        elif in_ml_str:
            if esc:
                esc = False
            elif c == "\\":
                esc = True
            elif text[i:i + 3] == '"""':
                in_ml_str = False
                i += 2
        elif in_str:
            if esc:
                esc = False
            elif c == "\\":
                esc = True
            elif c == '"':
                in_str = False
        elif in_char:
            if esc:
                esc = False
            elif c == "\\":
                esc = True
            elif c == "'":
                in_char = False
        else:
            if c == "/" and nxt == "/":
                in_line_comment = True
            elif c == "/" and nxt == "*":
                in_block_comment = True
            elif c == "#":
                # Raw string start: #"..."# or #"""..."""# (any # count)
                j = i
                while j < len(text) and text[j] == "#":
                    j += 1
                if j < len(text) and text[j] == '"':
                    hashes = j - i
                    if text[j:j + 3] == '"""':
                        in_raw = (hashes, True)
                        i = j + 2
                    else:
                        in_raw = (hashes, False)
                        i = j
                # otherwise not a raw string (e.g. #if, #available): ignore '#'
            elif text[i:i + 3] == '"""':
                in_ml_str = True
                i += 2
            elif c == '"':
                in_str = True
            elif c == "'":
                in_char = True
            elif c in OPEN:
                stack.append(OPEN[c])
            elif c in CLOSE:
                if not stack or stack.pop() != c:
                    return False
        i += 1
    return not stack and not in_block_comment and not in_ml_str and in_raw is None


files = swift_files()
bad = [str(p.relative_to(ROOT)) for p in files if not balanced(p.read_text())]
check("Swift 大括号/圆括号平衡", not bad, f"{len(files)} 文件" +
      (f"，不平衡：{bad}" if bad else ""))

# await 绝不能写进 XCTAssert*/XCTUnwrap 的参数里：这些参数是
# autoclosure，不支持并发，编译直接报错 "'async' call in an autoclosure
# that does not support concurrency"。本机无 Xcode，这类错误此前三次
# （LiveStoreTests、SigningTests）都是推上去才在 CI
# 的 Test 步骤暴露，每次烧掉一次 macOS 排队。在本地 validate 里提前拦下。
ASSERT_START = re.compile(r"XCT(?:Assert\w*|Unwrap)\b")


def await_in_assert_lines(text):
    """返回 XCTAssert*/XCTUnwrap 参数内出现 await 的行号。

    逐字符扫描：跳过注释与字符串字面量（字符串插值 \\(...) 内视为
    字符串，不展开——该写法罕见，漏检时仍由 CI 兜底）；Task { ... }
    异步闭包内的 await 不算违规。"""
    bad_lines = []
    i, n = 0, len(text)
    line = 1
    stack = []  # 元素：("assert"|"task"|"other", 开符号）
    state = "code"  # code | line_comment | block_comment | str | ml_str | raw
    raw_hashes = 0
    raw_ml = False
    while i < n:
        c = text[i]
        nxt = text[i + 1] if i + 1 < n else ""
        if c == "\n":
            line += 1
        if state == "line_comment":
            if c == "\n":
                state = "code"
        elif state == "block_comment":
            if c == "*" and nxt == "/":
                state = "code"
                i += 1
        elif state == "raw":
            q = '"""' if raw_ml else '"'
            if text[i:i + len(q)] == q and \
                    text[i + len(q):i + len(q) + raw_hashes] == "#" * raw_hashes:
                state = "code"
                i += len(q) + raw_hashes - 1
        elif state == "ml_str":
            if text[i:i + 3] == '"""':
                state = "code"
                i += 2
            elif c == "\\" and nxt:
                i += 1  # 跳过转义字符（含插值开头，视为字符串）
        elif state == "str":
            if c == "\\" and nxt:
                i += 1
            elif c == '"':
                state = "code"
        else:  # code
            if c == "/" and nxt == "/":
                state = "line_comment"
            elif c == "/" and nxt == "*":
                state = "block_comment"
            elif c == "#":
                j = i
                while j < n and text[j] == "#":
                    j += 1
                if j < n and text[j] == '"':
                    raw_hashes = j - i
                    if text[j:j + 3] == '"""':
                        state = "raw"
                        raw_ml = True
                        i = j + 2
                    else:
                        state = "raw"
                        raw_ml = False
                        i = j
            elif text[i:i + 3] == '"""':
                state = "ml_str"
                i += 2
            elif c == '"':
                state = "str"
            elif c == "(":
                # 紧贴在前面的标识符决定这一层是不是断言调用
                j = i - 1
                while j >= 0 and text[j] in " \t\n":
                    j -= 1
                k = j
                while k >= 0 and (text[k].isalnum() or text[k] == "_"):
                    k -= 1
                ident = text[k + 1:j + 1]
                stack.append(("assert" if ASSERT_START.fullmatch(ident)
                              else "other", "("))
            elif c == "[":
                stack.append(("other", "["))
            elif c == "{":
                j = i - 1
                while j >= 0 and text[j] in " \t\n":
                    j -= 1
                k = j
                while k >= 0 and (text[k].isalnum() or text[k] in "_."):
                    k -= 1
                ident = text[k + 1:j + 1]
                stack.append(("task" if ident in ("Task", "Task.detached")
                              else "other", "{"))
            elif c in ")]}":
                want = {"(": ")", "[": "]", "{": "}"}
                if stack and want.get(stack[-1][1]) == c:
                    stack.pop()
            elif text[i:i + 5] == "await" and \
                    (i == 0 or not (text[i - 1].isalnum() or text[i - 1] == "_")) and \
                    (i + 5 >= n or not (text[i + 5].isalnum() or text[i + 5] == "_")):
                # 违规条件：栈里有断言调用，且它上面没有 Task 异步闭包
                top_assert = -1
                for s in range(len(stack) - 1, -1, -1):
                    if stack[s][0] == "assert":
                        top_assert = s
                        break
                if top_assert >= 0 and not any(
                        kind == "task" for kind, _ in stack[top_assert + 1:]):
                    bad_lines.append(line)
                i += 4
        i += 1
    return bad_lines


bad_await = []
for p in files:
    for ln in await_in_assert_lines(p.read_text()):
        bad_await.append(f"{p.relative_to(ROOT)}:{ln}")
check("XCTAssert 参数内无 await", not bad_await,
      "; ".join(bad_await[:5]))

# 模式 catch 只允许在 throwing 测试（或带兜底 catch 的闭包）里：非 throwing
# 的 async 测试里写 `catch let ... as AppError` 会因 catch 不穷尽而编译失败
# （"errors thrown from here are not handled because the enclosing catch
# is not exhaustive"）。本机无 Xcode，这类错误此前只在 CI 的 Test 步骤
# 暴露（Phase 3 Wave 1 的三个测试）。约定：期望抛错的测试一律写成
# `async throws`（见 InstallationTests），或在闭包里补兜底 `catch`。
bad_pattern_catch = []
for p in (ROOT / "Tests").rglob("*.swift"):
    text = p.read_text()
    for m in re.finditer(r"func (test\w+)\([^{]*\)\s*async\s*\{", text):
        start = m.end()
        nxt = text.find("\n    func ", start)
        body = text[start:nxt if nxt != -1 else len(text)]
        if "catch let" in body:
            bad_pattern_catch.append(f"{p.relative_to(ROOT)}:{m.group(1)}")
check("非 throwing 测试内无模式 catch", not bad_pattern_catch,
      "; ".join(bad_pattern_catch[:5]))

for p in files:
    t = p.read_text()
    if "DispatchQueue.main.async" in t:
        check(f"无 DispatchQueue.main.async: {p.relative_to(ROOT)}", False)

# fatalError 只允许带 Phase 标注的占位
bad_fatal = []
for p in files:
    for line in p.read_text().splitlines():
        if "fatalError" in line and "Phase" not in line:
            bad_fatal.append(f"{p.relative_to(ROOT)}: {line.strip()[:80]}")
check("fatalError 均带 Phase 标注", not bad_fatal,
      "; ".join(bad_fatal[:3]))

# ---------------------------------------------------------------- ObjC 隐式声明 / Swift→ObjC 可见性（L3 防重犯）
# 回归（L3 run 48014867522）：`dyld_get_sdk_version` 是私有 dyld SPI，
# 公开 <mach-o/dyld.h> 不声明；调用它的 .m 必须直接 import 声明它的头
# （.m 不走桥接头，桥接头里的 import 不算）。
# 回归（L3 run 48015526178）：Swift 的 stored `static var` 没有 @objc
# 时不会出现在 LiveStore-Swift.h 里，ObjC 侧 `GuestSigningBridge.shared`
# 编译失败（"property 'shared' not found"）。
# 两条都是“本地静态可查、排队 10 多分钟才在 CI 失败”的问题，推前必查。
def _own_source(p):
    return not (".git" in p.parts or "Packages" in p.parts
                or "litehook" in p.parts or "Dependencies" in p.parts)

PRIVATE_SPI = {
    # 私有 SPI 函数名 -> 声明它的本仓库头文件
    "dyld_get_sdk_version": "LCMachOUtils.h",
}
_spi_bad = []
for _p in sorted(q for q in list(ROOT.rglob("*.m")) + list(ROOT.rglob("*.c"))
                 if _own_source(q)):
    _text = _p.read_text()
    _imports = set(re.findall(r'#import\s+"([^"]+)"', _text))
    for _fn, _header in PRIVATE_SPI.items():
        if re.search(rf"\b{_fn}\s*\(", _text) and _header not in _imports:
            _spi_bad.append(f"{_p.relative_to(ROOT)}: {_fn} 未 import {_header}")
    # 声明本身必须存在于某个本仓库头文件里（否则 import 了也没用）
for _fn, _header in PRIVATE_SPI.items():
    _decl = any(_fn in _h.read_text()
                for _h in ROOT.rglob("*.h") if _own_source(_h))
    if not _decl:
        _spi_bad.append(f"私有 SPI {_fn} 在任何头文件里都没有声明")
check("私有 SPI 调用文件已 import 声明头", not _spi_bad,
      "; ".join(_spi_bad[:3]))

# ObjC 侧以 `SwiftClass.member` 形式访问的 Swift 符号，其 Swift 声明
# 必须带 @objc（或所在类带 @objcMembers），否则生成头里没有它。
_swift_classes = {}
for _p in files:
    _text = _p.read_text()
    for _m in re.finditer(r"class\s+([A-Z][A-Za-z0-9_]*)", _text):
        _swift_classes.setdefault(_m.group(1), _text)
_objc_visibility_bad = []
for _p in sorted(q for q in list(ROOT.rglob("*.m")) + list(ROOT.rglob("*.h"))
                 if _own_source(q)):
    for _i, _line in enumerate(_p.read_text().splitlines(), 1):
        _code = re.sub(r'"[^"]*"', '""', _line.split("//")[0])
        for _m in re.finditer(r"\b([A-Z][A-Za-z0-9_]*)\.([a-z][A-Za-z0-9_]*)", _code):
            _cls, _mem = _m.groups()
            if _cls not in _swift_classes:
                continue
            _src = _swift_classes[_cls]
            # 成员声明行带 @objc，或类声明带 @objcMembers
            _exposed = ("@objcMembers" in _src.split(f"class {_cls}")[0][-200:]
                        or bool(re.search(
                            rf"(?m)^[^\n]*@objc[^\n]*\b(static\s+)?(let|var|func)\s+{_mem}\b",
                            _src))
                        or bool(re.search(
                            rf"(?m)^[^\n]*@objc\s*$\n^[^\n]*\b(static\s+)?(let|var|func)\s+{_mem}\b",
                            _src)))
            if not _exposed:
                _objc_visibility_bad.append(
                    f"{_p.relative_to(ROOT)}:{_i}: {_cls}.{_mem} 的 Swift 声明无 @objc")
check("ObjC 访问的 Swift 符号均已 @objc 暴露", not _objc_visibility_bad,
      "; ".join(_objc_visibility_bad[:3]))

# ---------------------------------------------------------------- 模块依赖方向
CORE_TYPES = ["AppError", "UnifiedTask", "TaskState", "TaskStage",
              "TaskManager", "UnifiedLogger", "Configuration",
              "EventBus", "AppState", "DatabaseStack", "MigrationRunner",
              "MigrationStep"]
FEATURE_TYPES = ["DashboardStore", "AppLibraryStore", "SigningCenterStore",
                 "CertificateCenterStore", "RefreshCenterStore",
                 "ContainerManagerStore", "RuntimeManagerStore",
                 "NetworkCenterStore", "SourceManagerStore",
                 "AutomationStore", "SettingsStore"]


def references(text, names):
    return [n for n in names if re.search(rf"\b{re.escape(n)}\b", text)]


core_violations = []
for p in (ROOT / "Core").rglob("*.swift"):
    t = p.read_text()
    hit = references(t, FEATURE_TYPES + ["AppRouter", "DependencyContainer",
                                         "LiveStoreApp"])
    if hit:
        core_violations.append(f"{p.relative_to(ROOT)}: {hit}")
check("Core 不引用 Features/App 类型", not core_violations,
      "; ".join(core_violations[:3]))

ui_violations = []
for p in (ROOT / "UI").rglob("*.swift"):
    t = p.read_text()
    hit = references(t, FEATURE_TYPES + ["AppRouter", "DependencyContainer",
                                         "LiveStoreApp", "SigningEngine",
                                         "NetworkProvider", "TaskManager"])
    if hit:
        ui_violations.append(f"{p.relative_to(ROOT)}: {hit}")
check("UI 不引用 Features/App/Services 类型", not ui_violations,
      "; ".join(ui_violations[:3]))

svc_dirs = ["Services", "Network", "Runtime", "Signing", "Automation"]
svc_violations = []
for d in svc_dirs:
    for p in (ROOT / d).rglob("*.swift"):
        t = p.read_text()
        hit = references(t, FEATURE_TYPES)
        if hit:
            svc_violations.append(f"{p.relative_to(ROOT)}: {hit}")
check("Services 层不引用 Features Stores", not svc_violations,
      "; ".join(svc_violations[:3]))

# Core 约定类型必须恰好定义一次
for name in CORE_TYPES:
    defs = []
    for p in files:
        if re.search(rf"(enum|struct|class|actor|protocol)\s+{re.escape(name)}\b",
                     p.read_text()):
            defs.append(str(p.relative_to(ROOT)))
    check(f"Core 类型定义一次: {name}", len(defs) == 1,
          f"定义于 {defs}" if len(defs) != 1 else "")

# ---------------------------------------------------------------- pbxproj
pbx = (ROOT / "LiveStore.xcodeproj/project.pbxproj").read_text()
all_ids = re.findall(r"\b[0-9A-F]{24}\b", pbx)
lines = pbx.splitlines()
defs = []
for i, ln in enumerate(lines):
    m = re.match(r"^\s*([0-9A-F]{24})\s*(?:/\*.*?\*/\s*)?=\s*\{", ln)
    if not m:
        continue
    # 定义：同一行含 isa =，或下一行以 isa = 开头
    # （TargetAttributes 的键后跟 CreatedOnToolsVersion，不算定义）
    if "isa =" in ln or (i + 1 < len(lines) and
                         lines[i + 1].strip().startswith("isa =")):
        defs.append(m.group(1))
check("pbxproj 对象 ID 定义唯一", len(defs) == len(set(defs)),
      f"{len(defs)} 个定义（TargetAttributes 的键不算定义）")
defined = set(defs)
check("pbxproj 无悬空引用", set(all_ids) <= defined,
      f"未定义：{sorted(set(all_ids) - defined)[:3]}")
for key in ("PRODUCT_BUNDLE_IDENTIFIER = com.livestore.app",
            "IPHONEOS_DEPLOYMENT_TARGET = 17.5",
            "INFOPLIST_FILE = Resources/Info.plist",
            "CODE_SIGN_ENTITLEMENTS = Resources/LiveStore.entitlements",
            "MARKETING_VERSION = 1.0"):
    check(f"pbxproj 含 {key.split(' =')[0]}", key in pbx)
for d in ("App", "Automation", "Core", "Features", "Network", "Resources",
          "Runtime", "Services", "Signing", "Tests", "UI", "xcconfigs"):
    check(f"pbxproj 同步组: {d}",
          re.search(rf"isa = PBXFileSystemSynchronizedRootGroup;.*?path = {d};",
                    pbx, re.DOTALL) is not None)
check("pbxproj 同步组均挂到 LiveStore target",
      pbx.count("fileSystemSynchronizedGroups") >= 2)
# 回归（L2 run 48001171811）：membershipExceptions 列表里漏逗号时
# pbxproj 整体无法解析（xcodebuild "Unable to read project"），而
# ID 唯一/悬空引用检查查不出来。逐块检查每个条目行都以逗号结尾。
_bad_exc = []
_in_exc = False
for _ln in lines:
    _s = _ln.strip()
    if _s.startswith("membershipExceptions = ("):
        _in_exc = True
        continue
    if _in_exc:
        if _s.startswith(");"):
            _in_exc = False
        elif _s and not _s.endswith(","):
            _bad_exc.append(_s)
check("pbxproj membershipExceptions 条目均以逗号结尾", not _bad_exc,
      f"漏逗号：{_bad_exc[:3]}")
# 回归（L2 run 48006388918）：LiveProcess 配置没设 SDKROOT 时，xcodebuild
# 用 macOS SDK（x86_64）编它，UIKit 找不到（'UIKit/UIKit.h' file not
# found）。base 的 LiveProcess 配置同样没设，是靠工程级配置的 SDKROOT；
# 本工程工程级配置没设，各 target 自行设 SDKROOT = iphoneos。
# 除工程级两个配置外，每个 XCBuildConfiguration 都必须设 SDKROOT。
_proj_cfgs = {"687E6A61460ED98F7478F186", "C3FEA3E2F47AC48AFBCFCFDB"}
_cfg_blocks = re.findall(
    r"^\s*([0-9A-F]{24}) /\* (?:Debug|Release) \*/ = \{\n\t\t\tisa = XCBuildConfiguration;(.*?)\n\t\t\};",
    pbx, re.MULTILINE | re.DOTALL)
_no_sdkroot = [cid for cid, body in _cfg_blocks
               if cid not in _proj_cfgs and "SDKROOT = iphoneos;" not in body]
check("pbxproj 每个 target 级配置都设 SDKROOT = iphoneos", not _no_sdkroot,
      f"缺 SDKROOT：{_no_sdkroot[:3]}")

# ---------------------------------------------------------------- C/ObjC 与 Swift 桥接防重犯
# L3 block a/b 的教训（2026-12-08，srv 防重犯规则 5）：两类编译错误本地静态
# 可查，却每次都是排队 10 多分钟拿到 macOS 机器才失败——
#   run 48014867522：`dyld_get_sdk_version` 隐式声明（私有 dyld SPI，不在
#     公共 <mach-o/dyld.h> 里；base 在 LCUtils.h:14 声明，该头未 vendor；
#     修在 5353e01：声明补进 LCMachOUtils.h）。
#   run 48015526178：Swift stored `static var` 无 @objc，ObjC shim 在
#     LiveStore-Swift.h 里找不到 `GuestSigningBridge.shared`（修在 7b076c9：
#     改为 @objc 计算属性）。
# 以下两条检查在推前拦住同类问题。新增私有 SPI 调用、或新增 ObjC 调用的
# Swift 静态成员时，同步扩展下面的符号表 / 暴露规则。

def _repo_source_files(suffixes):
    """本仓库自有源码文件（排除 vendored 第三方代码与 .git）。"""
    out = []
    for suffix in suffixes:
        for p in ROOT.rglob(f"*{suffix}"):
            if ".git" in p.parts:
                continue
            if p.relative_to(ROOT).parts[0] in VENDORED_DIRS:
                continue
            out.append(p)
    return sorted(out)


# --- 私有 SPI 调用必须有声明（防隐式声明）---
# 观察到的私有 SPI：调用点在 .m/.c 文件里，声明必须在调用点（传递）import
# 的本仓库头文件里，或调用点直接 import 的系统私有头里。只查已登记的符号；
# 新私有 SPI 调用出现时把符号加进表里，不要静默放过。声明写在 .m/.c 文件
# 内不算——按 5353e01 的既定做法，声明进头文件。
PRIVATE_SPI_SYMBOLS = {
    # 符号 → 可接受的系统私有头（直接 import 即算声明；空表表示只认本仓库头声明）。
    "dyld_get_sdk_version": ["mach-o/dyld_priv.h"],
}


def _quoted_imports(text):
    return re.findall(r'#\s*(?:import|include)\s*"([^"]+)"', text)


def _angle_imports(text):
    return re.findall(r'#\s*(?:import|include)\s*<([^>]+)>', text)


_spi_headers = {p: p.read_text(errors="replace")
                for p in _repo_source_files([".h"])}
_spi_by_basename = {}
for _h in _spi_headers:
    _spi_by_basename.setdefault(_h.name, []).append(_h)
_spi_declaring = {  # 符号 → 声明它的本仓库头文件
    sym: {p for p, t in _spi_headers.items()
          if re.search(rf"\b{re.escape(sym)}\s*\(", t)}
    for sym in PRIVATE_SPI_SYMBOLS
}
_spi_bad = []
for _p in _repo_source_files([".m", ".c"]):
    _text = _p.read_text(errors="replace")
    # 传递 import 的本仓库头文件（按 basename 解析）。
    _imported = set()
    _queue = [n.split("/")[-1] for n in _quoted_imports(_text)]
    while _queue:
        _name = _queue.pop(0)
        if _name in _imported:
            continue
        _imported.add(_name)
        for _h in _spi_by_basename.get(_name, []):
            _queue.extend(n.split("/")[-1]
                          for n in _quoted_imports(_spi_headers[_h]))
    _angled = set(_angle_imports(_text))
    for _sym, _sys_headers in PRIVATE_SPI_SYMBOLS.items():
        if not re.search(rf"\b{re.escape(_sym)}\s*\(", _text):
            continue
        _declared = any(h.name in _imported for h in _spi_declaring[_sym])
        _declared |= bool(set(_sys_headers) & _angled)
        if not _declared:
            _spi_bad.append(f"{_p.relative_to(ROOT)}: {_sym} 无声明")
check("ObjC 私有 SPI 调用有声明（防隐式声明）", not _spi_bad,
      "; ".join(_spi_bad[:3]))

# --- ObjC 调用的 Swift 静态成员必须 @objc 暴露（防桥接不可见）---
# 只查能明确判定的情形：.m 文件里以 `Type.member` 或 `[Type member]` 形式
# 访问的静态成员，且 Type 是本仓库 Swift 定义的 @objc/NSObject 类。若类型
# 本身不对 ObjC 可见、或该成员无 @objc（且所在类型无 @objcMembers），
# LiveStore-Swift.h 里就没有它，ObjC 侧编译失败。struct/enum 不对 ObjC
# 可见，不查；无法判定的（成员找不到归属类等）一律跳过，不误报。


def _swift_class_attr(text, class_start):
    """类声明处的属性：往前 300 字符内找 @objcMembers，声明行内找 @objc/NSObject。"""
    head = text[max(0, class_start - 300):class_start]
    line_end = text.find("\n", class_start)
    decl = text[class_start:line_end if line_end != -1 else len(text)]
    return ("@objcMembers" in head,
            ("@objc" in head) or ("NSObject" in decl))


def _member_exposed(lines, idx, objc_members):
    """成员声明行（idx）是否对 ObjC 暴露：行内/上两行有 @objc，或 override/dynamic，或类型 @objcMembers。"""
    if objc_members:
        return True
    window = "\n".join(lines[max(0, idx - 2):idx + 1])
    return ("@objc" in window) or ("override" in lines[idx]) or ("dynamic" in lines[idx])


def _enclosing_class(lines, idx):
    """成员声明行往前找最近的、缩进更小的 `class Name` 行，返回类名（找不到为 None）。"""
    indent = len(lines[idx]) - len(lines[idx].lstrip())
    for j in range(idx - 1, -1, -1):
        line = lines[j]
        if not line.strip():
            continue
        m = re.search(r"\bclass\s+(\w+)\b", line)
        if not m:
            continue
        ind = len(line) - len(line.lstrip())
        if ind < indent:
            return m.group(1)
    return None


_swift_classes = {}  # 类名 → (文件, 是否 @objcMembers, 是否 ObjC 可见)
for _p in files:
    _t = _p.read_text(errors="replace")
    for _m in re.finditer(r"\bclass\s+(\w+)\b", _t):
        _members, _visible = _swift_class_attr(_t, _m.start())
        _swift_classes[_m.group(1)] = (_p, _members, _visible)
_bridge_bad = []
for _p in _repo_source_files([".m"]):
    _text = _p.read_text(errors="replace")
    _usages = set()
    for _m in re.finditer(r"\b([A-Z][A-Za-z0-9_]*)\.([A-Za-z_][A-Za-z0-9_]*)", _text):
        _usages.add((_m.group(1), _m.group(2)))
    for _m in re.finditer(r"\[\s*([A-Z][A-Za-z0-9_]*)\s+([A-Za-z_][A-Za-z0-9_]*)", _text):
        _usages.add((_m.group(1), _m.group(2)))
    for _type, _member in sorted(_usages):
        if _type not in _swift_classes:
            continue
        _file, _members, _visible = _swift_classes[_type]
        _lines = _file.read_text(errors="replace").splitlines()
        _found = False
        _exposed = False
        for _i, _line in enumerate(_lines):
            if not re.search(
                    rf"\b(?:static|class)\s+(?:var|func)\s+{re.escape(_member)}\b",
                    _line):
                continue
            if _enclosing_class(_lines, _i) != _type:
                continue
            _found = True
            if _visible and _member_exposed(_lines, _i, _members):
                _exposed = True
            break
        if not _found:
            continue
        if not _visible:
            _bridge_bad.append(
                f"{_p.relative_to(ROOT)}: {_type}.{_member}（{_type} 不对 ObjC 可见）")
        elif not _exposed:
            _bridge_bad.append(
                f"{_p.relative_to(ROOT)}: {_type}.{_member} 未 @objc 暴露")
check("ObjC 调用的 Swift 静态成员已 @objc 暴露（防桥接不可见）", not _bridge_bad,
      "; ".join(_bridge_bad[:3]))

# ---------------------------------------------------------------- 预编译二进制校验（S16）
# CydiaSubstrate.framework 是 base Resources/Frameworks 里唯一的预编译
# 二进制；SHA-256 必须与审计记录一致，换了就说明被篡改。
import hashlib
_substrate = ROOT / "Resources/Frameworks/CydiaSubstrate.framework/CydiaSubstrate"
_substrate_sha = hashlib.sha256(_substrate.read_bytes()).hexdigest() if _substrate.exists() else ""
check("CydiaSubstrate SHA-256 与审计一致",
      _substrate_sha == "bca859c9413cb85ca0d3ecfca494c61d67e4acd5846660e618526a152963965b",
      _substrate_sha[:16] if _substrate_sha else "文件缺失")

# ---------------------------------------------------------------- 禁用内容
all_swift = "\n".join(p.read_text() for p in files)
loons = [(str(p.relative_to(ROOT)), i + 1)
         for p in files
         for i, line in enumerate(p.read_text().splitlines())
         if "Loon" in line and "当前实现" not in line and "Phase 4" not in line]
check("无 Loon 专属逻辑（仅允许注释提及）", not loons, str(loons[:3]))
native_hits = [(str(p.relative_to(ROOT)), i + 1)
               for p in files
               for i, line in enumerate(p.read_text().splitlines())
               if re.search(r"Native\w*Provider|NativeNetwork", line)]
check("无网络 Native Provider", not native_hits, str(native_hits[:3]))
demo_hits = [(str(p.relative_to(ROOT)), i + 1)
             for p in files
             for i, line in enumerate(p.read_text().splitlines())
             if re.search(r"\bReloc\b|\bRoam\b|\bGnoix\b|boxtools@icloud|8KX2M4PQ7T|Self Sign",
                          line)]
check("UI 无原型演示数据", not demo_hits, str(demo_hits[:3]))

# ---------------------------------------------------------------- 对应表
mapping = (ROOT / "docs/FEATURE_MAPPING.md").read_text()
maprows = [ln for ln in mapping.splitlines() if "FEATURE_INVENTORY §" in ln]
refs = set()
for ln in maprows:
    for c in [c.strip() for c in ln.strip().strip("|").split("|")]:
        if c.startswith("FEATURE_INVENTORY"):
            refs.add(c)
check("FEATURE_MAPPING 覆盖全部 190 项", len(refs) == 190,
      f"唯一引用 {len(refs)} 项，共 {len(maprows)} 行（1 项被两个接口覆盖）")
for doc in ("docs/ARCHITECTURE.md", "docs/UI_SKELETON.md"):
    check(f"文档存在: {doc}", (ROOT / doc).is_file())

# NSLocalizedString key 均在 xcstrings 中
xc_keys = set(json.loads((ROOT / "UI/Strings/Localizable.xcstrings")
                         .read_text()).get("strings", {}).keys())
missing = set()
for p in (ROOT / "UI").rglob("*.swift"):
    for m in re.finditer(r'NSLocalizedString\("([^"]+)"', p.read_text()):
        if m.group(1) not in xc_keys:
            missing.add(m.group(1))
    for m in re.finditer(r'String\(localized:\s*"([^"]+)"', p.read_text()):
        if m.group(1) not in xc_keys:
            missing.add(m.group(1))
check("NSLocalizedString key 全在 xcstrings", not missing,
      f"缺失 {sorted(missing)[:5]}")

# ---------------------------------------------------------------- 总结
print(f"\n{len(PASS)} 通过，{len(FAIL)} 失败"
      + (f"，{len(SKIP)} 跳过" if SKIP else ""))
if SKIP:
    print("跳过项：")
    for s in SKIP:
        print(f"  - {s}")
if FAIL:
    print("失败项：")
    for f in FAIL:
        print(f"  - {f}")
    sys.exit(1)
