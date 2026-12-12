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
                 "Tests", "Widget", ".github/workflows", "scripts",
                 "xcconfigs"]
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
    check("Info.plist URL schemes 含 livestore 且无 livecontainer/sidestore 残留",
          "livestore" in flat
          and not any(s == "sidestore" or s.startswith("sidestore-")
                      or s.startswith("livecontainer") for s in flat))
    check("Info.plist 后台模式 9 种",
          len(info.get("UIBackgroundModes", [])) == 9)
except Exception as e:  # noqa: BLE001
    check("Info.plist 可解析", False, str(e))

try:
    ent = load_plist(ROOT / "Resources/LiveStore.entitlements")
    base_ent_path = BASE / "entitlements.xml"
    if base_ent_path.is_file():
        base_ent = load_plist(base_ent_path)
        _extra = dict(ent)
        _extra["keychain-access-groups"] = [
            g for g in ent.get("keychain-access-groups", [])
            if g != "$(AppIdentifierPrefix)com.livestore.app"]
        check("entitlements 与 base 一致（仅多证书规范组，P8-021）",
              _extra == base_ent)
    else:
        # CI runner 上没有 base 工作树：跳过比对，不算失败。
        skip("entitlements 与 base 逐字一致（无 base 可比）")
    groups = ent.get("keychain-access-groups", [])
    check("entitlements 钥匙串组 130 个", len(groups) == 130)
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

# Phase 7 Wave 3：当前模型版本（.xccurrentversion 指向）必须可解析，
# 且 InstalledApp 带 isHidden / iconData（隐藏应用与图标落盘）；
# 轻量迁移靠新版本 + 可选/默认值，改回旧版本会让首页显隐静默失效。
try:
    _modeld = ROOT / "Core/Database/LiveStore.xcdatamodeld"
    _current = plistlib.loads((_modeld / ".xccurrentversion").read_bytes())
    _current_name = _current["_XCCurrentVersionName"]
    _model_root = ET.parse(_modeld / _current_name / "contents").getroot()
    _installed = [e for e in _model_root.iter("entity")
                  if e.get("name") == "InstalledApp"]
    _attrs = {a.get("name") for e in _installed for a in e.iter("attribute")}
    _attempt = [e for e in _model_root.iter("entity")
                if e.get("name") == "RefreshAttempt"]
    _attempt_attrs = {a.get("name") for e in _attempt
                      for a in e.iter("attribute")}
    check("Core Data 当前模型含 isHidden/iconData",
          _current_name == "LiveStore 4.xcdatamodel"
          and {"isHidden", "iconData"} <= _attrs
          and "expirationDate" in _attempt_attrs,
          f"当前={_current_name}，属性={sorted(_attrs)}")
except Exception as e:  # noqa: BLE001
    check("Core Data 当前模型含 isHidden/iconData", False, str(e))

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
    # 防占位文案回潮（Phase 8 真机截图）：任一语言的本地化值不得含
    # 开发占位词。只查值不查键名（NotWired 等键名保留）；Pending
    # 大小写敏感，小写 pending（如 pending notifications）是正常文案。
    _banned = ("FEATURE_INVENTORY", "Pending", "未接线")
    _hits = []

    def _scan_values(node, key, lang):
        if isinstance(node, dict):
            unit = node.get("stringUnit")
            if isinstance(unit, dict) and isinstance(unit.get("value"), str):
                for word in _banned:
                    if word in unit["value"]:
                        _hits.append(f"{key} [{lang}] 含 {word}: {unit['value']}")
            for child in node.values():
                _scan_values(child, key, lang)
        elif isinstance(node, list):
            for child in node:
                _scan_values(child, key, lang)

    for _key, _entry in xcstrings.get("strings", {}).items():
        for _lang, _loc in (_entry.get("localizations") or {}).items():
            _scan_values(_loc, _key, _lang)
    check("xcstrings 值无占位文案 (FEATURE_INVENTORY/Pending/未接线)",
          not _hits, "；".join(_hits[:10]))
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

# UNUserNotificationCenterDelegate 禁止 async 版方法（1.0 (18) 真机回归）：
# 非 @MainActor 类的 async 代理方法在协作线程池恢复，编译器桥接在恢复
# 线程上调用 UIKit completion block，抛 "Call must be made on main
# thread"。一律用 completion-handler 版并切主线程调用 completion。
bad_async_delegate = []
for p in files:
    t = p.read_text()
    if "UNUserNotificationCenterDelegate" not in t:
        continue
    for m in re.finditer(
            r"func userNotificationCenter\([^)]*\)\s*async\b", t, re.S):
        bad_async_delegate.append(str(p.relative_to(ROOT)))
check("通知代理无 async 版方法", not bad_async_delegate,
      "; ".join(sorted(set(bad_async_delegate))[:5]))

# addAppID 的 name 必须经 AppIDNameSanitizer 清洗（1.0 (18) 真机回归）：
# 门户只接受字母数字+空格，带点号的 Bundle ID 当 name 首次注册必被拒。
bad_appid_name = []
for p in files:
    t = p.read_text()
    for m in re.finditer(r"addAppID\(\s*withName:\s*([^\n,]+)", t):
        if "AppIDNameSanitizer" not in m.group(1):
            bad_appid_name.append(f"{p.relative_to(ROOT)}: {m.group(1).strip()[:60]}")
check("addAppID name 均经清洗", not bad_appid_name,
      "; ".join(bad_appid_name[:5]))

# 行首 ?. 可选链会被 Swift 解析成三元表达式（CI 48475039375 回归：
# await x?.y()\n?.z 编译失败 expected ':' after '? ...'）。
bad_optional_chain = []
for p in files:
    for ln, line in enumerate(p.read_text().splitlines(), 1):
        if re.match(r"\s*\?\.", line):
            bad_optional_chain.append(f"{p.relative_to(ROOT)}:{ln}")
check("无行首 ?. 可选链", not bad_optional_chain,
      "; ".join(bad_optional_chain[:5]))

# @escaping 不能写在 Optional 闭包类型里（Build #211 回归：P8-053 的
# `enableJITAction: (@escaping (String) async throws -> Void)?` 在 CI
# 编译失败 "closure is already escaping in optional type argument"；
# Optional 闭包本身已是 escaping，去掉 @escaping 即可）。`((@escaping ...`
# 这种内层闭包参数里的 @escaping 是合法的，不拦。
bad_optional_escaping = []
for p in files:
    for ln, line in enumerate(p.read_text().splitlines(), 1):
        if re.search(r"(?<!\()\(@escaping", line) and ")?" in line:
            bad_optional_escaping.append(f"{p.relative_to(ROOT)}:{ln}")
check("Optional 闭包类型里无 @escaping", not bad_optional_escaping,
      "; ".join(bad_optional_escaping[:5]))

# 字典类型不能用 [] 初始化（Build #213 回归：P8-060 的
# `[UUID: DownloadProgressDelegate] = []` 在 CI 编译失败
# "use [:] to get an empty dictionary literal"；[] 是数组字面量，
# 字典空字面量必须是 [:]）。数组 / Set 的 `= []` 是合法的，不拦。
bad_dict_literal = []
for p in files:
    for ln, line in enumerate(p.read_text().splitlines(), 1):
        if re.search(r"\[[A-Za-z0-9_.]+:\s*[^\]]+\]\s*=\s*\[\]", line):
            bad_dict_literal.append(f"{p.relative_to(ROOT)}:{ln}")
check("字典类型不用 [] 初始化", not bad_dict_literal,
      "; ".join(bad_dict_literal[:5]))

# healthVerdict 比较只用合法 case（Build #214 回归：P8-056 的
# `healthVerdict == .red` 在 CI 编译失败 "cannot convert value of
# type 'HealthVerdict' to expected argument type 'Color'"；HealthVerdict
# 没有 .red，健康红对应 .unhealthy，.red 被编译器当成 Color.red）。
# 合法 case：unknown / healthy / degraded / unhealthy。
_valid_health_cases = {"unknown", "healthy", "degraded", "unhealthy"}
bad_health_case = []
for p in files:
    for ln, line in enumerate(p.read_text().splitlines(), 1):
        for _m in re.finditer(r"healthVerdict\s*==\s*\.(\w+)", line):
            if _m.group(1) not in _valid_health_cases:
                bad_health_case.append(
                    f"{p.relative_to(ROOT)}:{ln} .{_m.group(1)}")
check("healthVerdict 只用合法 case", not bad_health_case,
      "; ".join(bad_health_case[:5]))

# AppCard 调用点实参顺序与 init 声明一致（Build #218 回归：P8-063
# 的滑块提交把 `iconGridScale:` 写在 `isRunning:` 前面，CI 编译失败
# "argument 'isRunning' must precede argument 'iconGridScale'"；Swift
# 要求调用点实参与声明顺序一致，init 里 isRunning 在 iconGridScale
# 之前，所以调用点 iconGridScale 必须在 isRunning 之后）。
bad_appcard_arg_order = []
for p in files:
    _lines = p.read_text().splitlines()
    _depth = 0
    _in_call = False
    _is_running_ln = None
    _grid_scale_ln = None
    for _ln, _line in enumerate(_lines, 1):
        if not _in_call:
            if "AppCard(" not in _line:
                continue
            _in_call = True
            _depth = _line.count("(") - _line.count(")")
            _is_running_ln = None
            _grid_scale_ln = None
        else:
            _depth += _line.count("(") - _line.count(")")
        if re.search(r"\bisRunning\s*:", _line):
            _is_running_ln = _ln
        if re.search(r"\biconGridScale\s*:", _line):
            _grid_scale_ln = _ln
        if _depth <= 0:
            _in_call = False
            if (_grid_scale_ln is not None and _is_running_ln is not None
                    and _grid_scale_ln < _is_running_ln):
                bad_appcard_arg_order.append(
                    f"{p.relative_to(ROOT)}:{_grid_scale_ln} "
                    "iconGridScale 在 isRunning 前")
check("AppCard 调用点 iconGridScale 在 isRunning 之后",
      not bad_appcard_arg_order,
      "; ".join(bad_appcard_arg_order[:5]))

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

# 回归（L3 run 48017759408）：`LCTXMScript.m` 用 `#import <IOKit/...>`
# 调 IOKit 函数，但 app target 没链接 IOKit.framework，链接失败
# ("Undefined symbols ... _IORegistryEntryFromPath ... in LCTXMScript.o")。
# 静态检查：app target 编译的 ObjC 文件（Runtime/ 除 TweakLoader/
# ——后者属 TweakLoader.dylib target）里 `#import <Framework/...>` 用
# 到的框架，必须有链接来源：本仓库某处 `@import Framework`（模块自
# 动链接）、某 Swift 文件 `import Framework`（同理）、属 libSystem
# 附带（无需单独链接）、或 pbxproj 里显式 `-framework Framework`。
_LIBSYSTEM_FRAMEWORKS = {
    # libSystem / libobjc 附带：符号在 libSystem.dylib，无需链接框架
    "CommonCrypto", "Darwin", "mach", "objc", "xpc",
    # Swift 侧 import 即自动链接，ObjC #import 只是补声明
    "Foundation", "UIKit", "CoreGraphics", "Security",
}
_pbx_text = (ROOT / "LiveStore.xcodeproj/project.pbxproj").read_text()
# OTHER_LDFLAGS 里 "-framework" 与框架名是两个独立的列表项（各占一行），
# 不能用 `-framework\s+Name` 的单行正则；取 "-framework" 后紧跟的下一项。
_linked_fw = set(re.findall(r'"-framework",\s*"([A-Za-z0-9_]+)"', _pbx_text))
_atimported_fw = set()
_swiftimported_fw = set()
for _p in files:
    _t = _p.read_text()
    _swiftimported_fw |= set(re.findall(r"^import\s+([A-Za-z0-9_]+)\s*$", _t, re.M))
for _p in sorted(q for q in ROOT.rglob("*.m") if _own_source(q)):
    _t = _p.read_text()
    _atimported_fw |= set(re.findall(r"@import\s+([A-Za-z0-9_]+)\s*;", _t))
_fw_bad = []
_app_m = [q for q in ROOT.rglob("*.m")
         if _own_source(q) and str(q.relative_to(ROOT)).startswith("Runtime/")
         and "TweakLoader" not in q.parts]
for _p in sorted(_app_m):
    _t = _p.read_text()
    for _fw in sorted(set(re.findall(r"#import\s+<([A-Za-z0-9_]+)/", _t))):
        if (_fw not in _LIBSYSTEM_FRAMEWORKS
                and _fw not in _atimported_fw
                and _fw not in _swiftimported_fw
                and _fw not in _linked_fw):
            _fw_bad.append(f"{_p.relative_to(ROOT)}: #{_fw} 无链接来源")
check("ObjC #import 的框架均有链接来源", not _fw_bad,
      "; ".join(_fw_bad[:3]))

# ---------------------------------------------------------------- 模块依赖方向
CORE_TYPES = ["AppError", "UnifiedTask", "TaskState", "TaskStage",
              "TaskManager", "UnifiedLogger", "Configuration",
              "AppState", "DatabaseStack", "MigrationRunner",
              "MigrationStep"]
