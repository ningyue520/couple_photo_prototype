#!/usr/bin/env python3
"""
跨端 MethodChannel 精确自动对账门禁（SLIM-03）。

建立精确的通道级映射关系：
  Dart MethodChannel 名称 -> Dart invokeMethod / invokeMapMethod / invokeListMethod 方法名
  vs
  Android 对应 MethodChannel / EventChannel 注册 -> Kotlin 对应处理器 / 转发控制器实际处理的方法名

特性与红线：
1. 剥离单行 `//` 与块注释 `/* ... */`，仅在注释中出现的方法名绝不视为有效注册或调用；
2. 按通道精确匹配，删除已注册方法或移到错误通道必须失败；
3. 正确区分 EventChannel（原生支持标准 wire 协议方法 `listen` / `cancel`）、原生反向回调、第三方插件，仅审计自有通道 `couple_photo_prototype/*`；
4. 支持静态通道常量、跨类常量引用、多分支别名、控制器转发、以及 Dart 内部封装 helper（如 `_invokeMap(String method, ...)`）的全调用点解析；
5. 不使用大范围忽略目录或通道。
"""

from __future__ import annotations

import argparse
import json
import re
import sys
from dataclasses import dataclass, field
from pathlib import Path
from typing import Dict, List, Optional, Set, Tuple


OWN_CHANNEL_PREFIX = "couple_photo_prototype/"

# 仅记录极少数经过核实的构造器参数透传映射（调用处已明确传入对应通道）：
# 如 LanPersistentResumeStore(this.channel) 与 lan_realtime_transport.dart 辅助函数，
# 均由 LanRealtimeTransport 传入 couple_photo_prototype/couple_sync。
INJECTED_CHANNEL_PARAM_BINDINGS: Dict[Tuple[str, str], str] = {
    ("lib/services/sync/lan_persistent_resume_store.dart", "channel"): "couple_photo_prototype/couple_sync",
    ("lib/services/sync/lan_realtime_transport.dart", "channel"): "couple_photo_prototype/couple_sync",
}


@dataclass(frozen=True)
class DartChannelCall:
    channel: str
    method: str
    file: str
    line: int
    invoke_kind: str


@dataclass
class AuditReport:
    dart_calls: List[DartChannelCall] = field(default_factory=list)
    kotlin_channels: Dict[str, Set[str]] = field(default_factory=dict)
    kotlin_event_channels: Set[str] = field(default_factory=set)
    missing: List[DartChannelCall] = field(default_factory=list)
    unresolved_dynamic_calls: List[Tuple[str, int, str]] = field(default_factory=list)
    unresolved_channels: List[Tuple[str, int, str]] = field(default_factory=list)

    @property
    def ok(self) -> bool:
        return (
            not self.missing
            and not self.unresolved_dynamic_calls
            and not self.unresolved_channels
        )


def strip_comments_preserve_lines(source: str) -> str:
    """移除 // 与 /* ... */ 注释，保留引号字符串内容与原始行号。"""
    out: List[str] = []
    i = 0
    n = len(source)
    while i < n:
        ch = source[i]
        if source.startswith('"""', i) or source.startswith("'''", i):
            quote = source[i : i + 3]
            out.append(quote)
            i += 3
            while i < n:
                if source.startswith(quote, i):
                    out.append(quote)
                    i += 3
                    break
                if source[i] == "\\" and i + 1 < n and quote == '"""':
                    out.append(source[i : i + 2])
                    i += 2
                    continue
                out.append(source[i])
                i += 1
            continue
        if ch in ('"', "'"):
            quote = ch
            out.append(ch)
            i += 1
            while i < n:
                c = source[i]
                if c == "\\" and i + 1 < n:
                    out.append(source[i : i + 2])
                    i += 2
                    continue
                out.append(c)
                i += 1
                if c == quote:
                    break
            continue
        if ch == "/" and i + 1 < n and source[i + 1] == "/":
            i += 2
            while i < n and source[i] != "\n":
                i += 1
            continue
        if ch == "/" and i + 1 < n and source[i + 1] == "*":
            depth = 1
            i += 2
            while i < n and depth > 0:
                if source[i] == "/" and i + 1 < n and source[i + 1] == "*":
                    depth += 1
                    i += 2
                    continue
                if source[i] == "*" and i + 1 < n and source[i + 1] == "/":
                    depth -= 1
                    i += 2
                    continue
                if source[i] == "\n":
                    out.append("\n")
                i += 1
            continue
        out.append(ch)
        i += 1
    return "".join(out)