FEATURE_TYPES = ["SigningCenterStore", "RefreshCenterStore",
                 "RuntimeManagerStore", "NetworkCenterStore",
                 "SourceManagerStore"]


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
          "Runtime", "Services", "Signing", "Tests", "UI", "Widget",
          "xcconfigs"):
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
# 编译上下文审计：base 工程级 ARC=YES，TweakLoader 靠继承；新工程
# 工程级无 ARC，TweakLoader 若不在 target 级显式开启就会以 MRC 编译，
# Localization.m 还会与 App 侧形成双内存模型。钉死 Debug/Release 两配置。
_cfg_body_by_id = {cid: body for cid, body in _cfg_blocks}
_tweakloader_cfg_ids = []
_tweakloader_list_m = re.search(
    r'/\* Build configuration list for PBXNativeTarget "TweakLoader" \*/ = \{'
    r".*?buildConfigurations = \((.*?)\);",
    pbx, re.DOTALL)
if _tweakloader_list_m:
    _tweakloader_cfg_ids = re.findall(
        r"\b([0-9A-F]{24})\b", _tweakloader_list_m.group(1))
_tweakloader_arc_bad = [
    cid for cid in _tweakloader_cfg_ids
    if "CLANG_ENABLE_OBJC_ARC = YES;" not in _cfg_body_by_id.get(cid, "")
    or "CLANG_ENABLE_OBJC_WEAK = YES;" not in _cfg_body_by_id.get(cid, "")
]
check("TweakLoader Debug/Release 均开 ARC + weak",
      len(_tweakloader_cfg_ids) == 2 and not _tweakloader_arc_bad,
      f"配置={_tweakloader_cfg_ids}，缺失={_tweakloader_arc_bad}")
# 编译上下文审计：SideStore/base 为 SWIFT_ENABLE_EXPLICIT_MODULES=NO；
# App 的 import MinimuxerCommon 靠 Minimuxer 的 public import 再导出。
# 钉死工程级 Debug/Release，避免新工具链默认变化时传递 import 爆掉；
# 也不允许 target 级悄悄改回 YES。
_explicit_modules_bad = [
    cid for cid in _proj_cfgs
    if "SWIFT_ENABLE_EXPLICIT_MODULES = NO;" not in _cfg_body_by_id.get(cid, "")
]
_explicit_modules_yes = [
    cid for cid, body in _cfg_blocks
    if "SWIFT_ENABLE_EXPLICIT_MODULES = YES;" in body
]
check("显式模块模式钉死为 NO",
      not _explicit_modules_bad and not _explicit_modules_yes,
      f"工程级缺失={_explicit_modules_bad}，target 级 YES={_explicit_modules_yes}")
# 编译上下文审计：原工程 Debug 定义 DEBUG=1 / Swift DEBUG，新工程此前
# 全无，LCBootstrap.m 的 callAppMain 永不编译，迁入的 #if DEBUG 代码会
# 静默走错分支。工程级 Debug 必须定义，Release 必须不定义。
_project_debug_body = _cfg_body_by_id.get("687E6A61460ED98F7478F186", "")
_project_release_body = _cfg_body_by_id.get("C3FEA3E2F47AC48AFBCFCFDB", "")
check("DEBUG 条件仅在工程级 Debug 定义",
      '"DEBUG=1"' in _project_debug_body
      and "SWIFT_ACTIVE_COMPILATION_CONDITIONS = DEBUG;" in _project_debug_body
      and '"DEBUG=1"' not in _project_release_body
      and "SWIFT_ACTIVE_COMPILATION_CONDITIONS" not in _project_release_body)


# 编译上下文审计：同步组例外集是双向语义。例外 target 与同步组所属
# target 相同时表示排除，不同时表示包含。litehook 组不挂任何 target，
# Runtime 组只挂 LiveStore；litehook.c 与 LiveProcess 的 16 个
# LaunchCore 文件完全靠“异 target 例外＝包含”进入 appex。若顺手把组
# 挂到对应 target，例外方向会反转并静默排除这些文件。这里按 pbxproj
# 实际结构计算有效 membership 并钉死归属。
_target_names = {}
_target_groups = {}
for _m in re.finditer(
        r"^\s*([0-9A-F]{24}) /\* ([^*]+) \*/ = \{\n"
        r"\t\t\tisa = PBXNativeTarget;(.*?)\n\t\t\};",
        pbx, re.MULTILINE | re.DOTALL):
    _tid, _tname, _body = _m.groups()
    _target_names[_tid] = _tname.strip()
    _groups_m = re.search(
        r"fileSystemSynchronizedGroups = \((.*?)\);", _body, re.DOTALL)
    _target_groups[_tname.strip()] = set(
        re.findall(r"\b([0-9A-F]{24})\b", _groups_m.group(1))
    ) if _groups_m else set()

_root_groups = {}
for _ln in lines:
    _m = re.match(
        r"^\s*([0-9A-F]{24}) /\* ([^*]+) \*/ = "
        r"\{isa = PBXFileSystemSynchronizedRootGroup;(.*)\};$",
        _ln)
    if not _m:
        continue
    _gid, _gname, _body = _m.groups()
    _exc_m = re.search(r"exceptions = \(([^)]*)\)", _body)
    _path_m = re.search(r"path = ([^;]+);", _body)
    _root_groups[_gid] = {
        "name": _gname.strip(),
        "path": _path_m.group(1).strip().strip('"') if _path_m else "",
        "exceptions": set(re.findall(r"\b([0-9A-F]{24})\b", _exc_m.group(1)))
        if _exc_m else set(),
    }

_exception_sets = {}
for _m in re.finditer(
        r"^\s*([0-9A-F]{24}) /\* [^*]+ \*/ = \{\n"
        r"\t\t\tisa = PBXFileSystemSynchronizedBuildFileExceptionSet;\n"
        r"\t\t\tmembershipExceptions = \((.*?)\n\t\t\t\);\n"
        r"\t\t\ttarget = ([0-9A-F]{24})",
        pbx, re.MULTILINE | re.DOTALL):
    _eid, _paths, _tid = _m.groups()
    _exception_sets[_eid] = {
        "target": _target_names.get(_tid, _tid),
        "paths": {
            _p.strip().strip(",").strip('"')
            for _p in _paths.splitlines() if _p.strip()
        },
    }

_group_owners = {
    _gid: {
        _tname for _tname, _gids in _target_groups.items() if _gid in _gids
    }
    for _gid in _root_groups
}
_group_by_path = {_g["path"]: _gid for _gid, _g in _root_groups.items()}


def _effective_membership(group_path, relative_path):
    _gid = _group_by_path.get(group_path)
    if _gid is None:
        return set()
    _members = set(_group_owners[_gid])
    for _eid in _root_groups[_gid]["exceptions"]:
        _exc = _exception_sets.get(_eid)
        if not _exc or relative_path not in _exc["paths"]:
            continue
        if _exc["target"] in _group_owners[_gid]:
            _members.discard(_exc["target"])
        else:
            _members.add(_exc["target"])
    return _members


_litehook_owners = _group_owners.get(_group_by_path.get("litehook"), set())
_litehook_members = _effective_membership("litehook", "src/litehook.c")
check("litehook.c 有效 membership 为 LiveStore + LiveProcess",
      not _litehook_owners
      and _litehook_members == {"LiveStore", "LiveProcess"}
      and (ROOT / "litehook/src/litehook.c").is_file(),
      f"组归属={sorted(_litehook_owners)}，文件归属={sorted(_litehook_members)}")

_liveprocess_launchcore = (
    "LaunchCore/LCBootstrap.m",
    "LaunchCore/LCMachOUtils.m",
    "LaunchCore/LCSharedUtils.m",
    "LaunchCore/dyld_bypass_validation.m",
    "LaunchCore/utils.m",
    "LaunchCore/Tweaks/Dyld.m",
    "LaunchCore/Tweaks/NSFileManager+GuestHooks.m",
    "LaunchCore/Tweaks/NSUserDefaults.m",
    "LaunchCore/Tweaks/SecItem.m",
    "LaunchCore/Tweaks/Dead10ccFix.m",
    "LaunchCore/Tweaks/IDFV.m",
    "LaunchCore/Tweaks/NSBundle+FixCydiaSubstrate.m",
    "LaunchCore/Tweaks/NSURLSessionConfiguration+GuestHooks.m",
    "LaunchCore/Tweaks/mach_excServer.c",
    "LaunchCore/LivePlugInSupport/NSExtension+GuestHooks.m",
    "LaunchCore/LivePlugInSupport/LivePlugInServer.m",
)
_runtime_owners = _group_owners.get(_group_by_path.get("Runtime"), set())
_launchcore_bad = [
    _rel for _rel in _liveprocess_launchcore
    if _effective_membership("Runtime", _rel) != {"LiveStore", "LiveProcess"}
    or not (ROOT / "Runtime" / _rel).is_file()
]
check("LiveProcess 的 16 个 LaunchCore 文件有效 membership 已钉死",
      _runtime_owners == {"LiveStore"} and not _launchcore_bad,
      f"Runtime 组归属={sorted(_runtime_owners)}，异常={_launchcore_bad}")

# Widget target membership 钉死（批次 2 接线）：Widget 组只挂
# LiveStoreWidget；共享两文件经异 target 例外包含进主 App；
# Info.plist / entitlements 经同 target 例外排除出扩展 Resources；
# Localizable.xcstrings 经 UI 组异 target 例外包含进扩展（与主
# App 共用同一张表）。方向反转会静默丢文件/丢字符串，故逐项钉死。
_widget_owners = _group_owners.get(_group_by_path.get("Widget"), set())
_ui_owners = _group_owners.get(_group_by_path.get("UI"), set())
_widget_membership_expected = {
    ("Widget", "WidgetDataModels.swift"): {"LiveStore", "LiveStoreWidget"},
    ("Widget", "Intents/RefreshAllAppsWidgetIntent.swift"):
        {"LiveStore", "LiveStoreWidget"},
    ("Widget", "LiveStoreWidgetBundle.swift"): {"LiveStoreWidget"},
    ("Widget", "Info.plist"): set(),
    ("Widget", "LiveStoreWidget.entitlements"): set(),
    ("UI", "Strings/Localizable.xcstrings"): {"LiveStore", "LiveStoreWidget"},
}
_widget_membership_bad = [
    f"{_g}/{_rel}={sorted(_effective_membership(_g, _rel))}"
    for (_g, _rel), _want in _widget_membership_expected.items()
    if _effective_membership(_g, _rel) != _want
    or not (ROOT / _g / _rel).is_file()
]
check("Widget target 有效 membership 已钉死",
      _widget_owners == {"LiveStoreWidget"}
      and _ui_owners == {"LiveStore"}
      and not _widget_membership_bad,
      f"Widget 组归属={sorted(_widget_owners)}，UI 组归属={sorted(_ui_owners)}，"
      f"异常={_widget_membership_bad}")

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
docs_hits = [(str(p.relative_to(ROOT)), i + 1)
             for p in files
             for i, line in enumerate(p.read_text().splitlines())
             if "docs/" in line]
check("代码无已移除 docs/ 引用", not docs_hits, str(docs_hits[:3]))

# NSLocalizedString key 均在 xcstrings 中
xc_keys = set(json.loads((ROOT / "UI/Strings/Localizable.xcstrings")
                         .read_text()).get("strings", {}).keys())
missing = set()
for p in list((ROOT / "UI").rglob("*.swift")) + \
        list((ROOT / "Widget").rglob("*.swift")):
    for m in re.finditer(r'NSLocalizedString\("([^"]+)"', p.read_text()):
        if m.group(1) not in xc_keys:
            missing.add(m.group(1))
    for m in re.finditer(r'String\(localized:\s*"([^"]+)"', p.read_text()):
        if m.group(1) not in xc_keys:
            missing.add(m.group(1))
check("NSLocalizedString key 全在 xcstrings", not missing,
      f"缺失 {sorted(missing)[:5]}")

# LocalizedText / LS key 全在 xcstrings（Wave 6a 防缺键回潮：
# 下层 LocalizedText.string 与 UI LS() 的字面量 key 必须已补键）
missing_lt = set()
for top in ("UI", "Features", "Services", "Runtime", "Automation",
            "App", "Network", "Signing", "Core", "Widget"):
    for p in (ROOT / top).rglob("*.swift"):
        text = p.read_text()
        for m in re.finditer(r'LocalizedText\.string\("([^"]+)"', text):
            if m.group(1) not in xc_keys:
                missing_lt.add(m.group(1))
        for m in re.finditer(r'\bLS\("([a-z][a-zA-Z0-9_.]*\.[a-zA-Z0-9_.]+)"', text):
            if m.group(1) not in xc_keys:
                missing_lt.add(m.group(1))
        # Widget 扩展侧 WLS()：含三元选键（WLS(cond ? "a" : "b")），
        # 故扫 WLS(...) 括号内全部点分 key 形态字面量。
        for m in re.finditer(r'\bWLS\(', text):
            _depth, _i = 1, m.end()
            while _i < len(text) and _depth:
                if text[_i] == "(":
                    _depth += 1
                elif text[_i] == ")":
                    _depth -= 1
                _i += 1
            for _km in re.finditer(
                    r'"([a-z][a-zA-Z0-9_.]*\.[a-zA-Z0-9_.]+)"',
                    text[m.end():_i]):
                if _km.group(1) not in xc_keys:
                    missing_lt.add(_km.group(1))
        # AppIntent 标题等 LocalizedStringResource 两种形态：
        # LocalizedStringResource("key") 与 = "key"（属性类型推断）。
        for m in re.finditer(r'LocalizedStringResource\("([^"]+)"', text):
            if m.group(1) not in xc_keys:
                missing_lt.add(m.group(1))
        for m in re.finditer(
                r'LocalizedStringResource\s*=\s*"([a-z][a-zA-Z0-9_.]*\.[a-zA-Z0-9_.]+)"',
                text):
            if m.group(1) not in xc_keys:
                missing_lt.add(m.group(1))
check("LocalizedText/LS/WLS key 全在 xcstrings", not missing_lt,
      f"缺失 {sorted(missing_lt)[:5]}")

# ---------------------------------------------------------------- 防重犯（Phase 4 run 48020909961）
# LoopbackConfigViewModel 的 switch 漏了 NetworkStatus.connecting，
# "switch must be exhaustive" 到 CI 才暴露（本地无 Swift 工具链）。
# 本检查把同类问题前移到本地：收集自有代码的枚举 case 集合与
# switch 的 case 标签（无 default、标签 ≥2 个）；若标签恰好是某一个
# 枚举 case 集的真子集（且只有这一个枚举是其超集，避免同名 case
# 歧义误报），则判定漏 case。
def _strip_comments_and_strings(text):
    text = re.sub(r'"(?:\\.|[^"\\])*"', '""', text)
    text = re.sub(r"//[^\n]*", "", text)
    return text

def _match_brace(text, open_idx):
    depth = 0
    for i in range(open_idx, len(text)):
        if text[i] == "{":
            depth += 1
        elif text[i] == "}":
            depth -= 1
            if depth == 0:
                return i
    return len(text) - 1

def _top_level_lines(body):
    depth = 0
    for ln in body.splitlines():
        if depth == 0:
            yield ln
        depth += ln.count("{") - ln.count("}")

def _split_top_level_commas(text):
    # 按顶层逗号切分：关联值 / 泛型参数里的逗号不算分隔符
    #（如 `case result(title: String, message: String)` 只有一个 case）。
    parts, depth, cur = [], 0, ""
    for ch in text:
        if ch in "([<":
            depth += 1
        elif ch in ")]>":
            depth = max(0, depth - 1)
        if ch == "," and depth == 0:
            parts.append(cur)
            cur = ""
        else:
            cur += ch
    parts.append(cur)
    return parts

_enum_cases = {}
_enum_dupes = set()
for _p in files:
    _t = _strip_comments_and_strings(_p.read_text())
    for _m in re.finditer(r"\benum\s+(\w+)\s*(?::[^{]*)?\{", _t):
        _name = _m.group(1)
        _body = _t[_m.end():_match_brace(_t, _m.end() - 1)]
        _cases = set()
        for _ln in _top_level_lines(_body):
            _cm = re.match(r"\s*case\s+([^\n]+)", _ln)
            if not _cm:
                continue
            for _part in _split_top_level_commas(_cm.group(1)):
                _pm = re.match(r"\s*(\w+)", _part)
                if _pm:
                    _cases.add(_pm.group(1))
        if not _cases:
            continue
        if _name in _enum_cases and _enum_cases[_name] != _cases:
            _enum_dupes.add(_name)
        else:
            _enum_cases[_name] = _cases
for _name in _enum_dupes:
    _enum_cases.pop(_name, None)

_switch_hits = []
for _p in files:
    _t = _strip_comments_and_strings(_p.read_text())
    for _m in re.finditer(r"\bswitch\b[^{]*\{", _t):
        _open = _m.end() - 1
        _body = _t[_open + 1:_match_brace(_t, _open)]
        _labels = set()
        _has_default = False
        for _ln in _top_level_lines(_body):
            _s = _ln.strip()
            if re.match(r"default\s*:", _s):
                _has_default = True
                continue
            _cm = re.match(r"case\s+(.+):", _s)
            if _cm:
                _head = _cm.group(1).split(" where ")[0]
                for _part in _split_top_level_commas(_head):
                    _lm = re.search(r"\.(\w+)", _part)
                    if _lm:
                        _labels.add(_lm.group(1))
        if _has_default or len(_labels) < 2:
            continue
        _supersets = [(_n, _cs) for _n, _cs in _enum_cases.items()
                      if _labels <= _cs]
        if len(_supersets) == 1 and _labels != _supersets[0][1]:
            _missing = sorted(_supersets[0][1] - _labels)
            _line = _t[:_m.start()].count("\n") + 1
            _switch_hits.append(
                f"{_p.relative_to(ROOT)}:{_line} switch 漏 "
                f"{_supersets[0][0]} 的 {_missing}")
check("switch 覆盖枚举全部 case（无 default 时）", not _switch_hits,
      str(_switch_hits[:3]))

# 防重犯（CI 48022422229 / 48025478252）：测试里构造 RuntimeServiceImpl
# 必须注入 classicRelauncher。默认的真实 relauncher 会重开本 App 并在
# completion handler 里 raise(SIGKILL)，异步杀掉测试宿主，失败随机落在
# 当时正在跑的测试上（0.000 秒、无断言详情），极难定位。
_relauncher_hits = []
for _p in files:
    if "Tests" not in _p.parts:
        continue
    _t = _strip_comments_and_strings(_p.read_text())
    for _m in re.finditer(r"\bRuntimeServiceImpl\s*\(", _t):
        _depth, _i = 1, _m.end()
        while _i < len(_t) and _depth:
            if _t[_i] == "(":
                _depth += 1
            elif _t[_i] == ")":
                _depth -= 1
            _i += 1
        _args = _t[_m.end():_i]
        # 必须传非空闭包/记录器；裸传可空变量（classicRelauncher,）
        # 等于没注入，nil 时仍会走真实 relauncher。
        if not re.search(r"classicRelauncher\s*:\s*(?!classicRelauncher\s*[,)])\S", _args):
            _line = _t[:_m.start()].count("\n") + 1
            _relauncher_hits.append(f"{_p.relative_to(ROOT)}:{_line}")
check("测试构造 RuntimeServiceImpl 注入 classicRelauncher",
      not _relauncher_hits, str(_relauncher_hits[:3]))

# 防重犯（CI 48031093238）：iOS 26 SDK 才有的符号（glassEffect /
# UIGlassEffect）在 CI 的 Xcode 16.4（iOS 18.5 SDK）里根本不存在，
# #available 挡不住编译期 unknown symbol。引用它们的文件必须带
# #if compiler(>=6.2) 编译期守卫（Swift 6.2 = Xcode 26 / iOS 26 SDK）。
_glass_hits = []
for _p in files:
    _t = _strip_comments_and_strings(_p.read_text())
    if re.search(r"\bglassEffect\b|\bUIGlassEffect\b", _t) and \
            "#if compiler(>=6.2)" not in _t:
        _glass_hits.append(str(_p.relative_to(ROOT)))
check("iOS 26 符号带 compiler(>=6.2) 守卫", not _glass_hits,
      str(_glass_hits[:3]))

# 编译上下文审计：Xcode 以 workspace 级 Package.resolved 为准。包内
# resolved 被 ignore 且未跟踪，不能代替工程级锁定；RemotePairingKit
# 跟 branch、ZIPFoundation 用版本范围时，CI 全新 checkout 可能漂移。
# workspace 文件必须恰好等于当前解析结果（不升级依赖）；期望值在此
# 钉死，依赖更新时须与 workspace 文件同提交更新。
_workspace_resolved_path = (
    ROOT / "LiveStore.xcodeproj/project.xcworkspace/xcshareddata/swiftpm"
    / "Package.resolved")
_expected_pins = {
    "anisettekit": {
        "identity": "anisettekit",
        "kind": "remoteSourceControl",
        "location": "https://github.com/mahee96/AnisetteKit.git",
        "state": {
            "branch": "main",
            "revision": "db8b41022697b6c19be8a5f01a1ce834145a2a26",
        },
    },
    "codesignkit": {
        "identity": "codesignkit",
        "kind": "remoteSourceControl",
        "location": "https://github.com/mahee96/CodeSignKit.git",
        "state": {
            "branch": "main",
            "revision": "d0c67710fda9a2646b9e829cb2cf443892728371",
        },
    },
    "gsacryptokit": {
        "identity": "gsacryptokit",
        "kind": "remoteSourceControl",
        "location": "https://github.com/mahee96/GSACryptoKit.git",
        "state": {
            "branch": "main",
            "revision": "eae2590eaf17fe98ce9c76b3ec2bd42b780eb123",
        },
    },
    "libdeflate": {
        "identity": "libdeflate",
        "kind": "remoteSourceControl",
        "location": "https://github.com/SideStore/libdeflate",
        "state": {
            "branch": "master",
            "revision": "da6c7dae03b78dc71af973664575e4209786fbfe",
        },
    },
    "remotepairingkit": {
        "identity": "remotepairingkit",
        "kind": "remoteSourceControl",
        "location": "https://github.com/mahee96/RemotePairingKit.git",
        "state": {
            "branch": "main",
            "revision": "e3f70d16c0c551540a533a39d540e78e5b0a60a8",
        },
    },
    "swift-asn1": {
        "identity": "swift-asn1",
        "kind": "remoteSourceControl",
        "location": "https://github.com/apple/swift-asn1.git",
        "state": {
            "revision": "9f542610331815e29cc3821d3b6f488db8715517",
            "version": "1.6.0",
        },
    },
    "swift-crypto": {
        "identity": "swift-crypto",
        "kind": "remoteSourceControl",
        "location": "https://github.com/apple/swift-crypto.git",
        "state": {
            "revision": "bb4ba815dab96d4edc1e0b86d7b9acf9ff973a84",
            "version": "4.3.1",
        },
    },
    "zipfoundation": {
        "identity": "zipfoundation",
        "kind": "remoteSourceControl",
        "location": "https://github.com/weichsel/ZIPFoundation.git",
        "state": {
            "revision": "22787ffb59de99e5dc1fbfe80b19c97a904ad48d",
            "version": "0.9.20",
        },
    },
}
try:
    _workspace_pins = {
        _pin["identity"]: _pin
        for _pin in json.loads(_workspace_resolved_path.read_text())["pins"]
    }
    _resolved_ok = _workspace_pins == _expected_pins
    _resolved_detail = (
        f"workspace={sorted(_workspace_pins)}，期望={sorted(_expected_pins)}")
except Exception as _e:  # noqa: BLE001
    _resolved_ok = False
    _resolved_detail = str(_e)
check("workspace Package.resolved 锁定当前解析版本",
      _resolved_ok, _resolved_detail)

# 编译上下文审计：LaunchCore 与 TweakLoader 各有一份同名私有头。
# 双份本身是 target 隔离需要，但内容漂移会让同一声明在不同 target
# 变成不同接口；四对头必须逐字节一致。-_viewDelegate 只允许一个
# 声明来源（MultitaskSupport/UIView+ViewDelegate.h），UIKitPrivate
# 两份副本不得再重复声明。
_duplicate_header_pairs = (
    "FoundationPrivate.h",
    "UIKitPrivate.h",
    "utils.h",
    "LCSharedUtils.h",
)
_header_hash_bad = []
for _name in _duplicate_header_pairs:
    _launch = ROOT / "Runtime/LaunchCore" / _name
    _tweak = ROOT / "Runtime/TweakLoader" / _name
    if not _launch.is_file() or not _tweak.is_file() or \
            hashlib.sha256(_launch.read_bytes()).digest() != \
            hashlib.sha256(_tweak.read_bytes()).digest():
        _header_hash_bad.append(_name)
check("四对同名私有头哈希一致", not _header_hash_bad,
      f"不一致：{_header_hash_bad}")

_view_delegate_decls = []
for _p in sorted(q for q in ROOT.rglob("*.h") if _own_source(q)):
    for _i, _line in enumerate(_p.read_text().splitlines(), 1):
        if re.match(r"\s*-\s*\(UIViewController \*\)_viewDelegate;", _line):
            _view_delegate_decls.append(f"{_p.relative_to(ROOT)}:{_i}")
check("-_viewDelegate 只有一个声明来源",
      _view_delegate_decls ==
      ["Runtime/MultitaskSupport/UIView+ViewDelegate.h:13"],
      f"声明={_view_delegate_decls}")

# ---------------------------------------------------------------- 旧协议标识防回潮（D-19）
# srv 2026-12-08 决定协议标识全改：livecontainer:// scheme 与
# livecontainer-launch/-relaunch host、App Group 数据目录 LiveContainer/、
# hideLiveContainer 键、LivePlugIn Mach 服务名、com.livecontainer 队列标签、
# SideSign com.altstore 错误域、访客 sidestore:// 拦截均已清零。
# 这类标识产生方与解析方必须同步，旧串回潮一处访客启动就断，故静态拦截。
# 扫描自有源码 + Packages/SideSign（错误域在包内）；注释行除外；
# ani.sidestore.io 是外部 Anisette 服务地址，非本应用标识，白名单放行。
_LEGACY_PROTOCOL = [
    "livecontainer://", "livecontainer-launch", "livecontainer-relaunch",
    '"livecontainer"', "hideLiveContainer", ".LiveContainer.LivePlugIn",
    "com.livecontainer", "com.altstore", "sidestore://",
    '"LiveContainer"', "@\"LiveContainer\"", "LiveContainer/",
]
_legacy_bad = []
_legacy_roots = [q for q in ROOT.rglob("*")
                 if q.is_file() and q.suffix in (".swift", ".m", ".h", ".c",
                                                 ".plist", ".xcstrings")
                 and _own_source(q)]