def extract_balanced_block(
    text: str, open_index: int, open_ch: str = "{", close_ch: str = "}"
) -> Tuple[str, int]:
    """从 open_index（指向 open_ch）提取配对括号内的源码文本。"""
    assert text[open_index] == open_ch
    depth = 0
    i = open_index
    n = len(text)
    while i < n:
        ch = text[i]
        if text.startswith('"""', i) or text.startswith("'''", i):
            quote = text[i : i + 3]
            i += 3
            while i < n and not text.startswith(quote, i):
                i += 1
            i += 3
            continue
        if ch in ('"', "'"):
            quote = ch
            i += 1
            while i < n:
                if text[i] == "\\" and i + 1 < n:
                    i += 2
                    continue
                if text[i] == quote:
                    i += 1
                    break
                i += 1
            continue
        if ch == open_ch:
            depth += 1
        elif ch == close_ch:
            depth -= 1
            if depth == 0:
                return text[open_index + 1 : i], i + 1
        i += 1
    return text[open_index + 1 :], n


def _collect_dart_string_consts(text: str) -> Dict[str, str]:
    consts: Dict[str, str] = {}
    for m in re.finditer(
        r"(?:static\s+)?(?:const|final)\s+(?:String\s+)?([A-Za-z_][A-Za-z0-9_]*)\s*=\s*['\"]([^'\"]+)['\"]\s*;",
        text,
    ):
        consts[m.group(1)] = m.group(2)
    return consts


def _resolve_dart_channel_arg(
    arg: str,
    local_consts: Dict[str, str],
    global_consts: Dict[str, str],
) -> Optional[str]:
    arg = arg.strip()
    lit = re.fullmatch(r"['\"]([^'\"]+)['\"]", arg)
    if lit:
        return lit.group(1)
    if arg in local_consts:
        return local_consts[arg]
    if arg in global_consts:
        return global_consts[arg]
    # 支持常量与字面量拼接：'couple_photo_prototype/' + 'x' 或 _prefix + 'x' 或相邻字符串字面量
    if "+" in arg:
        parts = [p.strip() for p in arg.split("+")]
        resolved_parts: List[str] = []
        for p in parts:
            v = _resolve_dart_channel_arg(p, local_consts, global_consts)
            if v is None:
                return None
            resolved_parts.append(v)
        return "".join(resolved_parts)
    adj = re.findall(r"['\"]([^'\"]*)['\"]", arg)
    if adj and re.fullmatch(r"(?:\s*['\"][^'\"]*['\"]\s*)+", arg):
        return "".join(adj)
    return None


def _collect_dart_global_symbols(
    dart_files: Dict[Path, str],
) -> Tuple[Dict[str, str], Dict[str, str]]:
    """收集跨文件常量（含顶层与类内 static const String）与静态 MethodChannel。"""
    global_consts: Dict[str, str] = {}
    for _, clean in dart_files.items():
        for k, v in _collect_dart_string_consts(clean).items():
            if v.startswith(OWN_CHANNEL_PREFIX):
                global_consts[k] = v
        for cm in re.finditer(r"\bclass\s+([A-Za-z_][A-Za-z0-9_]*)[^{]*\{", clean):
            cls = cm.group(1)
            body, _ = extract_balanced_block(clean, cm.end() - 1)
            for k, v in _collect_dart_string_consts(body).items():
                global_consts[f"{cls}.{k}"] = v

    global_channels: Dict[str, str] = {}
    for _, clean in dart_files.items():
        local_consts = _collect_dart_string_consts(clean)
        for cm in re.finditer(r"\bclass\s+([A-Za-z_][A-Za-z0-9_]*)[^{]*\{", clean):
            cls = cm.group(1)
            body, _ = extract_balanced_block(clean, cm.end() - 1)
            cls_consts = {**local_consts, **_collect_dart_string_consts(body)}
            for m in re.finditer(
                r"(?:static\s+)?(?:(?:const|final|var)\s+)?(?:MethodChannel\??\s+)?([A-Za-z_][A-Za-z0-9_]*)\s*=\s*(?:const\s+)?MethodChannel\s*\(\s*([^)]+?)\s*,?\s*\)",
                body,
                re.S,
            ):
                resolved = _resolve_dart_channel_arg(m.group(2), cls_consts, global_consts)
                if resolved:
                    global_channels[f"{cls}.{m.group(1)}"] = resolved
    return global_consts, global_channels