_legacy_roots += [q for q in (ROOT / "Packages/SideSign").rglob("*.swift")]
for _p in sorted(_legacy_roots):
    for _i, _line in enumerate(_p.read_text(errors="ignore").splitlines(), 1):
        _s = _line.strip()
        if _s.startswith(("//", "/*", "*")):
            continue
        _scan = _line.replace("ani.sidestore.io", "")
        for _needle in _LEGACY_PROTOCOL:
            if _needle in _scan:
                _legacy_bad.append(
                    f"{_p.relative_to(ROOT)}:{_i}: {_needle}")
check("旧协议标识无回潮（D-19）", not _legacy_bad,
      "; ".join(_legacy_bad[:5]))

# ---------------------------------------------------------------- UIApplication.open async 签名（Phase 5 CI 失败类）
# 新 SDK 里 `UIApplication.shared.open(url)` 解析为 async 签名，塞进
# MainActor.run 同步闭包编译失败（run 48042708139）。自有代码一律用
# completion 版 `open(_:options:completionHandler:)` 或显式 await。
_open_bad = []
for _p in swift_files():
    for _i, _line in enumerate(_p.read_text(errors="ignore").splitlines(), 1):
        if "UIApplication.shared.open(" in _line and "options:" not in _line \
                and "await" not in _line:
            _open_bad.append(f"{_p.relative_to(ROOT)}:{_i}")
check("UIApplication.open 不用同步旧签名", not _open_bad,
      "; ".join(_open_bad[:5]))

# ---------------------------------------------------------------- 测试 target 不直链 SideSign（Phase 7 Wave 1b CI 失败类）
# SideSign 是静态库，LiveStore 与 LiveStoreTests 同时链接会重复代码、
# xcodebuild 直接失败（run 48066068975）。测试经 @_exported import
# 从 LiveStore 模块拿到 SideSign 类型，不直链包产品。
_pbx = (ROOT / "LiveStore.xcodeproj/project.pbxproj").read_text(errors="ignore")
_tests_block = _pbx.split("name = LiveStoreTests;")[0].rsplit("packageProductDependencies", 1)[-1] \
    if "name = LiveStoreTests;" in _pbx else ""
check("LiveStoreTests 不直链 SideSign 静态库", "SideSign" not in _tests_block)

# ---------------------------------------------------------------- 探活语义防回潮（蜂窝冷启动专项 2026-12-08）
# 被拒绝（RST，守护进程未监听）不得再计入就绪：自有代码禁止
# `.reachable, .refused` 合并判定、reachable||refused 同行判定，
# 以及用 fork 的 testDeviceConnection 作就绪证据（它把 RST 算通）。
_probe_bad = []
for _p in swift_files():
    for _i, _line in enumerate(_p.read_text(errors="ignore").splitlines(), 1):
        _s = _line.strip()
        if _s.startswith(("//", "/*", "*")):
            continue
        if ".reachable, .refused" in _line or ".refused, .reachable" in _line:
            _probe_bad.append(f"{_p.relative_to(ROOT)}:{_i}: refused 计入就绪")
        if "== .reachable" in _line and "== .refused" in _line:
            _probe_bad.append(f"{_p.relative_to(ROOT)}:{_i}: refused 计入就绪")
        if "testDeviceConnection" in _line:
            _probe_bad.append(
                f"{_p.relative_to(ROOT)}:{_i}: testDeviceConnection 作就绪证据")
check("探活语义不回潮（refused 不算就绪）", not _probe_bad,
      "; ".join(_probe_bad[:5]))

# ---------------------------------------------------------------- 蜂窝直刷防回潮（srv 2026-12-08 22:45 决定）
# LiveStore 先不做蜂窝数据直接刷新，应用内蜂窝刷新走转跳：自有
# 代码（剥注释与字符串后）不得再出现 Silent / override 直刷的
# 模式判定标识。刷新历史的 silentCellular / directLoopback 取值
# 仅兼容旧记录，不在拦截名单；override 对端 IP 作为回环端点配置
# 保留，同样不拦。
_CELLULAR_DIRECT_TOKENS = [
    "directSilent", "directOverride", "noteSilentDirectRefresh",
    "refreshDirect", "isCellularRefreshSilent",
    "isOverridePeerReachable", "isOverridePeerSet",
]
_cellular_direct_bad = []
for _p in swift_files():
    _stripped = _strip_comments_and_strings(
        _p.read_text(errors="ignore"))
    for _i, _line in enumerate(_stripped.splitlines(), 1):
        for _token in _CELLULAR_DIRECT_TOKENS:
            if _token in _line:
                _cellular_direct_bad.append(
                    f"{_p.relative_to(ROOT)}:{_i}: {_token}")
        if re.search(r"\bisSilent\b", _line):
            _cellular_direct_bad.append(
                f"{_p.relative_to(ROOT)}:{_i}: isSilent")
    if _p.relative_to(ROOT).as_posix() == "Services/RefreshMode.swift" \
            and re.search(r"case\s+direct\b", _stripped):
        _cellular_direct_bad.append(
            "Services/RefreshMode.swift: case direct（直连回退）")
check("蜂窝直刷不回潮（srv 2026-12-08 决定）",
      not _cellular_direct_bad, "; ".join(_cellular_direct_bad[:5]))

# ---------------------------------------------------------------- 设置死端行清零（Wave 4a）
# 设置分类 / 子页不许再出现 pending 死端行或本地假开关字典：
# 开关必须直绑 Configuration，行必须接真页或去 chevron 如实标注。
_pending_bad = []
for _p in swift_files():
    _rel = _p.relative_to(ROOT).as_posix()
    if not _rel.startswith("UI/Views/"):
        continue
    for _i, _line in enumerate(_p.read_text(errors="ignore").splitlines(), 1):
        if _line.strip().startswith(("//", "/*", "*")):
            continue
        if "pending: true" in _line:
            _pending_bad.append(f"{_rel}:{_i}: pending 死端行")
_detail = (ROOT / "UI/Views/CategoryDetailView.swift").read_text(errors="ignore")
if re.search(r"\btoggles\s*:\s*\[String\s*:\s*Bool\]", _detail):
    _pending_bad.append("UI/Views/CategoryDetailView.swift: 假 toggles 字典")
check("设置死端行清零（无 pending / 假开关，Wave 4a）",
      not _pending_bad, "; ".join(_pending_bad[:5]))

# 快捷指令形态钉死（srv 2026-12-11 改版）：开始 Wi-Fi 续签 /
# 开始·继续·结束蜂窝续签（97 版 Begin/Continue/Finish + Step
# 纸条循环）为保留项；旧统一续签（应用自动判网络分流，
# RefreshAllAppsIntent / UnifiedRenewalRunner）删除不兼容、
# 不得回潮；选择应用（Widget 配置 intent，只隐藏不删定义）/
# 查看应用 ViewApp（legacy）/ 刷新指定应用同删。
_shortcut_bad = []
for _rel in ("Automation/Intents.intentdefinition",
             "Automation/ViewApp.intentdefinition",
             "Automation/LegacyIntentHandlers.swift",
             "Tests/LegacyIntentTests.swift"):
    if (ROOT / _rel).exists():
        _shortcut_bad.append(f"{_rel} 仍存在")
for _p in files:
    _text = _p.read_text(errors="ignore")
    for _sym in ("RefreshAppIntent", "LegacyIntentHandlers",
                 "LegacyRefreshAllIntentHandler",
                 "LegacyViewAppIntentHandler", "ViewAppIntent",
                 "struct RefreshAllAppsIntent", "UnifiedRenewalRunner",
                 "beginSegmented(", "intent.refreshApp."):
        if _sym in _text:
            _shortcut_bad.append(
                f"{_p.relative_to(ROOT)} 含 {_sym}")
_info = (ROOT / "Resources/Info.plist").read_text(errors="ignore")
for _sym in ("INIntentsSupported", "RefreshAllIntent",
             "ViewAppIntent"):
    if _sym in _info:
        _shortcut_bad.append(f"Info.plist 含 {_sym}")
_select = (ROOT / "Widget/Intents/SelectAppIntent.swift").read_text(
    errors="ignore")
if "static var isDiscoverable: Bool = false" not in _select:
    _shortcut_bad.append("SelectAppIntent 未隐藏（isDiscoverable）")
_refresh_intents = (ROOT / "Automation/RefreshIntents.swift").read_text(
    errors="ignore")
for _sym in ("BeginWiFiRenewalIntent",
             "BeginCellularRenewalIntent",
             "ContinueCellularRenewalIntent",
             "FinishCellularRenewalIntent",
             "CellularRenewalStepEntity", "InstallIPAIntent",
             "LiveStoreAppShortcuts"):
    if _sym not in _refresh_intents:
        _shortcut_bad.append(f"保留项 {_sym} 缺失")
check("快捷指令续签改版形态且旧统一续签删除（srv 2026-12-11）",
      not _shortcut_bad, "; ".join(_shortcut_bad[:5]))

# ---------------------------------------------------------------- 硬编码中文防回潮（批次 2）
# 非测试自有 Swift 的字符串字面量不得再出现中文用户文案：一律走
# LocalizedText / LS / WLS / LocalizedStringResource + xcstrings。
# 豁免口径（清单可核，逐项对应现存代码）：
# - 注释行（//、/* */、* 开头）：不进产品；
# - 纯日志行：logger./log./UnifiedLogger.shared./Logger(...). 的
#   debug/info/warning/error/event 调用，含跨行调用的续行
#   （按括号深度追踪）；日志只进诊断，不呈现给用户；
# - keepalive 宿主标签：CZFHostKeepAlive 的 log.event("宿主", ...)
#   属上一条日志豁免（事件分类标签，非用户文案）；
# - AppShortcut phrases：phrases: [...] 内的 Siri 触发短语按语言
#   写死是 App Intents 的要求（每种语言一条短语），不走 xcstrings。
# 测试代码不在扫描内（断言文案与替身数据允许中文）。
_ZH_LOG_START = re.compile(
    r"\b(?:logger|log|UnifiedLogger\.shared)\s*\.\s*"
    r"(?:debug|info|warning|error|event)\s*\("
    r"|\bLogger\s*\([^)]*\)\s*\.\s*(?:debug|info|warning|error)\s*\(")
_ZH_STRING = re.compile(r'"(?:\\.|[^"\\])*"')
_zh_bad = []
for _p in files:
    _rel = _p.relative_to(ROOT)
    if _rel.parts[0] == "Tests":
        continue
    # 单指令回环控制的文本参数与默认指令名是与用户快捷指令
    # 约定的协议常量（非用户文案），只豁免这一文件，下方
    # 另有检查钉死四个参数原文，防改写 / 本地化。
    if _rel.as_posix() == "Core/LoopbackControlShortcut.swift":
        continue
    _log_depth = 0
    _in_phrases = False
    _in_block_comment = False
    for _i, _line in enumerate(_p.read_text(errors="ignore").splitlines(), 1):
        _s = _line.strip()
        if _in_block_comment:
            if "*/" in _line:
                _in_block_comment = False
            continue
        if _s.startswith("/*"):
            if "*/" not in _line[2:]:
                _in_block_comment = True
            continue
        if _s.startswith(("//", "*")):
            continue
        _is_log = _log_depth > 0 or bool(_ZH_LOG_START.search(_line))
        if _is_log:
            _code = _ZH_STRING.sub('""', _line.split("//")[0])
            _log_depth = max(
                0, _log_depth + _code.count("(") - _code.count(")"))
        if "phrases:" in _line and "[" in _line:
            _in_phrases = True
        _is_phrase = _in_phrases
        if _in_phrases and "]" in _line:
            _in_phrases = False
        if _is_log or _is_phrase:
            continue
        for _m in _ZH_STRING.finditer(_line):
            if re.search(r"[\u4e00-\u9fff]", _m.group(0)):
                _zh_bad.append(f"{_rel}:{_i}: {_s[:80]}")
                break
check("非测试 Swift 无硬编码中文用户文案", not _zh_bad,
      "; ".join(_zh_bad[:5]))

# 单指令回环控制协议常量钉死：五动作文本参数与默认指令名
# 逐字不变（用户快捷指令按原文分支判断，改一字即全断）。
_loopback_control = (ROOT / "Core/LoopbackControlShortcut.swift").read_text(
    encoding="utf-8")
check("单指令回环控制文本参数原文（开回环/关回环/关回环开代理/关蜂窝/开蜂窝）",
      all(f'"{_t}"' in _loopback_control
          for _t in ("开回环", "关回环", "关回环开代理", "关蜂窝",
                     "开蜂窝", "蜂窝回环控制")))

# package_ipa.sh 必须给所有内嵌 appex 打与主 App 相同的版本/构建号，
# 否则 verify_ipa.py 的 widget build 一致性检查会在 Release 时失败
# （2026-12-09 Release run 48168424622：widget build '1' != app build '3'）。
_pkg = (ROOT / "scripts/ci/package_ipa.sh").read_text(encoding="utf-8")
check("package_ipa 给所有 appex 打版本/构建号",
      "PlugIns" in _pkg and "*.appex" in _pkg and "stamp_version" in _pkg)

# P8-001 根因防重犯：IPA 必须 ad-hoc 签名并把 entitlements 嵌进
# Mach-O，SideStore 重签时从代码签名读 entitlements 决定注册哪些
# capability/App Group；无签名 IPA 读出空 entitlements，profile 不带
# App Group，真机 entitled=[none]、共享容器不可用。
check("package_ipa ad-hoc 签名嵌入 entitlements",
      "codesign --force --sign - --entitlements" in _pkg
      and "group.com.nicsrvdev.livestore" in _pkg)

# App Group 解析防重犯（P8-001）：Configuration 与 Widget 副本都必须
# 先读 entitlements application-groups（SecTask）+ 容器可写探活，
# 不得退回「裸值 containerURL 非 nil 就用」的旧探活；数据库错误
# 必须经 DependencyContainer.databaseError 上横幅，不得只记日志。
_ag_files = {
    "Core/Configuration.swift": (ROOT / "Core/Configuration.swift").read_text(encoding="utf-8"),
    "Widget/WidgetDataModels.swift": (ROOT / "Widget/WidgetDataModels.swift").read_text(encoding="utf-8"),
}
_ag_bad = [
    name for name, text in _ag_files.items()
    if "SecTaskCopyValueForEntitlement" not in text
    or "com.apple.security.application-groups" not in text
    or "isWritableContainer" not in text
    or "entitledIdentifiers" not in text
]
check("App Group 解析含 entitlements 优先 + 可写探活（两副本）", not _ag_bad,
      ", ".join(_ag_bad))
_dc = (ROOT / "App/DependencyContainer.swift").read_text(encoding="utf-8")
_crv = (ROOT / "App/ContentRootView.swift").read_text(encoding="utf-8")
check("数据库错误上横幅（databaseError + detail 文案）",
      "databaseError" in _dc and "container.databaseError" in _crv
      and "app.database.unavailable.detail" in _crv)

# P8-009 防重犯：Anisette 客户端配置同步（Fetch v3/client_info +
# Save as Overrides）与 Reset adi.pb 两入口必须存在，且登录路径
# 必须用覆盖构造请求头与 Xcode 版本，不得退回硬编码。
_cc = (ROOT / "Features/SigningCenter/AnisetteClientConfiguration.swift").read_text(encoding="utf-8") \
    if (ROOT / "Features/SigningCenter/AnisetteClientConfiguration.swift").exists() else ""
_vm = (ROOT / "Features/Settings/SettingsDetailViewModel.swift").read_text(encoding="utf-8")
_ui = (ROOT / "UI/Views/SettingsSubpages.swift").read_text(encoding="utf-8")
_acct = (ROOT / "Features/SigningCenter/AccountSessionService.swift").read_text(encoding="utf-8")
check("Anisette 客户端配置同步入口存在（P8-009）",
      "client_info" in _vm and "fetchAnisetteClientConfiguration" in _vm
      and "saveFetchedAnisetteOverrides" in _vm
      and "settings.anisette.clientconfig.fetch" in _ui
      and "settings.anisette.clientconfig.save" in _ui)
check("Reset adi.pb 入口存在（P8-009）",
      "resetAnisetteProvisioning" in _acct and "resetAdiPb" in _vm
      and "settings.anisette.reset.adi" in _ui)
check("登录用客户端配置覆盖构造请求头与 Xcode 版本（P8-009）",
      "makeRequestHeaders()" in _acct
      and "resolvedXcodeVersion" in _acct
      and "merging(serverHeaders:" in _cc)

# P8-010 防重犯：SecureArchive 基准目录必须先解析符号链接再拼接
# 子路径校验，不得退回 standardizedFileURL 前缀不对称断言
# （真机 /var → /private/var 误杀 Payload/ 合法条目）。
_sa = (ROOT / "Services/SecureArchive.swift").read_text(encoding="utf-8")
check("SecureArchive 基准先解析符号链接（P8-010）",
      "resolvingSymlinksInPath" in _sa and "resolvedBase" in _sa)

# P8-011 防重犯：配对文件导入未启动时必须走 connect 立即应用，
# 回环页状态必须区分已应用/未应用，端口不得走本地化数字格式。
_prov = (ROOT / "Network/MinimuxerLoopbackProvider.swift").read_text(encoding="utf-8")
check("配对导入立即应用 + 已应用状态（P8-011）",
      "try await connect()" in _prov
      and "isPairingFileApplied" in (ROOT / "Features/NetworkCenter/NetworkCenterStore.swift").read_text(encoding="utf-8")
      and "loopback.pairing.applied" in (ROOT / "UI/Views/SettingsSubpages.swift").read_text(encoding="utf-8")
      and "loopback.pairing" not in (ROOT / "UI/Views/LoopbackConfigView.swift").read_text(encoding="utf-8")
      # 端口模板已改 %2$@（避千分位），调用处必须传 String(port)，
      # 传 Int 给 %@ 会 segv（Build 48245724512 三测试崩溃）。
      and 'LocalizedText.string("loopback.error.invalidEndpoint", endpoint.host, String(endpoint.port))' in _prov)

# P8-012 防重犯：路径包含判定必须走 PathContainment（先解析已存在
# 部分的符号链接再比较），不得退回 standardizedFileURL 前缀断言
# （真机 /var → /private/var 不对称误杀容器落盘路径）。
_pc = (ROOT / "Services/PathContainment.swift").read_text(encoding="utf-8")
_inst = (ROOT / "Services/InstallationServiceImpl.swift").read_text(encoding="utf-8")
_ipa = (ROOT / "Services/IPAServiceImpl.swift").read_text(encoding="utf-8")
check("路径包含判定走 PathContainment（P8-012）",
      "resolvingSymlinksInPath" in _pc
      and "PathContainment.isPath" in _inst
      and "PathContainment.isPath" in _ipa
      and "standardizedFileURL.path" not in _inst
      and "standardizedFileURL.path" not in _ipa)

# P8-013 防重犯：设置保存/确认动作必须有就近反馈——AppListRow
# 行内 spinner（isBusy）+ 卡片旁状态行（SettingsActionStatusRow /
# SettingsFeedbackRow），Anisette 状态不得只剩页底脚注。
_row = (ROOT / "UI/Components/AppListRow.swift").read_text(encoding="utf-8")
_sub = (ROOT / "UI/Views/SettingsSubpages.swift").read_text(encoding="utf-8")
_lb = (ROOT / "UI/Views/LoopbackConfigView.swift").read_text(encoding="utf-8")
check("设置动作就近反馈（P8-013）",
      "isBusy" in _row and "SettingsActionStatusRow" in _row
      and "SettingsFeedbackRow" in _sub
      and "busyActionID == .anisetteFetch" in _sub
      and "anisetteStatusMessage" not in _sub
      and "busyActionID == .saveEndpoint" in _lb
      and "busyActionID == .probe" in _lb)


# P8-015/016/008 防重犯：导入后列表自动重载（保存通知触发）、
# 导入/启动保证默认容器 + 长按容器菜单、Reset 不删 identifier。
_reload = (ROOT / "UI/Views/InstalledAppsReload.swift").read_text(encoding="utf-8")
_inst = (ROOT / "Services/InstallationServiceImpl.swift").read_text(encoding="utf-8")
_runtime = (ROOT / "Runtime/RuntimeServiceImpl.swift").read_text(encoding="utf-8")
_menu = (ROOT / "UI/Views/AppMenuActions.swift").read_text(encoding="utf-8")
_acct = (ROOT / "Features/SigningCenter/AccountSessionService.swift").read_text(encoding="utf-8")
_reset_body = _acct.split("func resetAnisetteProvisioning", 1)[1].split("func switchTeam", 1)[0]
check("导入后列表自动重载（P8-015）",
      "NSManagedObjectContextDidSave" in _reload
      and "installedAppsDidChange" in _reload)
check("导入与启动保证默认容器 + 容器菜单（P8-016）",
      "GuestContainerProvisioner.ensureDefaultContainer" in _inst
      and "GuestContainerProvisioner.ensureDefaultContainer" in _runtime
      and "case containers" in _menu)
check("Reset adi.pb 保留 identifier（P8-008）",
      "deleteAdiBlob" in _reset_body
      and "deleteIdentifier" not in _reset_body
      and "withAppleDetail" in _acct)


# P8-017/018 防重犯：药丸自动检测（NWPathMonitor）与隐藏应用验证。
_pill = (ROOT / "Features/RefreshCenter/HealthAutoCheck.swift").read_text(encoding="utf-8")
_home = (ROOT / "UI/Views/HomeView.swift").read_text(encoding="utf-8")
_auth = (ROOT / "Core/DeviceOwnerAuthenticator.swift").read_text(encoding="utf-8")
_plist = (ROOT / "Resources/Info.plist").read_text(encoding="utf-8")
check("健康药丸自动检测 + 网络变化重检（P8-017）",
      "NWPathMonitor" in _pill and "isHealthChecking" in _home or "health.status.checking" in _home)
check("隐藏应用显示前设备验证（P8-018）",
      "deviceOwnerAuthentication" in _auth
      and "NSFaceIDUsageDescription" in _plist
      and "home.auth.reason" in _home)


# P8-019/020 防重犯：客人菜单无刷新、客人签名走宿主描述文件。
_menu_actions = (ROOT / "UI/Views/AppMenuActions.swift").read_text(encoding="utf-8")
_guest_block = _menu_actions.split("case .guest:", 1)[1].split("case .sideloaded:", 1)[0]
_adapter = (ROOT / "Signing/SideSignAdapterImpl.swift").read_text(encoding="utf-8")
check("客人长按菜单无刷新（P8-019）",
      ".refresh" not in _guest_block)
check("客人签名用宿主描述文件不依赖登录（P8-020）",
      "hostProfile" in _adapter or "embedded.mobileprovision" in _adapter)

# P8-021 防重犯：证书规范组主 App/LiveProcess 均授权、宿主私有组仅主 App；
# 密码提交完整性（trim+直读字段）；深链/覆盖验证门；客人刷新走客人入口。
_lp_groups = load_plist(ROOT / "LiveProcess/LiveProcess.entitlements").get(
    "keychain-access-groups", [])
_main_groups = load_plist(ROOT / "Resources/LiveStore.entitlements").get(
    "keychain-access-groups", [])
check("证书规范组双授权、宿主私有组仅主 App（P8-021）",
      "$(AppIdentifierPrefix)com.livestore.app" in _main_groups
      and "$(AppIdentifierPrefix)com.livestore.app" in _lp_groups
      and "$(AppIdentifierPrefix)com.nicsrvdev.livestore" in _main_groups
      and "$(AppIdentifierPrefix)com.nicsrvdev.livestore" not in _lp_groups)
_kc = (ROOT / "Core/KeychainAccessGroups.swift").read_text(encoding="utf-8")
_secitem = (ROOT / "Runtime/LaunchCore/Tweaks/SecItem.m").read_text(encoding="utf-8")
_lcsu = (ROOT / "Runtime/LaunchCore/LCSharedUtils.m").read_text(encoding="utf-8")
check("钥匙串组后缀与客人封堵名单一致（P8-021）",
      all(s in _kc for s in ("com.livestore.app", "com.nicsrvdev.livestore"))
      and "com.livestore.certificate-passwords" in _secitem
      and "certificatePassword" in _lcsu)
_signin = (ROOT / "UI/Views/AccountSignInView.swift").read_text(encoding="utf-8")
_acct = (ROOT / "Features/SigningCenter/AccountSessionService.swift").read_text(encoding="utf-8")
check("登录密码 trim 与字段直读（P8-008）",
      "normalizedPassword" in _acct and "PlainFieldHandle" in _signin)
_auto = (ROOT / "App/LiveStoreAutomationService.swift").read_text(encoding="utf-8")
_refresh = (ROOT / "Services/RefreshServiceImpl.swift").read_text(encoding="utf-8")
check("深链受保护验证门 + 客人刷新客人入口（P8-018/020）",
      "deviceOwnerAuthentication" in _auto
      and "signGuestAppBundle" in _refresh)


# P8-022 防重犯：客人专用签名器 + 校验详情带真实原因 + 裸键本地化；
# 钥匙串迁移代码已去除（srv 2026-12-09，证书已迁移，只留规范组）。
_guest_signer = ROOT / "Packages/SideSign/Sources/CodeSigning/GuestBundleSigner.swift"
_macho = (ROOT / "Runtime/LaunchCore/LCMachOUtils.m").read_text(encoding="utf-8")
_appinfo = (ROOT / "Runtime/GuestModel/LCAppInfo.m").read_text(encoding="utf-8")
_xc = json.loads((ROOT / "UI/Strings/Localizable.xcstrings").read_text(encoding="utf-8"))["strings"]
check("客人专用签名器与校验详情（P8-022）",
      _guest_signer.exists()
      and "checkCodeSignatureDetailed" in _macho
      and "F_CHECK_LV failed" in _macho
      and "LiveStoreLastGuestSignatureCheck" in _appinfo)