def _collect_dart_file_channels(
    clean: str,
    rel: str,
    global_channels: Dict[str, str],
    global_consts: Dict[str, str],
) -> Dict[str, str]:
    local_consts = _collect_dart_string_consts(clean)
    var_to_channel: Dict[str, str] = {}

    for (bound_rel, bound_var), bound_ch in INJECTED_CHANNEL_PARAM_BINDINGS.items():
        if bound_rel == rel:
            var_to_channel[bound_var] = bound_ch

    # 1. 直接实例化 MethodChannel(...)
    for m in re.finditer(
        r"(?:static\s+)?(?:const|final|var|MethodChannel\??)\s+(?:MethodChannel\??\s+)?([A-Za-z_][A-Za-z0-9_]*)\s*=\s*(?:const\s+)?MethodChannel\s*\(\s*([^)]+?)\s*,?\s*\)",
        clean,
        re.S,
    ):
        resolved = _resolve_dart_channel_arg(m.group(2), local_consts, global_consts)
        if resolved:
            var_to_channel[m.group(1)] = resolved

    # 2. 构造初始化 / 赋值：_channel = channel ?? const MethodChannel('...')
    for m in re.finditer(
        r"\b([A-Za-z_][A-Za-z0-9_]*)\s*=\s*[^;,\n]*?\?\?\s*(?:const\s+)?MethodChannel\s*\(\s*([^)]+?)\s*,?\s*\)",
        clean,
        re.S,
    ):
        resolved = _resolve_dart_channel_arg(m.group(2), local_consts, global_consts)
        if resolved:
            var_to_channel[m.group(1)] = resolved

    # 3. 别名传递：_channel = channel ?? _defaultChannel / _methodChannel = widget.methodChannel ?? QrScannerChannel.methodChannel
    for _ in range(4):
        for m in re.finditer(
            r"\b([A-Za-z_][A-Za-z0-9_]*)\s*=\s*(?:[A-Za-z_][A-Za-z0-9_.]*\s*\?\?\s*)?([A-Za-z_][A-Za-z0-9_]*(?:\.[A-Za-z_][A-Za-z0-9_]*)?)\s*[,;)]",
            clean,
        ):
            lhs, rhs = m.group(1), m.group(2)
            if rhs in var_to_channel:
                var_to_channel[lhs] = var_to_channel[rhs]
            elif rhs in global_channels:
                var_to_channel[lhs] = global_channels[rhs]
        for m in re.finditer(
            r"MethodChannel\s+get\s+([A-Za-z_][A-Za-z0-9_]*)\s*=>\s*(?:[A-Za-z_][A-Za-z0-9_.]*\s*\?\?\s*)?([A-Za-z_][A-Za-z0-9_]*(?:\.[A-Za-z_][A-Za-z0-9_]*)?)\s*;",
            clean,
        ):
            lhs, rhs = m.group(1), m.group(2)
            if rhs in var_to_channel:
                var_to_channel[lhs] = var_to_channel[rhs]
            elif rhs in global_channels:
                var_to_channel[lhs] = global_channels[rhs]

    return var_to_channel


def _extract_enclosing_dart_helper(clean: str, pos: int) -> Optional[Tuple[str, str]]:
    """若 pos 位于形如 `Future<T> _helper(String method, ...)` 的私有转发函数内，返回 (helper_name, first_param_name)。"""
    # 向前找最近的函数声明（仅限包含 String 参数且在 1200 字符以内）
    window_start = max(0, pos - 1200)
    window = clean[window_start:pos]
    candidates = list(
        re.finditer(
            r"\b([A-Za-z_][A-Za-z0-9_]*)\s*\(\s*String\s+([A-Za-z_][A-Za-z0-9_]*)\b[^)]*\)\s*(?:async\s*)?\{",
            window,
            re.S,
        )
    )
    if not candidates:
        return None
    last = candidates[-1]
    fn_open = window_start + last.end() - 1
    _, fn_end = extract_balanced_block(clean, fn_open)
    if fn_open < pos < fn_end:
        return last.group(1), last.group(2)
    return None