# P8-022 裸签防回潮：客人签名必须保持 ZSign 已验证语义——
# identifier=宿主 bundle ID 原值、无 entitlements/DER 槽、不写
# 描述文件进客人包、不封存资源目录、execSegFlags=0、特殊槽
# 只有 requirements 与 __info_plist section 哈希（槽 1，ZSign
# 原地签名封存 section 字节，深查对齐项）。带 app
# entitlements 的 MH_DYLIB 客人是 1.0 (14) AMFI EPERM 现场
# 形态，任何一项回潮都拦下。
_guest_signer_text = _guest_signer.read_text(encoding="utf-8") \
    if _guest_signer.exists() else ""
_adapter_text = (ROOT / "Signing/SideSignAdapterImpl.swift").read_text(
    encoding="utf-8")
_cert_service_text = (ROOT / "Services/CertificateServiceImpl.swift").read_text(
    encoding="utf-8")
_settings_subpages_text = (ROOT / "UI/Views/SettingsSubpages.swift").read_text(
    encoding="utf-8")
check("客人裸签形态防回潮（P8-022）",
      all(token not in _guest_signer_text for token in (
          "MAIN_BINARY", "CSSLOT_ENTITLEMENTS", "CSSLOT_DER_ENTITLEMENTS",
          "CSSLOT_RESOURCEDIR", "CodeResourcesBuilder",
          "GuestEntitlementsBuilder"))
      and "execSegFlags: 0" in _guest_signer_text
      and "execSegBase: 0" in _guest_signer_text
      and "hostBundleIdentifier" in _guest_signer_text
      and "Bundle.main.bundleIdentifier" in _adapter_text
      and "resolvingSymlinksInPath" in _guest_signer_text
      and "removeStaleSigningArtifacts" in _guest_signer_text
      and "_CodeSignature" in _guest_signer_text
      # 深查对齐：__info_plist 槽 1、原签名分配/LINKEDIT 保留、
      # CN/OU 取证书 DER、requirements 反编译进诊断。
      and "__info_plist" in _guest_signer_text
      and "CSSLOT_INFOSLOT" in _guest_signer_text
      and "signatureSizeFloor" in _guest_signer_text
      and "subjectOrganizationalUnit" in _guest_signer_text
      and "requirementsText" in _guest_signer_text
      and "requirementsText" in _adapter_text
      and "certificateCommonName" in _adapter_text
      and "settings.jitless.guest.structure.requirements"
      in _settings_subpages_text
      and "settings.jitless.guest.structure.cms.chain"
      in _settings_subpages_text)
check("活动证书团队取证书本体 OU（P8-022）",
      "certificate.organizationalUnit" in _cert_service_text
      and "teamIdentifier: configuration.lcCertificateTeamId"
      not in _cert_service_text)
check("诊断页已刷新占位符走 String(format:)（P8-022）",
      'String(\n            format: LS("settings.jitless.guest.refreshed")'
      in _settings_subpages_text
      or 'format: LS("settings.jitless.guest.refreshed")'
      in _settings_subpages_text)
check("lc 裸键全部本地化（P8-022）",
      all(k in _xc for k in (
          "lc.signer.latestCertificateInvalidErr", "lc.signer.infoPlistNotFound",
          "lc.signer.encryptedApp", "lc.common.cancel",
          "lc.guestTweak.openWebPageTip", "lc.utils.requireAuthentication"))
      and '@"lc.signer.latestCertificateInvalidErr")' not in _appinfo
      and "lc.signer.noCertificateFoundErr" not in _appinfo)
_mig_files = ("Core/KeychainAccessGroups.swift",
              "Signing/KeychainCertificateStore.swift",
              "Features/SigningCenter/AccountSessionStorage.swift",
              "Runtime/KeychainGroupRegistry.swift",
              "Runtime/LaunchCore/LCSharedUtils.m")
check("钥匙串迁移代码已去除（P8-021 后续）",
      all(not any(t in (ROOT / f).read_text(encoding="utf-8") for t in
                  ("legacySharedGroup", "shouldMigrate", "migrateItemIfNeeded"))
          for f in _mig_files))


# P8-023 防重犯：日志分级/去重/automation 降噪/弹窗错误入日志。
_logging = (ROOT / "Core/Logging.swift").read_text(encoding="utf-8")
_notif = (ROOT / "Automation/RenewalNotifications.swift").read_text(encoding="utf-8")
_bgtask = (ROOT / "Automation/BackgroundTaskServiceImpl.swift").read_text(encoding="utf-8")
check("日志分级过滤与去重（P8-023）",
      "minimumLevelDefaultsKey" in _logging
      and "duplicates suppressed" in _logging
      and "logMinimumLevel" in (ROOT / "Core/Configuration.swift").read_text(encoding="utf-8")
      # P8-022：os_log debug/info 不持久化，出口抬到 notice
      # 落盘；客人签名结构自检必须 warning（默认级别可见），
      # 不得回潮 info/debug。
      and "persistedLevel" in _logging
      and "客人签名结构自检" in _adapter_text
      and "logger.warning(\n            \"客人签名结构自检" in _adapter_text
      and "logger.info(\n            \"客人签名结构自检" not in _adapter_text
      and "logger.debug(\n                \"客人签名结构自检" not in _adapter_text)
check("automation 调度失败降噪（P8-023）",
      "shouldScheduleExpiryWarnings" in _notif
      and "isBenignSchedulingError" in _bgtask
      and "BGTaskSchedulerErrorDomain" not in _bgtask.replace("`BGTaskSchedulerErrorDomain`", ""))
# BGTask 注册防回潮：plist 标识必须精确（通配符不被系统
# 认，恒错误 3），代码标识按运行时 Bundle ID 派生（重签
# 后与签名管线改写的 plist 条目对齐），注册返回值必须看，
# 良性调度错误真正静默（不许再写「静默跳过」却落日志）。
_info_plist = (ROOT / "Resources/Info.plist").read_text(encoding="utf-8")
check("BGTask 标识精确且按 Bundle ID 派生",
      "<string>com.livestore.app.bgtask.refresh</string>" in _info_plist
      and "bgtask.*" not in _info_plist
      and "refreshTaskIdentifier(bundleIdentifier: Bundle.main.bundleIdentifier)" in _bgtask
      and "let registered = BGTaskScheduler.shared.register(" in _bgtask
      and "静默跳过" not in _bgtask)

# P8-026 防回潮：App ID 只以重签 ID 新建（原始 ID 被原
# 开发者团队占用必然被拒，1.0 (16) 导入 Reloc 现场）；
# 签名前包内 Bundle ID 改写为描述文件 ID；内置描述文件
# 团队与证书不一致不得硬签；免费配额本地 fail-fast。
_adapter026 = (ROOT / "Signing/SideSignAdapterImpl.swift").read_text(
    encoding="utf-8")
check("App ID 重签解析与签名前改写（P8-026）",
      "ResignedAppIDResolver.candidates" in _adapter026
      and "creationBundleIdentifier(candidates: candidates)" in _adapter026
      # addAppID 不得以原始 bundleIdentifier 直接新建
      and "bundleIdentifier: bundleIdentifier," not in _adapter026
      and "bundleIdentifier: creationID" in _adapter026
      and "existingBundleIdentifier(" in _adapter026
      and "quotaDecision(" in _adapter026
      and "rewriteBundleIdentifiersForSigning" in _adapter026
      and "BundleIdentifierRewrite.rewritingInfoPlist" in _adapter026
      and "EmbeddedProfileUsability.evaluate" in _adapter026
      # 刷新返回实际 App ID，不回显入参原始 ID
      and "bundleIdentifier: appID.bundleIdentifier" in _adapter026
      and all(k in _xc for k in (
          "signing.error.appIDQuotaReached",
          "signing.error.appIDQuotaReachedUntil",
          "signing.error.bundleIdentifierRewriteFailed",
          "signing.error.embeddedProfileExpired",
          "signing.error.embeddedProfileTeamMismatch")))


# P8-027 防回潮：已登录空库自动获取证书（启动/删证后/
# 我的应用/导入前/账户页），防重入 + 失败退避；安装
# 检查不得把证书库为空误报成未登录（真机 03:20 现场：
# 已登录删证后导入报「未登录（无门户会话）」）。
_vm027 = (ROOT / "Features/SigningCenter/AccountViewModel.swift").read_text(
    encoding="utf-8")
_inst027 = (ROOT / "Services/InstallationServiceImpl.swift").read_text(
    encoding="utf-8")
_cert027 = (ROOT / "Services/CertificateService.swift").read_text(
    encoding="utf-8")
check("已登录空库自动获取证书（P8-027）",
      "ensureCertificateIfNeeded" in _vm027
      and "CertificateAutoSyncLogic.decide" in _vm027
      and "refreshAccountStatus" in _vm027
      and "runSyncCoalesced" in _vm027
      and "failureBackoff" in _cert027
      and "skipAlreadyHasUsableCertificate" in _cert027
      and ".appLaunch" in (ROOT / "App/ContentRootView.swift").read_text(
          encoding="utf-8")
      and ".myApps" in (ROOT / "UI/Views/MyAppsView.swift").read_text(
          encoding="utf-8")
      and ".certificateDeleted" in (
          ROOT / "UI/Views/CategoryDetailView.swift").read_text(
              encoding="utf-8")
      and "ensureCertificateHandler" in _inst027
      # 空库不再误报未登录
      and "install.error.notSignedIn" not in _inst027
      and "install.error.noCertificate" in _inst027
      and all(k in _xc for k in (
          "cert.sync.backingOff", "cert.sync.failed",
          "cert.sync.inProgress", "cert.sync.notSignedIn",
          "cert.sync.sessionExpired",
          "install.error.noCertificate",
          "install.error.noCertificateWithReason")))


# 首页改版防回潮（srv 2026-12-10）：居中「ID签」呼吸灯
# 药丸进 ID 签页、原 SS 图标位改模块图标进安装全页、
# 「应用」/「模块」分区头字样取消；ID 签页顶部健康药丸
# 下拉半屏（medium、无 interactiveDismissDisabled，
# 下拉/点上半屏/左上角返回均可收起，右上角重新检查），
# 状态详情整页与半屏共用一份；设置分类头 SS 图标不动。
_home2 = (ROOT / "UI/Views/HomeView.swift").read_text(encoding="utf-8")
_myapps2 = (ROOT / "UI/Views/MyAppsView.swift").read_text(encoding="utf-8")
_health2 = (ROOT / "UI/Views/HealthView.swift").read_text(encoding="utf-8")
_settings2 = (ROOT / "UI/Views/SettingsView.swift").read_text(encoding="utf-8")
check("首页侧载药丸与模块入口（2026-12-10 改版）",
      "SSAppIcon" not in _home2
      and "HealthView()" not in _home2
      and "home.section.apps" not in _home2
      and "home.section.modules" not in _home2
      and "appsSectionHeader" not in _home2
      and "home.topbar.idsign" in _home2
      and "home.topbar.modules" in _home2
      and "puzzlepiece.extension.fill" in _home2
      and "HomeIDSignPill(" in _home2
      and "ModuleSheetView(" in _home2
      and "MyAppsView(" in _home2
      and "SSAppIcon" in _settings2
      and "home.section.apps" not in _xc
      and "home.section.modules" not in _xc
      and all(k in _xc for k in (
          "home.topbar.idsign", "home.topbar.modules")))
check("侧载页健康半屏与呼吸灯（2026-12-10 改版）",
      "HealthStatusSheet" in _myapps2
      and "showHealthSheet" in _myapps2
      and ".interactiveDismissDisabled(" not in _myapps2
      and ".interactiveDismissDisabled(" not in _health2
      and _health2.count("HealthDetailContent(") >= 2
      and "BreathingHealthDot" in _health2
      and "repeatForever" in _health2
      and "health.recheck" in _health2
      and _health2.count("runHealthCheck()") >= 3
      and ".myApps" in _myapps2)

# 侧载改名防回潮（srv 2026-12-10）：顶部药丸「侧载 / Sideload」，
# xcstrings 可见值不得再出现 ID签 / ID Sign / ID-signed 等旧称呼
# （键名 home.topbar.idsign 等内部标识保留，不在此列）。
_xc_values = [loc.get("stringUnit", {}).get("value", "")
              for entry in _xc.values()
              for loc in entry.get("localizations", {}).values()]
check("可见文案侧载改名无旧称呼残留",
      _xc["home.topbar.idsign"]["localizations"]["en"]["stringUnit"]["value"] == "Sideload"
      and _xc["home.topbar.idsign"]["localizations"]["zh-Hans"]["stringUnit"]["value"] == "侧载"
      and not any(re.search(r"ID\s*签|ID[-\s][Ss]ign", v) for v in _xc_values))


# 脱敏占位符不得落进源码（曾把测试密码字面量改坏致编译失败）
_redacted_hits = [
    str(f.relative_to(ROOT)) for f in ROOT.rglob("*.swift")
    if ".git" not in f.parts and ": <redacted>" in f.read_text(
        encoding="utf-8", errors="ignore")]
check("源码无脱敏占位符残留", not _redacted_hits)

# await 不得出现在 && / || 右侧（autoclosure 不支持并发，CI 48403457477）
_await_hits = [
    str(f.relative_to(ROOT)) for f in ROOT.rglob("*.swift")
    if ".git" not in f.parts
    and re.search(r"(&&|\|\|)\s*await\b", f.read_text(encoding="utf-8", errors="ignore"))]
check("await 不在 &&/|| 右侧", not _await_hits, str(_await_hits[:3]))