def _resolve_dynamic_dart_method_names(clean: str, call_pos: int, expr: str) -> Optional[Set[str]]:
    """解析多分支三元表达式、局部变量或同类 helper 函数调用方传入的字符串方法名集合。"""
    expr = expr.strip()

    # 1. 任意层嵌套三元表达式：所有 ? 'a' : 'b' 中的字符串字面量
    if "?" in expr and ":" in expr:
        branches = re.findall(r"[?:]\s*['\"]([A-Za-z0-9_]+)['\"]", expr)
        if branches:
            return set(branches)

    if re.fullmatch(r"[A-Za-z_][A-Za-z0-9_]*", expr):
        # 2. 若 expr 是当前私有转发函数的第一个 String 参数，扫描全文件对该 helper 的全部调用；
        # 若任一调用点传入动态表达式（非字面量），绝不静默放行，返回 None 暴露为未解析动态调用。
        enclosing = _extract_enclosing_dart_helper(clean, call_pos)
        if enclosing and enclosing[1] == expr:
            helper_name = enclosing[0]
            methods: Set[str] = set()
            has_unresolved_caller = False
            for hm in re.finditer(rf"\b{re.escape(helper_name)}\s*\(", clean):
                args_str, after_args = extract_balanced_block(clean, hm.end() - 1, "(", ")")
                tail = clean[after_args : after_args + 24].lstrip()
                if tail.startswith("{") or tail.startswith("async") or tail.startswith("=>"):
                    continue
                first_helper_arg = _split_first_arg(args_str).strip()
                lit_arg = re.fullmatch(r"['\"]([A-Za-z0-9_]+)['\"]", first_helper_arg)
                if lit_arg:
                    methods.add(lit_arg.group(1))
                else:
                    has_unresolved_caller = True
            if methods and not has_unresolved_caller:
                return methods
            if has_unresolved_caller:
                return None

        # 3. 局部变量：在调用点前 800 字符内查找字面量或三元赋值
        window = clean[max(0, call_pos - 800) : call_pos]
        m_tern = re.findall(
            rf"\b{re.escape(expr)}\s*=\s*[^;]*\?\s*['\"]([A-Za-z0-9_]+)['\"]\s*:\s*['\"]([A-Za-z0-9_]+)['\"]",
            window,
            re.S,
        )
        if m_tern:
            return {m_tern[-1][0], m_tern[-1][1]}
        m_lits = re.findall(rf"\b{re.escape(expr)}\s*=\s*['\"]([A-Za-z0-9_]+)['\"]", window)
        if m_lits:
            return set(m_lits)

    return None


def _split_first_arg(args_text: str) -> str:
    depth_p = depth_b = depth_c = 0
    i = 0
    n = len(args_text)
    while i < n:
        ch = args_text[i]
        if ch in ('"', "'"):
            quote = ch
            i += 1
            while i < n:
                if args_text[i] == "\\" and i + 1 < n:
                    i += 2
                    continue
                if args_text[i] == quote:
                    i += 1
                    break
                i += 1
            continue
        if ch == "(":
            depth_p += 1
        elif ch == ")":
            depth_p -= 1
        elif ch == "[":
            depth_b += 1
        elif ch == "]":
            depth_b -= 1
        elif ch == "{":
            depth_c += 1
        elif ch == "}":
            depth_c -= 1
        elif ch == "," and depth_p == 0 and depth_b == 0 and depth_c == 0:
            return args_text[:i]
        i += 1
    return args_text


def scan_dart_calls(root: Path, report: AuditReport) -> None:
    lib_dir = root / "lib"
    dart_files: Dict[Path, str] = {}
    for path in sorted(lib_dir.rglob("*.dart")):
        raw = path.read_text(encoding="utf-8-sig")
        dart_files[path] = strip_comments_preserve_lines(raw)

    global_consts, global_channels = _collect_dart_global_symbols(dart_files)

    # part 文件共享其主库声明的 MethodChannel 变量
    part_of_parent_channels: Dict[Path, Dict[str, str]] = {}
    for path, clean in dart_files.items():
        rel = path.relative_to(root).as_posix()
        local_channels = _collect_dart_file_channels(clean, rel, global_channels, global_consts)
        for pm in re.finditer(r"^\s*part\s+['\"]([^'\"]+)['\"]\s*;", clean, re.M):
            part_path = (path.parent / pm.group(1)).resolve()
            part_of_parent_channels[part_path] = local_channels

    invoke_re = re.compile(
        r"((?:const\s+)?MethodChannel\s*\(\s*['\"][^'\"]+['\"]\s*\)|[A-Za-z_][A-Za-z0-9_]*(?:\.[A-Za-z_][A-Za-z0-9_]*)?)"
        r"\s*\.\s*(invokeMethod|invokeMapMethod|invokeListMethod)\s*(?:<[^>]*>)?\s*\(",
        re.S,
    )

    for path, clean in dart_files.items():
        rel = path.relative_to(root).as_posix()
        var_to_channel: Dict[str, str] = {}
        if path.resolve() in part_of_parent_channels:
            var_to_channel.update(part_of_parent_channels[path.resolve()])
        var_to_channel.update(_collect_dart_file_channels(clean, rel, global_channels, global_consts))

        for m in invoke_re.finditer(clean):
            receiver = m.group(1).strip()
            invoke_kind = m.group(2)
            line_no = clean.count("\n", 0, m.start()) + 1

            channel_name: Optional[str] = None
            inline_ch = re.fullmatch(r"(?:const\s+)?MethodChannel\s*\(\s*['\"]([^'\"]+)['\"]\s*\)", receiver)
            if inline_ch:
                channel_name = inline_ch.group(1)
            elif receiver in var_to_channel:
                channel_name = var_to_channel[receiver]
            elif receiver in global_channels:
                channel_name = global_channels[receiver]

            if channel_name is None:
                if "MethodChannel" in clean and receiver not in ("super", "widget"):
                    report.unresolved_channels.append((rel, line_no, receiver))
                continue

            if not channel_name.startswith(OWN_CHANNEL_PREFIX):
                continue

            args_text, _ = extract_balanced_block(clean, m.end() - 1, "(", ")")
            first_arg = _split_first_arg(args_text).strip()
            lit = re.fullmatch(r"['\"]([A-Za-z0-9_]+)['\"]", first_arg)
            if lit:
                report.dart_calls.append(
                    DartChannelCall(
                        channel=channel_name,
                        method=lit.group(1),
                        file=rel,
                        line=line_no,
                        invoke_kind=invoke_kind,
                    )
                )
            else:
                resolved_methods = _resolve_dynamic_dart_method_names(clean, m.start(), first_arg)
                if resolved_methods:
                    for method_name in sorted(resolved_methods):
                        report.dart_calls.append(
                            DartChannelCall(
                                channel=channel_name,
                                method=method_name,
                                file=rel,
                                line=line_no,
                                invoke_kind=invoke_kind,
                            )
                        )
                else:
                    report.unresolved_dynamic_calls.append((rel, line_no, f"{channel_name} :: {first_arg}"))


def _extract_top_level_when_string_cases(when_body: str) -> Set[str]:
    """仅提取 when (...) { ... } 顶层分支（深度 0）中 `->` 左侧的字符串常量（支持多别名 `"a", "b" ->`）。"""
    methods: Set[str] = set()
    i = 0
    n = len(when_body)
    depth_brace = 0
    depth_paren = 0
    buf: List[str] = []

    while i < n:
        ch = when_body[i]
        if ch == '"':
            start = i
            i += 1
            while i < n:
                if when_body[i] == "\\" and i + 1 < n:
                    i += 2
                    continue
                if when_body[i] == '"':
                    i += 1
                    break
                i += 1
            if depth_brace == 0 and depth_paren == 0:
                buf.append(when_body[start:i])
            continue
        if ch == "{":
            depth_brace += 1
            buf.clear()
        elif ch == "}":
            depth_brace = max(0, depth_brace - 1)
            buf.clear()
        elif ch == "(":
            depth_paren += 1
        elif ch == ")":
            depth_paren = max(0, depth_paren - 1)
        elif depth_brace == 0 and depth_paren == 0 and when_body.startswith("->", i):
            lhs = "".join(buf).strip()
            lhs_tail = lhs.splitlines()[-1] if lhs else ""
            if not re.search(r"\"[A-Za-z0-9_]+\"", lhs_tail) and lhs:
                lhs_tail = lhs
            if not re.search(r"\belse\b", lhs_tail):
                for sm in re.finditer(r"\"([A-Za-z0-9_]+)\"", lhs_tail):
                    methods.add(sm.group(1))
            buf.clear()
            i += 2
            continue
        elif depth_brace == 0 and depth_paren == 0:
            if ch == ";" or (ch == "\n" and buf and not "".join(buf).rstrip().endswith(",")):
                buf.clear()
            else:
                buf.append(ch)
        i += 1
    return methods