# RefreshCenterStore 协议 refreshAll 带 method（CI 48423339008）
_rcs = (ROOT / "Features/RefreshCenter/RefreshCenterStore.swift").read_text(
    encoding="utf-8", errors="ignore")
check("RefreshCenterStore.refreshAll 带 method",
      "method: RefreshMethod" in _rcs
      and "func refreshAll() async" not in _rcs)

# PermissionCenter.status 纯映射须 nonisolated（CI 48431217965）
_pc = (ROOT / "Automation/PermissionCenter.swift").read_text(
    encoding="utf-8", errors="ignore")
check("PermissionCenter.status nonisolated",
      "nonisolated static func status(" in _pc)

# 远程 Anisette 头缓存不得回潮（2026-12-10 蜂窝 session
# expired：30 s 缓存使现拉重试回放同一份 one-time
# password，跨应用/跨网络同理）；门户判别日志须在。
_adm = (ROOT / "Packages/SideSign/Sources/Anisette"
        / "AnisetteDataManager.swift").read_text(
    encoding="utf-8", errors="ignore")
_adapter = (ROOT / "Signing/SideSignAdapterImpl.swift").read_text(
    encoding="utf-8", errors="ignore")
# 远程 Anisette 头 30 s 缓存（原版口径，perf 分支恢复）：
# 无缓存时每门户请求付远程现拉全额往返、续签明显慢于
# 原版；防回放靠重试前 clearCache() 强制换新头，缓存
# 按服务器+identifier+时间戳判定，超窗自动现拉。
check("远程 Anisette 头 30s 缓存+重试清缓存",
      "remoteCache" in _adm
      and "isReusable" in _adm
      and "remoteCache = nil" in _adm
      and "PortalRequestDiagnostics" in _adapter
      and "otpFingerprint" in _adapter
      and _adapter.count("clearCache()") >= 2)
# 续签通知精简 + 记录详情防回潮（srv 2026-12-10 19:42，
# 覆盖同日早些的通知详细化口径）：完成通知标题状态 +
# 正文单行概况（网络环境 + 成功/失败计数），不带逐应用
# 详情与到期时间，点按直达刷新记录页；记录页详情齐
# （应用 ID / 方式 / 到期时间落库模型 v4 并显示）；
# 安装通知带版本、到期警告带确切到期时刻不变。
_notif_detail = (ROOT / "Automation/RenewalNotifications.swift").read_text(
    encoding="utf-8")
_refresh_svc = (ROOT / "Services/RefreshService.swift").read_text(
    encoding="utf-8")
_install_impl = (ROOT / "Services/InstallationServiceImpl.swift").read_text(
    encoding="utf-8")
_db_refresh = (ROOT / "Core/Database/DatabaseStack+Refresh.swift").read_text(
    encoding="utf-8")
_history_text = (ROOT / "UI/Views/RefreshHistoryText.swift").read_text(
    encoding="utf-8")
_automation_svc = (ROOT / "App/LiveStoreAutomationService.swift").read_text(
    encoding="utf-8")
check("续签通知精简与记录详情（2026-12-10）",
      "detailLine(for:" not in _notif_detail
      and "maxDetailLines" not in _notif_detail
      and "historyDeepLink" in _notif_detail
      and "methodLabel" in _notif_detail
      and "expiryContent" in _notif_detail
      and "notification.renewal.success.body" not in _notif_detail
      and "var displayName" in _refresh_svc
      and "var expirationDate" in _refresh_svc
      and "(@Sendable (String?, String?, String?) async -> Void)?"
      in _install_impl
      and "attemptExpiration" in _db_refresh
      and "func expirationLine" in _history_text
      and 'case "history":' in _automation_svc
      and all(k in _xc for k in (
          "notification.renewal.allFailed.title",
          "notification.renewal.count.success",
          "notification.renewal.count.successFailure",
          "notification.finishedLine",
          "notification.install.reasonLine",
          "notification.install.unknownApp",
          "history.entry.expiry"))
      and all(k not in _xc for k in (
          "notification.renewal.line.successRemaining",
          "notification.renewal.line.failure",
          "notification.renewal.moreApps",
          "notification.remaining.daysHours")))

# 整份日志导出防回潮（srv 2026-12-10）：默认整份原始
# 条目（不去重不筛选、时间正序、文件头注明 24 h / 2000
# 读取上限），筛选后为次选；文件名带日期时间，不得
# 回潮固定名 LiveStore-ErrorLog.txt + 筛选折叠内容冒充整份。
_settings_vm = (ROOT / "Features/Settings/SettingsDetailViewModel.swift").read_text(
    encoding="utf-8")
_settings_sub = (ROOT / "UI/Views/SettingsSubpages.swift").read_text(
    encoding="utf-8")
check("整份日志导出（2026-12-10）",
      "enum ErrorLogExportScope" in _settings_vm
      and "fullErrorLogText" in _settings_vm
      and "errorLogExportFileName" in _settings_vm
      and "scope: ErrorLogExportScope = .full" in _settings_vm
      and "LiveStore-ErrorLog.txt" not in _settings_vm
      and "exportErrorLogFile(scope: .full)" in _settings_sub
      and "exportErrorLogFile(scope: .filtered)" in _settings_sub
      and all(k in _xc for k in (
          "settings.tech.log.share.full",
          "settings.tech.log.share.filtered",
          "settings.tech.log.share.footnote",
          "settings.tech.log.export.header.title",
          "settings.tech.log.export.header.window")))

# 日志删除防回潮（srv 2026-12-10）：左划删一组 + 清除全部
# 二次确认；删除状态（墓碑键 + 水位线）持久化，加载出口
# 统一过滤已删（页面 / 汇总 / 导出同口径），不得回潮
# 只删界面行、刷新即复活的假删除。
check("日志删除（2026-12-10）",
      "struct ErrorLogDeletionState" in _settings_vm
      and "errorLogDeletionState.v1" in _settings_vm
      and "errorLogDeletionState.visible(from: loaded)" in _settings_vm
      and "func deleteErrorLogGroup" in _settings_vm
      and "func clearAllErrorLogs" in _settings_vm
      and "deleteErrorLogGroup(group)" in _settings_sub
      and "clearAllErrorLogs()" in _settings_sub
      and "ErrorLogSwipeRow" in _settings_sub
      and all(k in _xc for k in (
          "settings.tech.log.clearAll",
          "settings.tech.log.clearAll.confirm.title",
          "settings.tech.log.clearAll.confirm.message",
          "settings.tech.log.deleted",
          "settings.tech.log.cleared",
          "settings.tech.log.delete.failed")))

# TimeInterval(整数算术) 会让类型检查超时（2026-12-10
# CI 两轮同行失败），测试里用显式 TimeInterval 常量相加。
_notif_tests = (ROOT / "Tests/RenewalNotificationTests.swift").read_text(
    encoding="utf-8")
check("通知单测无 TimeInterval 算术字面量",
      "TimeInterval(6 *" not in _notif_tests)
# 多任务客人启动防回潮（srv 2026-12-10 单任务正常、多任务
# 报 App bundle not found）：宿主解析绝对 bundle 路径经
# 扩展请求传给 LiveProcess，bootstrap 原样使用并从路径
# 推导共享根；共享客人也给书签；ObjC appGroupID 按
# entitlements + LiveStore/Applications 客人根标记选择，
# 不得回潮「第一个非 nil 容器 / Apps 标记」。失败判别
# 日志须在（selected / tried / exists / appGroupID）。
_app_scene = (ROOT / "Runtime/MultitaskSupport"
              / "AppSceneViewController.m").read_text(encoding="utf-8")
_bootstrap = (ROOT / "Runtime/LaunchCore"
              / "LCBootstrap.m").read_text(encoding="utf-8")
_shared_utils = (ROOT / "Runtime/LaunchCore"
                 / "LCSharedUtils.m").read_text(encoding="utf-8")
check("多任务启动绝对路径交接（2026-12-10）",
      "selectedPath = bundle.bundlePath" in _app_scene
      and '@"selected": selectedPath' in _app_scene
      and "multitask handoff selected=" in _app_scene
      and '[selectedApp hasPrefix:@"/"]' in _bootstrap
      and "guest bundle not found selected=" in _bootstrap
      and "selectAppGroupIDWithBase" in _shared_utils
      and "LiveStore/Applications" in _shared_utils)
# 客人长按菜单无隐藏项防回潮（srv 2026-12-10：隐藏开关
# 只在客人设置页）；隐藏功能本身（设置开关 / 三击显示）
# 不动，此处只钉菜单入口不回潮。
_home_view = (ROOT / "UI/Views/HomeView.swift").read_text(encoding="utf-8")
_menu_actions = (ROOT / "UI/Views/AppMenuActions.swift").read_text(
    encoding="utf-8")
check("客人长按菜单无隐藏项（2026-12-10）",
      "showsHideToggle" not in _home_view
      and "showsHideToggle" not in _menu_actions
      and "case hide" not in _menu_actions
      and "case unhide" not in _menu_actions
      and "home.menu.hide" not in _home_view)

# 首页底部计数防回潮（srv 2026-12-10）：只计当前可见 /
# 已解锁应用，未解锁隐藏不计、解锁显示后计入、重新隐藏
# 后不计；不得回潮为全部应用总数（含未解锁隐藏），也不
# 单独显示隐藏数。
_home_count = (ROOT / "UI/Views/HomeView.swift").read_text(
    encoding="utf-8")
check("首页底部计数排除未解锁隐藏应用（2026-12-10）",
      "static func bottomCount(" in _home_count
      and "showHiddenApps: Bool" in _home_count
      and "apps.filter { !$0.isHidden }.count" in _home_count
      and "Self.bottomCount(apps: apps, showHiddenApps: showHiddenApps)"
      in _home_count
      and "AppBottomCount(visibleCount: viewModel.bottomCount)"
      in _home_count
      and "var totalCount" not in _home_count
      and "viewModel.totalCount" not in _home_count)


# 本批防回潮（2026-12-10 15:11 真机报告）：签名失败保留
# 底层原文不双重前缀；隐藏设置广播即时联动首页；续签
# 通知首行网络+计数（无失败不写失败）；多任务共享客人
# dlopen mmap 回退 hook 不得再排除共享客人。
_sign_adapter = (ROOT / "Signing/SideSignAdapterImpl.swift").read_text(encoding="utf-8")
check("签名失败保留底层原文（2026-12-10）",
      "enum SigningErrorMapping" in _sign_adapter
      and "signing.error.failedRetryDetail" in _sign_adapter
      and '"signing.error.failedRetry"' not in _sign_adapter
      and "signing.error.failedRetryDetail" in _xc)
_guest_settings_vm = (ROOT / "UI/Views/GuestAppSettingsViewModel.swift").read_text(encoding="utf-8")
check("隐藏设置即时联动首页（2026-12-10）",
      "guestAppHiddenDidChange" in _guest_settings_vm
      and "applyingGuestHiddenChange" in _home_view)
_notif = (ROOT / "Automation/RenewalNotifications.swift").read_text(encoding="utf-8")
check("续签通知首行网络与计数（2026-12-10）",
      "func overviewLine" in _notif
      and "notification.renewal.count.success" in _notif
      and "notification.renewal.count.successFailure" in _notif)
check("多任务共享客人 dlopen 回退（2026-12-10）",
      "multitaskDlopenHookEnabledWithCertificate" in _bootstrap
      and "multitaskDlopenHookEnabledWithCertificate" in _shared_utils
      and "runtime.error.multitask.sandboxMmap" in _xc)


# 应用内蜂窝刷新提示门防回潮（srv 2026-12-10 15:54）：
# 手动全部/单刷蜂窝执行前必弹确认再转跳，提示不得只挂
# 自动续签药丸；判定纯函数与提示键须在。
_refresh_mode = (ROOT / "Services/RefreshMode.swift").read_text(encoding="utf-8")
_refresh_store = (ROOT / "Features/RefreshCenter"
                  / "RefreshCenterStoreImpl.swift").read_text(encoding="utf-8")
check("应用内蜂窝刷新提示确认（2026-12-10）",
      "enum ManualRefreshPromptGate" in _refresh_mode
      and "confirmCellularJump" in _refresh_mode
      and "pendingManualPrompt" in _refresh_store
      and "refresh.cellular.prompt.title" in _xc
      and "refresh.cellular.prompt.unknown.title" in _xc)


# 长按菜单卸载防回潮（srv 2026-12-10 15:58）：自装客人
# 恒在共享根，卸载入口不得再按共享标记隐藏。
check("长按菜单卸载入口（2026-12-10）",
      "home.menu.uninstall" in _xc
      and "home.uninstall.confirm.title" in _xc
      and "showsDelete = canModify" in _menu_actions
      and "!isShared" not in _menu_actions.split("showsDelete")[1].split("\n")[0])