def _extract_kotlin_methods_from_body(body: str) -> Set[str]:
    methods: Set[str] = set()
    for wm in re.finditer(r"\bwhen\s*\(\s*[A-Za-z_][A-Za-z0-9_]*\.method\s*\)\s*\{", body):
        when_body, _ = extract_balanced_block(body, wm.end() - 1)
        methods.update(_extract_top_level_when_string_cases(when_body))
    for im in re.finditer(r"\b[A-Za-z_][A-Za-z0-9_]*\.method\s*==\s*\"([A-Za-z0-9_]+)\"", body):
        methods.add(im.group(1))
    return methods


def _find_kotlin_class_body_open(clean: str, after_name_pos: int) -> Optional[int]:
    """跳过 Kotlin 类主构造器 (...) 与继承列表，定位真正的类体 `{`（不被默认参数 `{ it() }` 欺骗）。"""
    i = after_name_pos
    n = len(clean)
    depth_paren = 0
    depth_angle = 0
    while i < n:
        ch = clean[i]
        if ch in ('"', "'"):
            quote = ch
            i += 1
            while i < n:
                if clean[i] == "\\" and i + 1 < n:
                    i += 2
                    continue
                if clean[i] == quote:
                    i += 1
                    break
                i += 1
            continue
        if ch == "(":
            depth_paren += 1
        elif ch == ")":
            depth_paren = max(0, depth_paren - 1)
        elif ch == "<":
            depth_angle += 1
        elif ch == ">" and depth_angle > 0:
            depth_angle -= 1
        elif ch == "{" and depth_paren == 0 and depth_angle == 0:
            return i
        elif ch == ";" and depth_paren == 0:
            return None
        i += 1
    return None


def scan_kotlin_handlers(root: Path, report: AuditReport) -> None:
    kt_dir = root / "android/app/src/main/kotlin"
    kt_files: Dict[Path, str] = {}
    for path in sorted(kt_dir.rglob("*.kt")):
        kt_files[path] = strip_comments_preserve_lines(path.read_text(encoding="utf-8-sig"))

    # 1. 收集所有类/对象的 METHOD_CHANNEL / EVENT_CHANNEL 常量与类体
    const_map: Dict[str, str] = {}
    const_refs: Dict[str, str] = {}
    class_bodies: Dict[str, str] = {}

    for _, clean in kt_files.items():
        for cm in re.finditer(r"\b(?:class|object)\s+([A-Za-z_][A-Za-z0-9_]*)\b", clean):
            cls = cm.group(1)
            open_idx = _find_kotlin_class_body_open(clean, cm.end())
            if open_idx is None:
                continue
            body, _ = extract_balanced_block(clean, open_idx)
            class_bodies[cls] = body
            for m in re.finditer(r"const\s+val\s+(METHOD_CHANNEL|EVENT_CHANNEL)\s*=\s*\"([^\"]+)\"", body):
                const_map[f"{cls}.{m.group(1)}"] = m.group(2)
            for m in re.finditer(
                r"const\s+val\s+(METHOD_CHANNEL|EVENT_CHANNEL)\s*=\s*([A-Za-z_][A-Za-z0-9_]*\.(?:METHOD_CHANNEL|EVENT_CHANNEL))",
                body,
            ):
                const_refs[f"{cls}.{m.group(1)}"] = m.group(2)

    for _ in range(3):
        for k, ref in list(const_refs.items()):
            if ref in const_map:
                const_map[k] = const_map[ref]

    def resolve_kt_channel(expr: str, current_class: Optional[str]) -> Optional[str]:
        expr = expr.strip()
        lit = re.fullmatch(r"\"([^\"]+)\"", expr)
        if lit:
            return lit.group(1)
        if expr in const_map:
            return const_map[expr]
        if expr in ("METHOD_CHANNEL", "EVENT_CHANNEL") and current_class:
            return const_map.get(f"{current_class}.{expr}")
        return None

    # 2. 为每个类提取 onMethodCall(call, result) 及同文件/同类转发 helper
    class_on_method_call: Dict[str, Set[str]] = {}
    for cls, body in class_bodies.items():
        fm = re.search(r"\bfun\s+onMethodCall\s*\([^)]*\)\s*(?::\s*Unit\s*)?\{", body)
        if fm:
            fn_body, _ = extract_balanced_block(body, fm.end() - 1)
            methods = _extract_kotlin_methods_from_body(fn_body)
            for dm in re.finditer(r"\b([A-Za-z_][A-Za-z0-9_]*)\s*\(\s*call\s*,\s*result\s*\)", fn_body):
                helper_name = dm.group(1)
                hm = re.search(rf"\bfun\s+{re.escape(helper_name)}\s*\([^)]*\)\s*(?::\s*Unit\s*)?\{{", body)
                if hm:
                    h_body, _ = extract_balanced_block(body, hm.end() - 1)
                    methods.update(_extract_kotlin_methods_from_body(h_body))
            class_on_method_call[cls] = methods

    # 3. 解析 MainActivity 中的属性名 -> Controller 类名（精确使用配对大括号解析 by lazy { ... }）
    main_prop_to_class: Dict[str, str] = {}
    main_body = class_bodies.get("MainActivity", "")
    for pm in re.finditer(
        r"(?:private\s+)?(?:val|var)\s+([A-Za-z_][A-Za-z0-9_]*)\s*(?::\s*([A-Za-z_][A-Za-z0-9_]*)\??)?\s*by\s+lazy\s*\{",
        main_body,
    ):
        prop = pm.group(1)
        explicit_type = pm.group(2)
        lazy_block, _ = extract_balanced_block(main_body, pm.end() - 1)
        if explicit_type and explicit_type in class_on_method_call:
            main_prop_to_class[prop] = explicit_type
            continue
        for cls in class_on_method_call:
            if re.search(rf"\b{re.escape(cls)}\s*\(", lazy_block):
                main_prop_to_class[prop] = cls
                break
    for lm in re.finditer(
        r"(?:private\s+)?(?:val|var)\s+([A-Za-z_][A-Za-z0-9_]*)\s*=\s*([A-Za-z_][A-Za-z0-9_]*)\s*\(",
        main_body,
    ):
        if lm.group(2) in class_on_method_call:
            main_prop_to_class[lm.group(1)] = lm.group(2)

    # 4. 扫描全部 Kotlin 文件里的 MethodChannel 与 EventChannel 注册
    for cls, body in class_bodies.items():
        # EventChannel 注册：支持内联 EventChannel(...).setStreamHandler 与变量赋名后注册
        for em in re.finditer(
            r"EventChannel\s*\([^,]+,\s*([^)]+)\)\s*\.\s*setStreamHandler\s*\(",
            body,
        ):
            ch = resolve_kt_channel(em.group(1), cls)
            if ch and ch.startswith(OWN_CHANNEL_PREFIX):
                report.kotlin_event_channels.add(ch)
        ev_var_channels: Dict[str, str] = {}
        for em in re.finditer(
            r"\b(?:val|var)\s+([A-Za-z_][A-Za-z0-9_]*)\s*=\s*EventChannel\s*\([^,]+,\s*([^)]+)\)",
            body,
        ):
            ch = resolve_kt_channel(em.group(2), cls)
            if ch and ch.startswith(OWN_CHANNEL_PREFIX):
                ev_var_channels[em.group(1)] = ch
        for em in re.finditer(
            r"\b([A-Za-z_][A-Za-z0-9_]*)\s*\.\s*setStreamHandler\s*\(",
            body,
        ):
            ch = ev_var_channels.get(em.group(1))
            if ch and ch.startswith(OWN_CHANNEL_PREFIX):
                report.kotlin_event_channels.add(ch)

        # MethodChannel 内联 lambda / 转发注册
        for m in re.finditer(
            r"MethodChannel\s*\([^,]+,\s*([^)]+)\)\s*\.\s*setMethodCallHandler\s*\{",
            body,
        ):
            ch = resolve_kt_channel(m.group(1), cls)
            if not ch or not ch.startswith(OWN_CHANNEL_PREFIX):
                continue
            handler_body, _ = extract_balanced_block(body, m.end() - 1)
            methods = report.kotlin_channels.setdefault(ch, set())
            methods.update(_extract_kotlin_methods_from_body(handler_body))
            for fm in re.finditer(
                r"\b([A-Za-z_][A-Za-z0-9_]*)\.onMethodCall\s*\(\s*call\s*,\s*result\s*\)",
                handler_body,
            ):
                target_cls = main_prop_to_class.get(fm.group(1))
                if target_cls and target_cls in class_on_method_call:
                    methods.update(class_on_method_call[target_cls])

        # MethodChannel 变量 + 方法引用注册：val channel = MethodChannel(...); channel.setMethodCallHandler(::onMethodCall)
        var_channels: Dict[str, str] = {}
        for m in re.finditer(
            r"\bval\s+([A-Za-z_][A-Za-z0-9_]*)\s*=\s*MethodChannel\s*\([^,]+,\s*([^)]+)\)",
            body,
        ):
            ch = resolve_kt_channel(m.group(2), cls)
            if ch and ch.startswith(OWN_CHANNEL_PREFIX):
                var_channels[m.group(1)] = ch
        for m in re.finditer(
            r"\b([A-Za-z_][A-Za-z0-9_]*)\.setMethodCallHandler\s*\(\s*::onMethodCall\s*\)",
            body,
        ):
            ch = var_channels.get(m.group(1))
            if ch and cls in class_on_method_call:
                report.kotlin_channels.setdefault(ch, set()).update(class_on_method_call[cls])