# 自装挂起防回潮（P8-036，2026-12-10 真机报告）：自更新
# 前台卡安装阶段、手动上划才装。判定纯函数、上传后武装、
# 安装请求前挂起、保活停 / 恢复、兜底文案接线不得回潮。
_self_install = (ROOT / "Services/SelfInstallSuspender.swift").read_text(encoding="utf-8")
_install_impl = (ROOT / "Services/InstallationServiceImpl.swift").read_text(encoding="utf-8")
_loopback_provider = (ROOT / "Network/MinimuxerLoopbackProvider.swift").read_text(encoding="utf-8")
_keepalive = (ROOT / "Runtime/CZFHostKeepAlive.swift").read_text(encoding="utf-8")
_di = (ROOT / "App/DependencyContainer.swift").read_text(encoding="utf-8")
_step_progress = (ROOT / "Features/RefreshCenter/StepProgress.swift").read_text(encoding="utf-8")
check("自装挂起接线（P8-036）",
      "enum SelfInstallDetection" in _self_install
      and "NSXPCConnection.suspend" in _self_install
      and "beginBackgroundTask" in _self_install
      and "SelfInstallDetection.isSelfInstall" in _install_impl
      and '"sendIpaAfc"' in _install_impl
      and '"installUploadedIpa"' in _install_impl
      and "suspender.arm()" in _install_impl
      and "installingSelfInstallFallback" in _install_impl
      and 'case "sendIpaAfc":' in _loopback_provider
      and 'case "installUploadedIpa":' in _loopback_provider
      and "func suspendForSelfInstall()" in _keepalive
      and "func resumeAfterSelfInstall()" in _keepalive
      and "LiveSelfInstallSuspender(" in _di
      and "suspendForSelfInstall" in _di
      and "stepcard.note.selfInstallFallback" in _step_progress
      and "stepcard.note.selfInstallFallback" in _xc)


# 续签四象限审计防回潮（2026-12-10）：关数据未确认不注入、
# 开关核实、终局纸条 cellularEnabled、恢复轮、客人跳提示门、
# OTP 每请求现拉、profile 校验、到期警告按 profile 调度。
_toggle = (ROOT / "Automation/CellularDataToggleManager.swift").read_text(encoding="utf-8")
_refresh_impl = (ROOT / "Services/RefreshServiceImpl.swift").read_text(encoding="utf-8")
_intents = (ROOT / "Automation/RefreshIntents.swift").read_text(encoding="utf-8")
_coord = (ROOT / "Automation/CellularWorkflowCoordinator.swift").read_text(encoding="utf-8")
_store = (ROOT / "Features/RefreshCenter/RefreshCenterStoreImpl.swift").read_text(encoding="utf-8")
_adapter = (ROOT / "Signing/SideSignAdapterImpl.swift").read_text(encoding="utf-8")
check("续签四象限审计修复（2026-12-10）",
      "_ = await toggler.turnOffDataIfNeeded" not in _refresh_impl
      and "dataTurnOffFailed" in _refresh_impl
      and "probeCellularPresence" in _toggle
      and "batchToggleInFlight" in _toggle
      and "beginBackgroundTask" in _refresh_impl
      and 'emitStage("mode:' in _refresh_impl
      and "preparedBatch" in _coord
      and "resultSnapshots" in _coord
      and "finalized" in _coord
      and "isGuestRefresh" in _store
      and "PortalPerRequestFreshSession" in _adapter
      and "DownloadedProfileValidation" in _adapter
      and "profileExpiryTargetsProvider" in _di)

# 隐藏应用分区显示防回潮（srv 2026-12-10）：显示出来时
# 另起一行专门显示、不混在未隐藏应用中、不用标签，保留
# 灰蒙板。visibleApps 必须分区返回（普通在前、隐藏在后，
# 区内排序），sections 切分供视图断行；grid / icons 两区
# 各一个 LazyVGrid 上下排列（共四个）、区为空不渲染、
# 区间距与行距一致，list 两段连续；appsList 内不得出现
# 标签 / 标题文案（Text / Section）。
_apps_list = _home_view.split("private var appsList")[1].split(
    "private func appCard")[0]
_hidden_section_tests = (ROOT / "Tests/Phase7Wave3Tests.swift").read_text(
    encoding="utf-8")
check("隐藏应用分区另起一行（2026-12-10）",
      "static func sections(" in _menu_actions
      and "parts.regular + parts.hidden" in _menu_actions
      and "var filteredSections" in _home_view
      and "HomeAppListFilter.sections(filteredApps)" in _home_view
      and _apps_list.count("LazyVGrid(") == 4
      and _apps_list.count("ForEach(viewModel.filteredSections.regular)") == 3
      and _apps_list.count("ForEach(viewModel.filteredSections.hidden)") == 3
      and "ForEach(viewModel.filteredApps)" not in _apps_list
      and "!viewModel.filteredSections.regular.isEmpty" in _apps_list
      and "!viewModel.filteredSections.hidden.isEmpty" in _apps_list
      and "VStack(spacing: viewModel.iconSize.cardGridSpacing)" in _apps_list
      and "VStack(spacing: viewModel.iconSize.iconsRowSpacing)" in _apps_list
      and "Text(" not in _apps_list
      and "Section(" not in _apps_list
      and ".opacity(app.isHidden ? 0.55 : 1)" in _home_view
      and "testHomeFilterHiddenSectionOrdering" in _hidden_section_tests
      and "HomeAppListFilter.sections(" in _hidden_section_tests)

# 快捷指令续签改版防回潮（srv 2026-12-11）：开始 Wi-Fi
# 点火即返回未结束纸条、带接续标识轮询（不得 perform 内
# 同步等整批撞 intent 时限）；蜂窝 Begin 取齐落盘、
# Continue 确认关数据只注入、Finish 写历史发通知只一次；
# 应用内不判网络分流（快捷指令获取网络信息选入口），
# 探测只保留给应用内直刷 / 转跳四象限；Finish 传错参
# 已终局容错、运行中不误取消、重复幂等；完成回调 init
# 同步接线，通知只发一次。CI #195（2026-12-11）：关数据
# 纸条与开数据纸条对称，首投只宣布不注入（dataOffPaperReturned），
# 下一次 Continue 才确认已关数据点火注入。
_intents = (ROOT / "Automation/RefreshIntents.swift").read_text(encoding="utf-8")
_notif = (ROOT / "Automation/RenewalNotifications.swift").read_text(encoding="utf-8")
_shortcut_tests = (ROOT / "Tests/ShortcutRenewalIntentTests.swift").read_text(encoding="utf-8")
check("快捷指令续签改版（Wi-Fi 点火轮询 + 蜂窝三段 + Finish 只一次，2026-12-11）",
      "BeginWiFiRenewalIntent" in _intents
      and "refreshAllForShortcutWiFi" in _intents
      and "prepareCellularRefreshAll" in _intents
      and "injectPreparedCellularRefresh" in _intents
      and "finalizeCellularRefresh" in _intents
      and "probeNetworkKind" not in _intents
      and "beginWiFi(" in _coord
      and "beginCellular(" in _coord
      and "continueCellular(" in _coord
      and "finishCellular(" in _coord
      and "hasActiveWorkflowSession" in _coord
      and "coordinator.hasActiveWorkflowSession" in _toggle
      and "looksLikeFinishedBoolean" in _coord
      and "dataOffPaperReturned" in _coord
      and "重复 Finish 幂等" in _coord
      and "不取消批次" in _coord
      and "claimBatchNotification" in _notif
      and "已发送" in _notif
      and "completionHandler: { summary, method in" in _di
      and "await refreshServiceImpl.setCompletionHandler" not in _di
      and "testWiFiReturnsUnfinishedStepImmediatelyAndPollsToTerminal"
          in _shortcut_tests
      and "testCellularLoopAnnouncesOffThenOnThenFinishFinalizesOnce"
          in _shortcut_tests
      and "testOrphanInjectResumesFromPersistedBatch" in _shortcut_tests
      and "testLegacyUnifiedArchiveClosedAsInterrupted" in _shortcut_tests
      and "testBatchNotificationClaimedOnlyOncePerBatch"
          in (ROOT / "Tests/RenewalNotificationTests.swift").read_text(encoding="utf-8")
      and "ShortcutJumpGate.isJumpAllowed" in _refresh_impl
      and "forcedMode: .directWiFi" in _refresh_impl
      and "armShortcutJumpAuthorization" in _toggle
      and "batchUsedShortcutJump" in _toggle
      and "testShortcutJumpGateMatrix"
          in (ROOT / "Tests/CellularWorkflowTests.swift").read_text(encoding="utf-8")
      and "testForegroundRestoreNeverJumpsWhenDataReallyOff"
          in (ROOT / "Tests/CellularWorkflowTests.swift").read_text(encoding="utf-8")
      and "testWorkflowToggleModeNeverJumpsOrFakesDataOff"
          in (ROOT / "Tests/CellularWorkflowTests.swift").read_text(encoding="utf-8"))

# 设置两大类重组（srv 2026-12-11）：容器 7 + 侧载 6 子分类，
# 「用户自定义 / 技术 / 高级」杂物筐与旧「签名设置」不得回潮；
# 回环连接配置只保留连接 · 配对内一个入口（LoopbackConfigView
# 全仓设置页只出现一次），证书/JIT/续签通知各只在一处。
_cat = (ROOT / "UI/Views/CategoryDetailView.swift").read_text(encoding="utf-8")
_strings = (ROOT / "UI/Strings/Localizable.xcstrings").read_text(encoding="utf-8")
check("设置两大类重组防回潮（2026-12-11）",
      "case connection" in _cat
      and "case keepalive" in _cat
      and "case cache" in _cat
      and "case advanced" not in _cat
      and "case tech" not in _cat
      and "case autorefresh" not in _cat
      and "UserCustomizationsView" not in _cat
      and '"cat.advanced.title"' not in _strings
      and '"cat.tech.title"' not in _strings
      and '"cat.autorefresh.title"' not in _strings
      and '"settings.category.signing"' not in _strings
      and '"settings.category.sideload"' in _strings
      and _cat.count("LoopbackConfigView()") == 1
      and _cat.count('LS("cat.renew.notification.enabled")') == 1
      and _cat.count('LS("cat.dev.export.cert")') == 1
      and _cat.count('LS("cat.dev.ignore.jit")') == 1
      and 'LS("cat.advanced.connection")' in _cat
      and '"cat.advanced.connection"' in _strings)

# 防重犯（Build #186 / 5257bfc）：第二个 XCTestCase 类引用第一个类的
# private fixture（team/base/adjustedBase），本地无 Swift 工具链、
# validate 不查作用域，推上去排队十几分钟才在 CI 编译失败。本检查
# 只拦这一形态：同一文件内某 XCTestCase 类裸引用另一 XCTestCase 类
# 的 private/fileprivate 成员，且该名在本类无任何绑定（成员/局部/
# 函数/循环变量）也无文件级声明。宁可漏检（局部同名遮蔽、参数名）
# 不误报；漏检仍由 CI 兜底。
def _strip_for_scope(text):
    text = re.sub(r'"""(?:\\.|[^\\])*?"""', '""""""', text, flags=re.S)
    text = re.sub(r'"(?:\\.|[^"\\])*"', '""', text)
    text = re.sub(r"//[^\n]*", "", text)
    return re.sub(r"/\*.*?\*/", "", text, flags=re.S)


_scope_hits = []
for _p in sorted((ROOT / "Tests").rglob("*.swift")):
    _t = _strip_for_scope(_p.read_text())
    _classes = []
    for _m in re.finditer(r"\bclass\s+(\w+)\s*:\s*[^{]*\bXCTestCase\b[^{]*\{", _t):
        _end = _match_brace(_t, _m.end() - 1)
        _body = _t[_m.end():_end]
        _priv, _own = set(), set()
        for _ln in _top_level_lines(_body):
            _dm = re.match(
                r"\s*(?:@\w+(?:\([^)]*\))?\s+)*"
                r"((?:(?:private|fileprivate|internal|public|open|final|static|"
                r"class|lazy|weak|unowned|override|mutating|nonmutating)\s+)*)"
                r"(?:let|var|func)\s+(\w+)", _ln)
            if _dm:
                _own.add(_dm.group(2))
                if "private" in _dm.group(1) or "fileprivate" in _dm.group(1):
                    _priv.add(_dm.group(2))
        _bound = (set(re.findall(r"\b(?:let|var)\s+(\w+)", _body))
                  | set(re.findall(r"\bfunc\s+(\w+)", _body)) | _own
                  | set(re.findall(r"\bfor\s+(?:case\s+)?(\w+)\s+in\b", _body)))
        _classes.append({"name": _m.group(1), "start": _m.end(),
                         "end": _end, "body": _body,
                         "priv": _priv, "bound": _bound})
    _outside = _t
    for _c in sorted(_classes, key=lambda c: -c["start"]):
        _outside = (_outside[:_c["start"]]
                    + " " * (_c["end"] - _c["start"])
                    + _outside[_c["end"]:])
    _file_decl = set(re.findall(
        r"\b(?:let|var|func|class|struct|enum|actor|protocol|typealias)\s+(\w+)",
        _outside))
    for _c in _classes:
        _others = {}
        for _o in _classes:
            if _o is not _c:
                for _n in _o["priv"]:
                    _others.setdefault(_n, _o["name"])
        for _name, _owner in _others.items():
            if _name in _c["bound"] or _name in _file_decl:
                continue
            _um = re.search(rf"(?<![\w.]){re.escape(_name)}\b(?!\s*:)",
                            _c["body"])
            if _um:
                _line = _t[:_c["start"] + _um.start()].count("\n") + 1
                _scope_hits.append(
                    f"{_p.relative_to(ROOT)}:{_line} {_c['name']} 引用 "
                    f"{_owner} 的 private {_name}")
check("测试类不跨类引用 private 成员", not _scope_hits,
      "; ".join(_scope_hits[:5]))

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