def audit_project(root: Path) -> AuditReport:
    report = AuditReport()
    scan_dart_calls(root, report)
    scan_kotlin_handlers(root, report)

    for call in report.dart_calls:
        registered = set(report.kotlin_channels.get(call.channel, set()))
        if call.channel in report.kotlin_event_channels:
            registered.update({"listen", "cancel"})
        if call.method not in registered:
            report.missing.append(call)
    return report


def main(argv: Optional[List[str]] = None) -> int:
    parser = argparse.ArgumentParser(
        description="Verify Dart <-> Android MethodChannel contract per channel."
    )
    parser.add_argument("--root", type=Path, default=Path(__file__).resolve().parent.parent)
    parser.add_argument("--json", action="store_true", dest="as_json")
    args = parser.parse_args(argv)

    report = audit_project(args.root.resolve())

    if args.as_json:
        payload = {
            "ok": report.ok,
            "channelCount": len(report.kotlin_channels),
            "eventChannelCount": len(report.kotlin_event_channels),
            "dartCallCount": len(report.dart_calls),
            "uniqueDartPairs": len({(c.channel, c.method) for c in report.dart_calls}),
            "missing": [c.__dict__ for c in report.missing],
            "unresolvedDynamicCalls": report.unresolved_dynamic_calls,
            "unresolvedChannels": report.unresolved_channels,
        }
        print(json.dumps(payload, ensure_ascii=False, indent=2))
    else:
        unique_pairs = {(c.channel, c.method) for c in report.dart_calls}
        total_registered = sum(len(v) for v in report.kotlin_channels.values())
        print(
            f"MethodChannel audit: {len(report.kotlin_channels)} MethodChannels "
            f"({total_registered} registered methods) + {len(report.kotlin_event_channels)} EventChannels, "
            f"{len(report.dart_calls)} Dart calls ({len(unique_pairs)} unique channel::method pairs)."
        )
        if report.missing:
            print("FAIL Missing Kotlin handlers for Dart calls:", file=sys.stderr)
            for c in report.missing:
                print(
                    f"  - {c.channel} :: {c.method}  ({c.file}:{c.line} via {c.invoke_kind})",
                    file=sys.stderr,
                )
        if report.unresolved_dynamic_calls:
            print("FAIL Unresolved dynamic Dart MethodChannel calls:", file=sys.stderr)
            for file, line, expr in report.unresolved_dynamic_calls:
                print(f"  - {file}:{line} :: {expr}", file=sys.stderr)
        if report.unresolved_channels:
            print("FAIL Unresolved Dart MethodChannel receivers:", file=sys.stderr)
            for file, line, recv in report.unresolved_channels:
                print(f"  - {file}:{line} :: receiver={recv}", file=sys.stderr)
        if report.ok:
            print("MethodChannel contract OK: 0 missing, 0 unresolved.")

    return 0 if report.ok else 1


if __name__ == "__main__":
    raise SystemExit(main())
