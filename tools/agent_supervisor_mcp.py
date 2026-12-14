#!/usr/bin/env python3
"""Local stdio MCP server for StarMD dual-reviewer supervision (agy + DeepSeek via opencode)."""

from __future__ import annotations

import concurrent.futures
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
from dataclasses import dataclass
from pathlib import Path
from typing import Any, BinaryIO, Callable

REPO_ROOT = Path(__file__).resolve().parent.parent
DEFAULT_AGY_FALLBACK = Path(r"C:\Users\lenovo\AppData\Local\agy\bin\agy.exe")
DEFAULT_AGY_EFFORT = "medium"
DEFAULT_DEEPSEEK_MODEL = "deepseek/deepseek-flash"
DEFAULT_TIMEOUT_SECONDS = 180
AGY_INLINE_PROMPT_LIMIT = 6000
MAX_DEBATE_ROUNDS = 2
CREATE_NO_WINDOW = getattr(subprocess, "CREATE_NO_WINDOW", 0)

VERDICT_LINE_RE = re.compile(
    r"^\s*(?:[*_`#>\-\s]*)VERDICT\s*[:：]\s*(PASS|REJECT)\b",
    re.IGNORECASE,
)


@dataclass(frozen=True)
class ReviewerResult:
    reviewer: str
    ok: bool
    output: str
    stderr: str
    returncode: int | None
    error: str = ""


RunnerFn = Callable[[str, str, Path, str], ReviewerResult]


def log_stderr(message: str) -> None:
    """Write diagnostic messages strictly to stderr so stdout stays pure JSON-RPC."""
    sys.stderr.write(f"[agent-supervisor-mcp] {message}\n")
    sys.stderr.flush()


def resolve_agy_bin() -> str:
    found = shutil.which("agy")
    if found:
        return found
    if DEFAULT_AGY_FALLBACK.is_file():
        return str(DEFAULT_AGY_FALLBACK)
    raise FileNotFoundError(
        f"未找到 agy CLI（PATH 中无 agy，且兜底路径不存在: {DEFAULT_AGY_FALLBACK}）"
    )


def resolve_opencode_bin() -> str:
    found = shutil.which("opencode.cmd") or shutil.which("opencode")
    if found:
        candidate = Path(found)
        if candidate.suffix.lower() == ".cmd":
            native_exe = candidate.parent / "node_modules" / "@opencode" / "cli" / "bin" / "opencode.exe"
            if native_exe.is_file():
                return str(native_exe)
        return found
    raise FileNotFoundError("未找到 opencode.cmd 或 opencode CLI")


def resolve_agy_effort() -> str:
    env_effort = os.environ.get("SUPERVISOR_AGY_EFFORT", "").strip()
    return env_effort or DEFAULT_AGY_EFFORT


def resolve_deepseek_model(model_arg: Any) -> str:
    if isinstance(model_arg, str) and model_arg.strip():
        return model_arg.strip()
    env_model = os.environ.get("SUPERVISOR_DEEPSEEK_MODEL", "").strip()
    if env_model:
        return env_model
    return DEFAULT_DEEPSEEK_MODEL


def _run_subprocess(
    cmd: list[str],
    *,
    cwd: Path,
    input_text: str | None = None,
    timeout_sec: int = DEFAULT_TIMEOUT_SECONDS,
) -> subprocess.CompletedProcess[str]:
    return subprocess.run(
        cmd,
        cwd=str(cwd),
        input=input_text,
        stdin=None if input_text is not None else subprocess.DEVNULL,
        capture_output=True,
        text=True,
        encoding="utf-8",
        errors="replace",
        timeout=timeout_sec,
        creationflags=CREATE_NO_WINDOW,
    )


def run_agy(prompt: str, cwd: Path, timeout_sec: int = DEFAULT_TIMEOUT_SECONDS) -> ReviewerResult:
    try:
        agy_bin = resolve_agy_bin()
    except FileNotFoundError as exc:
        return ReviewerResult("agy", False, "", "", None, str(exc))

    base_cmd = [
        agy_bin,
        "--effort",
        resolve_agy_effort(),
        "--disable-slash-commands",
        "--output-format",
        "text",
        "--print-timeout",
        f"{timeout_sec}s",
    ]
    tmp_path: Path | None = None
    try:
        use_inline = (
            len(prompt) <= AGY_INLINE_PROMPT_LIMIT
            and not agy_bin.lower().endswith((".cmd", ".bat"))
            and not prompt.startswith("-")
        )
        if use_inline:
            cmd = [*base_cmd, "-p", prompt]
        else:
            with tempfile.NamedTemporaryFile(
                mode="w",
                suffix=".md",
                prefix="starmd_agy_prompt_",
                encoding="utf-8",
                delete=False,
            ) as tmp_file:
                tmp_file.write(prompt)
                tmp_path = Path(tmp_file.name)
            short_prompt = (
                f"请严格只读读取文件 {tmp_path} 中的完整指令（若被字节截断则用 ByteOffset 读完剩余部分），"
                "然后直接按要求一次性输出结果。除读取该提示文件外，禁止调用任何其他工具或命令，"
                "严禁修改、创建或删除任何文件。"
            )
            cmd = [*base_cmd, "-p", short_prompt]

        proc = _run_subprocess(cmd, cwd=cwd, timeout_sec=timeout_sec + 30)
    except subprocess.TimeoutExpired as exc:
        stderr = exc.stderr if isinstance(exc.stderr, str) else ""
        return ReviewerResult("agy", False, "", stderr, None, f"agy 执行超时（>{timeout_sec + 30}s）")
    except OSError as exc:
        return ReviewerResult("agy", False, "", "", None, f"agy 启动失败: {exc}")
    finally:
        if tmp_path is not None:
            try:
                tmp_path.unlink(missing_ok=True)
            except OSError as exc:
                log_stderr(f"清理临时文件失败 {tmp_path}: {exc}")

    stdout = (proc.stdout or "").strip()
    stderr = (proc.stderr or "").strip()
    if proc.returncode != 0:
        return ReviewerResult(
            "agy",
            False,
            stdout,
            stderr,
            proc.returncode,
            f"agy 返回非零退出码 {proc.returncode}",
        )
    if not stdout:
        return ReviewerResult("agy", False, stdout, stderr, proc.returncode, "agy 返回空输出")
    return ReviewerResult("agy", True, stdout, stderr, proc.returncode)


def _extract_opencode_text(raw_stdout: str) -> str:
    """Extract text content from opencode `--format json` NDJSON output."""
    text_parts: list[str] = []
    parsed_any = False
    for line in raw_stdout.splitlines():
        stripped = line.strip()
        if not stripped:
            continue
        try:
            event = json.loads(stripped)
        except json.JSONDecodeError:
            continue
        if not isinstance(event, dict):
            continue
        parsed_any = True
        if event.get("type") == "text":
            part = event.get("part")
            if isinstance(part, dict) and isinstance(part.get("text"), str):
                text_parts.append(part["text"])
    if parsed_any:
        return "".join(text_parts).strip()
    return raw_stdout.strip()


def run_opencode(
    prompt: str,
    cwd: Path,
    model: str,
    timeout_sec: int = DEFAULT_TIMEOUT_SECONDS,
) -> ReviewerResult:
    try:
        opencode_bin = resolve_opencode_bin()
    except FileNotFoundError as exc:
        return ReviewerResult("deepseek", False, "", "", None, str(exc))

    cmd = [
        opencode_bin,
        "run",
        "--standalone",
        "-m",
        model,
        "--agent",
        "plan",
        "--archived",
        "--format",
        "json",
    ]
    try:
        proc = _run_subprocess(cmd, cwd=cwd, input_text=prompt, timeout_sec=timeout_sec)
    except subprocess.TimeoutExpired as exc:
        stderr = exc.stderr if isinstance(exc.stderr, str) else ""
        return ReviewerResult(
            "deepseek", False, "", stderr, None, f"opencode 执行超时（>{timeout_sec}s）"
        )
    except OSError as exc:
        return ReviewerResult("deepseek", False, "", "", None, f"opencode 启动失败: {exc}")

    stdout = _extract_opencode_text(proc.stdout or "")
    stderr = (proc.stderr or "").strip()
    if proc.returncode != 0:
        return ReviewerResult(
            "deepseek",
            False,
            stdout,
            stderr,
            proc.returncode,
            f"opencode 返回非零退出码 {proc.returncode}",
        )
    if not stdout:
        return ReviewerResult("deepseek", False, stdout, stderr, proc.returncode, "opencode 返回空输出")
    return ReviewerResult("deepseek", True, stdout, stderr, proc.returncode)


def default_runner(reviewer: str, prompt: str, cwd: Path, model: str) -> ReviewerResult:
    if reviewer == "agy":
        return run_agy(prompt, cwd)
    if reviewer == "deepseek":
        return run_opencode(prompt, cwd, model)
    raise ValueError(f"未知审查者: {reviewer}")


def run_both_parallel(
    agy_prompt: str,
    deepseek_prompt: str,
    cwd: Path,
    model: str,
    runner: RunnerFn = default_runner,
) -> tuple[ReviewerResult, ReviewerResult]:
    with concurrent.futures.ThreadPoolExecutor(max_workers=2) as pool:
        fut_agy = pool.submit(runner, "agy", agy_prompt, cwd, model)
        fut_ds = pool.submit(runner, "deepseek", deepseek_prompt, cwd, model)
        return fut_agy.result(), fut_ds.result()


def _run_git(cwd: Path, args: list[str]) -> str:
    proc = _run_subprocess(["git", "-C", str(cwd), *args], cwd=cwd, timeout_sec=60)
    if proc.returncode != 0:
        stderr = (proc.stderr or "").strip()
        raise RuntimeError(f"git {' '.join(args)} 失败（退出码 {proc.returncode}）: {stderr}")
    return proc.stdout or ""


def _parse_porcelain_z(raw_status: str) -> tuple[list[str], list[str]]:
    """Return (summary_lines, untracked_paths) from `git status --porcelain=v1 -z -uall`."""
    tokens = raw_status.split("\0")
    summary_lines: list[str] = []
    untracked_paths: list[str] = []
    idx = 0
    while idx < len(tokens):
        entry = tokens[idx]
        idx += 1
        if not entry:
            continue
        code = entry[:2]
        path = entry[3:] if len(entry) > 3 else ""
        if "R" in code or "C" in code:
            orig_path = tokens[idx] if idx < len(tokens) else ""
            idx += 1
            summary_lines.append(f"{code} {orig_path} -> {path}")
        else:
            summary_lines.append(f"{code} {path}")
            if code == "??" and path:
                untracked_paths.append(path)
    return summary_lines, untracked_paths


def collect_git_context(cwd: Path, paths: list[str] | None) -> str:
    repo_root = Path(_run_git(cwd, ["rev-parse", "--show-toplevel"]).strip())
    path_args = ["--", *paths] if paths else []
    raw_status = _run_git(cwd, ["status", "--porcelain=v1", "-z", "-uall", *path_args])
    status_lines, untracked_paths = _parse_porcelain_z(raw_status)
    staged_diff = _run_git(cwd, ["diff", "--staged", "--no-color", *path_args]).strip()
    unstaged_diff = _run_git(cwd, ["diff", "--no-color", *path_args]).strip()

    untracked_sections: list[str] = []
    for rel_path in untracked_paths:
        file_path = repo_root / rel_path
        if not file_path.is_file():
            continue
        raw_bytes = file_path.read_bytes()
        if b"\x00" in raw_bytes:
            untracked_sections.append(f"--- untracked binary file: {rel_path} ({len(raw_bytes)} bytes) ---")
        else:
            text = raw_bytes.decode("utf-8", errors="replace")
            untracked_sections.append(f"--- untracked file: {rel_path} ---\n{text}")

    if not status_lines and not staged_diff and not unstaged_diff and not untracked_sections:
        scope = ", ".join(paths) if paths else "当前工作区"
        raise RuntimeError(f"{scope} 没有检测到 staged、unstaged 或未跟踪改动，无法执行变更审查。")

    parts = [
        "### Git Status",
        "\n".join(status_lines) if status_lines else "(无)",
    ]
    if staged_diff:
        parts.extend(["### Staged Diff (`git diff --staged`)", staged_diff])
    if unstaged_diff:
        parts.extend(["### Unstaged Diff (`git diff`)", unstaged_diff])
    if untracked_sections:
        parts.extend(["### Untracked Files", "\n\n".join(untracked_sections)])
    return "\n\n".join(parts)


def load_codex_rules(cwd: Path) -> str:
    for candidate in (cwd / "agents_codex.md", REPO_ROOT / "agents_codex.md"):
        if candidate.is_file():
            return candidate.read_text(encoding="utf-8", errors="replace").strip()
    return ""


def load_context_files(cwd: Path, context_files: list[str] | None) -> str:
    if not context_files:
        return ""
    sections: list[str] = []
    for raw_path in context_files:
        p = Path(raw_path)
        target = p if p.is_absolute() else (cwd / p)
        if not target.is_file():
            raise FileNotFoundError(f"上下文文件不存在: {target}")
        raw_bytes = target.read_bytes()
        if b"\x00" in raw_bytes:
            raise ValueError(f"上下文文件为二进制文件，无法作为文本读取: {target}")
        content = raw_bytes.decode("utf-8", errors="replace")
        sections.append(f"--- file: {raw_path} ---\n{content}")
    return "\n\n".join(sections)


def parse_verdict(text: str) -> str | None:
    """Parse VERDICT: PASS|REJECT from the opening header lines only."""
    checked = 0
    for line in text.splitlines():
        if not line.strip():
            continue
        match = VERDICT_LINE_RE.match(line)
        if match:
            return match.group(1).upper()
        checked += 1
        if checked >= 3:
            break
    return None


def _format_failure_report(context: str, failures: list[ReviewerResult]) -> dict[str, Any]:
    lines = [
        "VERDICT: ERROR",
        f"阶段: {context}",
        "",
    ]
    for item in failures:
        lines.append(f"### {item.reviewer} 失败")
        lines.append(f"- 原因: {item.error}")
        if item.returncode is not None:
            lines.append(f"- 退出码: {item.returncode}")
        lines.append(f"- stderr: {item.stderr or '(空)'}")
        if item.output:
            lines.append(f"- stdout:\n{item.output}")
        lines.append("")
    return {
        "content": [{"type": "text", "text": "\n".join(lines).strip()}],
        "isError": True,
    }


def _build_review_prompt(
    *,
    summary: str,
    cwd: Path,
    paths: list[str] | None,
    rules_text: str,
    diff_context: str,
) -> str:
    scope = ", ".join(paths) if paths else "全仓库工作区改动"
    rules_block = f"## 仓库反过度防御与编码规则（agents_codex.md）\n{rules_text}\n\n" if rules_text else ""
    return (
        "你现在担任 StarMD 项目的只读代码与规则审查者。\n"
        "【硬性约束】你必须严格只读审查：禁止修改、创建、删除任何文件，禁止执行会改变工作区状态的命令。\n"
        "【效率约束】所有待审查的规则与代码变更已完整附在下方。不要再调用任何额外工具（不要 Read 其他文件、不要 Glob/Grep、不要运行 git 或测试命令），直接基于下方材料一次性输出精简审查结果。\n\n"
        "请基于以下改动说明、仓库规则与实际 diff 进行独立审查，重点关注：\n"
        "1. 是否存在过度防御（推测性校验/清洗/回退、重复校验、阻断连续操作、连坐撤销、多余抽象层、静默降级、为臆造限制编写锁死测试）；\n"
        "2. 是否存在真实逻辑错误、边界回归、契约不一致或测试未测真实行为。\n"
        "注意：不要因为“可以更谨慎”而臆造多余防御；仅针对真实故障或明确违反规则的问题提出阻塞项。\n\n"
        f"- 工作区: {cwd}\n"
        f"- 审查范围: {scope}\n"
        f"- 实现者摘要: {summary}\n\n"
        f"{rules_block}"
        f"## 实际工作区变更\n{diff_context}\n\n"
        "## 输出格式要求（必须严格遵守）\n"
        "第一行必须严格输出 `VERDICT: PASS` 或 `VERDICT: REJECT`（二选一，不要附加其他前缀）。\n"
        "随后按以下标题输出：\n"
        "阻塞项:\n- （若无阻塞项写“无”；若有，写明具体文件/行为、触发条件及依据）\n"
        "建议项:\n- （若无写“无”）\n"
    )


def _build_cross_check_prompt(
    *,
    reviewer_name: str,
    other_name: str,
    base_prompt: str,
    own_r1: str,
    other_r1: str,
) -> str:
    return (
        f"你是审查者 {reviewer_name}。现在进入交叉复核阶段（仅此一轮）。\n"
        "【硬性约束】严格只读，禁止修改任何文件。所有材料与第 1 轮意见已附在下方，不要再调用任何额外工具，直接一次性输出最终裁决。\n"
        "第 1 轮独立盲审中，你与另一位审查者结论不一致。\n"
        "请认真核对对方指出的问题是否成立，同时警惕对方或自己陷入“过度防御/吹毛求疵”或漏掉真实缺陷，然后给出最终独立裁决。\n\n"
        "### 原始审查材料\n"
        f"{base_prompt}\n\n"
        f"### 你（{reviewer_name}）的第 1 轮意见\n{own_r1}\n\n"
        f"### 另一位审查者（{other_name}）的第 1 轮意见\n{other_r1}\n\n"
        "## 最终输出格式要求（必须严格遵守）\n"
        "第一行必须严格输出 `VERDICT: PASS` 或 `VERDICT: REJECT`。\n"
        "随后输出：\n"
        "复核回应:\n- （说明为何维持或改变判断，逐条回应对方关键观点）\n"
        "阻塞项:\n- （若无写“无”）\n"
        "建议项:\n- （若无写“无”）\n"
    )


def _build_ask_prompt(
    *,
    question: str,
    cwd: Path,
    rules_text: str,
    files_text: str,
) -> str:
    rules_block = f"## 仓库反过度防御规则（agents_codex.md）\n{rules_text}\n\n" if rules_text else ""
    files_block = f"## 附带上下文文件\n{files_text}\n\n" if files_text else ""
    return (
        "你现在担任 StarMD 项目的只读技术顾问与规则审查者。\n"
        "【硬性约束】严格只读，禁止修改、创建或删除任何文件。\n"
        "【效率约束】除非问题明确要求查阅未附带的仓库文件，否则不要调用额外工具，直接基于下方材料一次性给出精简务实的结论。\n"
        "请围绕问题直接给出务实、克制、避免过度防御与多余抽象层的分析与建议。\n\n"
        f"- 工作区: {cwd}\n"
        f"- 问题:\n{question}\n\n"
        f"{rules_block}"
        f"{files_block}"
        "请清晰输出你的核心结论、依据与具体取舍。"
    )


def _build_debate_prompt(
    *,
    reviewer_name: str,
    other_name: str,
    round_num: int,
    question: str,
    own_prev: str,
    other_prev: str,
    files_text: str,
) -> str:
    files_block = f"## 附带上下文文件\n{files_text}\n\n" if files_text else ""
    return (
        f"你是审查者 {reviewer_name}，现在进行第 {round_num} 轮交叉互评。\n"
        "【硬性约束】严格只读，禁止修改任何文件。不要再调用额外工具，直接基于双方上一轮意见一次性输出互评结果。\n"
        "请对比你与对方的上一轮回答，指出哪些地方已达成共识，哪些地方仍有分歧（特别是是否过度防御或遗漏关键故障），并给出你修正后的最终立场。\n\n"
        f"### 原始问题\n{question}\n\n"
        f"{files_block}"
        f"### 你（{reviewer_name}）的上一轮回答\n{own_prev}\n\n"
        f"### {other_name} 的上一轮回答\n{other_prev}\n\n"
        "请按以下结构输出：\n"
        "核心结论:\n- ...\n"
        "共识点:\n- ...\n"
        "分歧点:\n- （若无实质分歧写“无”）\n"
    )


def _resolve_cwd(raw_cwd: Any) -> Path:
    if raw_cwd is None or (isinstance(raw_cwd, str) and not raw_cwd.strip()):
        return REPO_ROOT
    if not isinstance(raw_cwd, str):
        raise ValueError("cwd 必须是字符串")
    path = Path(raw_cwd)
    if not path.is_dir():
        raise FileNotFoundError(f"cwd 目录不存在: {path}")
    return path


def _normalize_str_list(value: Any, field_name: str) -> list[str] | None:
    if value is None:
        return None
    if not isinstance(value, list) or not all(isinstance(x, str) for x in value):
        raise ValueError(f"{field_name} 必须是字符串数组")
    cleaned = [x.strip() for x in value if x.strip()]
    return cleaned or None


def _verify_round_verdicts(
    stage: str,
    r_agy: ReviewerResult,
    r_ds: ReviewerResult,
) -> tuple[tuple[str, str] | None, dict[str, Any] | None]:
    failures = [r for r in (r_agy, r_ds) if not r.ok]
    if failures:
        return None, _format_failure_report(stage, failures)

    v_agy = parse_verdict(r_agy.output)
    v_ds = parse_verdict(r_ds.output)
    protocol_errors: list[ReviewerResult] = []
    if v_agy is None:
        protocol_errors.append(
            ReviewerResult("agy", False, r_agy.output, r_agy.stderr, r_agy.returncode, f"{stage}输出缺少明确的 VERDICT: PASS|REJECT")
        )
    if v_ds is None:
        protocol_errors.append(
            ReviewerResult("deepseek", False, r_ds.output, r_ds.stderr, r_ds.returncode, f"{stage}输出缺少明确的 VERDICT: PASS|REJECT")
        )
    if protocol_errors:
        return None, _format_failure_report(f"{stage}裁决解析", protocol_errors)
    assert v_agy is not None and v_ds is not None
    return (v_agy, v_ds), None


def handle_review_changes(args: dict[str, Any], runner: RunnerFn = default_runner) -> dict[str, Any]:
    summary = args.get("summary")
    if not isinstance(summary, str) or not summary.strip():
        return _format_failure_report("参数校验", [ReviewerResult("input", False, "", "", None, "summary 为必填非空字符串")])

    cross_check = args.get("cross_check", True)
    if not isinstance(cross_check, bool):
        return _format_failure_report("参数校验", [ReviewerResult("input", False, "", "", None, "cross_check 必须是布尔值")])

    try:
        cwd = _resolve_cwd(args.get("cwd"))
        paths = _normalize_str_list(args.get("paths"), "paths")
        model = resolve_deepseek_model(args.get("deepseek_model"))
        diff_context = collect_git_context(cwd, paths)
    except Exception as exc:
        return _format_failure_report("收集工作区上下文", [ReviewerResult("git/context", False, "", "", None, str(exc))])

    rules_text = load_codex_rules(cwd)
    review_prompt = _build_review_prompt(
        summary=summary.strip(),
        cwd=cwd,
        paths=paths,
        rules_text=rules_text,
        diff_context=diff_context,
    )

    r1_agy, r1_ds = run_both_parallel(review_prompt, review_prompt, cwd, model, runner=runner)
    r1_verdicts, err = _verify_round_verdicts("第 1 轮独立盲审", r1_agy, r1_ds)
    if err is not None:
        return err
    assert r1_verdicts is not None
    v1_agy, v1_ds = r1_verdicts

    final_agy_v, final_ds_v = v1_agy, v1_ds
    r2_agy: ReviewerResult | None = None
    r2_ds: ReviewerResult | None = None
    cross_checked = False

    if cross_check and v1_agy != v1_ds:
        cross_checked = True
        p2_agy = _build_cross_check_prompt(
            reviewer_name="agy",
            other_name=f"DeepSeek ({model})",
            base_prompt=review_prompt,
            own_r1=r1_agy.output,
            other_r1=r1_ds.output,
        )
        p2_ds = _build_cross_check_prompt(
            reviewer_name=f"DeepSeek ({model})",
            other_name="agy",
            base_prompt=review_prompt,
            own_r1=r1_ds.output,
            other_r1=r1_agy.output,
        )
        r2_agy, r2_ds = run_both_parallel(p2_agy, p2_ds, cwd, model, runner=runner)
        r2_verdicts, err = _verify_round_verdicts("第 2 轮交叉复核", r2_agy, r2_ds)
        if err is not None:
            return err
        assert r2_verdicts is not None
        final_agy_v, final_ds_v = r2_verdicts

    overall = "PASS" if "PASS" in (final_agy_v, final_ds_v) else "REJECT"
    report = [
        f"VERDICT: {overall}",
        f"- agy 最终裁决: {final_agy_v} (R1: {v1_agy})",
        f"- DeepSeek ({model}) 最终裁决: {final_ds_v} (R1: {v1_ds})",
        f"- 是否执行交叉复核: {'是' if cross_checked else '否'}",
        "",
        "## 第 1 轮独立盲审 — agy",
        r1_agy.output,
        "",
        f"## 第 1 轮独立盲审 — DeepSeek ({model})",
        r1_ds.output,
    ]
    if cross_checked and r2_agy is not None and r2_ds is not None:
        report.extend([
            "",
            "## 第 2 轮交叉复核 — agy",
            r2_agy.output,
            "",
            f"## 第 2 轮交叉复核 — DeepSeek ({model})",
            r2_ds.output,
        ])
    return {
        "content": [{"type": "text", "text": "\n".join(report)}],
        "isError": False,
    }


def handle_ask_reviewers(args: dict[str, Any], runner: RunnerFn = default_runner) -> dict[str, Any]:
    question = args.get("question")
    if not isinstance(question, str) or not question.strip():
        return _format_failure_report("参数校验", [ReviewerResult("input", False, "", "", None, "question 为必填非空字符串")])

    raw_rounds = args.get("debate_rounds", 1)
    if isinstance(raw_rounds, bool) or not isinstance(raw_rounds, int):
        return _format_failure_report("参数校验", [ReviewerResult("input", False, "", "", None, "debate_rounds 必须是整数")])
    rounds = max(0, min(raw_rounds, MAX_DEBATE_ROUNDS))

    try:
        cwd = _resolve_cwd(args.get("cwd"))
        context_files = _normalize_str_list(args.get("context_files"), "context_files")
        model = resolve_deepseek_model(args.get("deepseek_model"))
        files_text = load_context_files(cwd, context_files)
    except Exception as exc:
        return _format_failure_report("加载咨询上下文", [ReviewerResult("context", False, "", "", None, str(exc))])

    rules_text = load_codex_rules(cwd)
    base_prompt = _build_ask_prompt(
        question=question.strip(),
        cwd=cwd,
        rules_text=rules_text,
        files_text=files_text,
    )

    cur_agy, cur_ds = run_both_parallel(base_prompt, base_prompt, cwd, model, runner=runner)
    failures = [r for r in (cur_agy, cur_ds) if not r.ok]
    if failures:
        return _format_failure_report("独立回答阶段", failures)

    sections = [
        f"QUESTION_REVIEWERS_DONE (debate_rounds={rounds}, deepseek_model={model})",
        "",
        "## 独立回答 — agy",
        cur_agy.output,
        "",
        f"## 独立回答 — DeepSeek ({model})",
        cur_ds.output,
    ]

    for round_idx in range(1, rounds + 1):
        p_agy = _build_debate_prompt(
            reviewer_name="agy",
            other_name=f"DeepSeek ({model})",
            round_num=round_idx,
            question=question.strip(),
            own_prev=cur_agy.output,
            other_prev=cur_ds.output,
            files_text=files_text,
        )
        p_ds = _build_debate_prompt(
            reviewer_name=f"DeepSeek ({model})",
            other_name="agy",
            round_num=round_idx,
            question=question.strip(),
            own_prev=cur_ds.output,
            other_prev=cur_agy.output,
            files_text=files_text,
        )
        cur_agy, cur_ds = run_both_parallel(p_agy, p_ds, cwd, model, runner=runner)
        failures = [r for r in (cur_agy, cur_ds) if not r.ok]
        if failures:
            return _format_failure_report(f"交叉互评第 {round_idx} 轮", failures)
        heading_suffix = "（最终立场与共识与分歧汇总）" if round_idx == rounds else ""
        sections.extend([
            "",
            f"## 交叉互评第 {round_idx} 轮{heading_suffix} — agy",
            cur_agy.output,
            "",
            f"## 交叉互评第 {round_idx} 轮{heading_suffix} — DeepSeek ({model})",
            cur_ds.output,
        ])

    return {
        "content": [{"type": "text", "text": "\n".join(sections)}],
        "isError": False,
    }


TOOLS_SPEC: list[dict[str, Any]] = [
    {
        "name": "review_changes",
        "description": (
            "调用本地 agy 与 DeepSeek（opencode）只读双审当前工作区变更，"
            "对照 agents_codex.md 反过度防御规则输出 PASS 或 REJECT。"
        ),
        "inputSchema": {
            "type": "object",
            "properties": {
                "summary": {
                    "type": "string",
                    "description": "本次改动的摘要、目的与重点检查方向。",
                },
                "paths": {
                    "type": "array",
                    "items": {"type": "string"},
                    "description": "可选，仅审查指定路径的变更。",
                },
                "cwd": {
                    "type": "string",
                    "description": f"可选，目标工作区目录（默认 {REPO_ROOT}）。",
                },
                "cross_check": {
                    "type": "boolean",
                    "default": True,
                    "description": "双方第 1 轮结论不一致时是否互看意见并交叉复核一轮（默认 true）。",
                },
                "deepseek_model": {
                    "type": "string",
                    "description": "可选，覆盖 DeepSeek 模型；未传时读取 SUPERVISOR_DEEPSEEK_MODEL，默认 deepseek/deepseek-flash。",
                },
            },
            "required": ["summary"],
        },
        "annotations": {"readOnlyHint": True},
    },
    {
        "name": "ask_reviewers",
        "description": (
            "在设计或权衡阶段向 agy 与 DeepSeek（opencode）只读提问，"
            "评估是否过度防御，支持 0-2 轮交叉互评并汇总共识与分歧。"
        ),
        "inputSchema": {
            "type": "object",
            "properties": {
                "question": {
                    "type": "string",
                    "description": "需要双审顾问分析的设计、规则或反过度防御问题。",
                },
                "context_files": {
                    "type": "array",
                    "items": {"type": "string"},
                    "description": "可选，随问题附带的上下文文件路径列表。",
                },
                "cwd": {
                    "type": "string",
                    "description": f"可选，目标工作区目录（默认 {REPO_ROOT}）。",
                },
                "debate_rounds": {
                    "type": "integer",
                    "default": 1,
                    "minimum": 0,
                    "maximum": MAX_DEBATE_ROUNDS,
                    "description": "交叉互评轮数：0 为仅独立回答，1-2 为互评轮数（上限 2）。",
                },
                "deepseek_model": {
                    "type": "string",
                    "description": "可选，覆盖 DeepSeek 模型；未传时读取 SUPERVISOR_DEEPSEEK_MODEL，默认 deepseek/deepseek-flash。",
                },
            },
            "required": ["question"],
        },
        "annotations": {"readOnlyHint": True},
    },
]


def _jsonrpc_error(req_id: Any, code: int, message: str) -> dict[str, Any]:
    return {"jsonrpc": "2.0", "id": req_id, "error": {"code": code, "message": message}}


def handle_jsonrpc_message(
    message: dict[str, Any],
    runner: RunnerFn = default_runner,
) -> dict[str, Any] | None:
    if not isinstance(message, dict):
        return _jsonrpc_error(None, -32600, "Invalid Request")

    method = message.get("method")
    req_id = message.get("id")
    has_id = "id" in message
    params = message.get("params")
    if params is None:
        params = {}

    if not isinstance(method, str):
        return _jsonrpc_error(req_id, -32600, "Invalid Request") if has_id else None

    if not has_id:
        # JSON-RPC notification (e.g. notifications/initialized, notifications/cancelled)
        return None

    if method == "initialize":
        client_version = params.get("protocolVersion") if isinstance(params, dict) else None
        protocol_version = client_version if isinstance(client_version, str) and client_version else "2025-03-26"
        return {
            "jsonrpc": "2.0",
            "id": req_id,
            "result": {
                "protocolVersion": protocol_version,
                "capabilities": {"tools": {"listChanged": False}},
                "serverInfo": {"name": "starmd-agent-supervisor", "version": "1.0.0"},
            },
        }

    if method == "ping":
        return {"jsonrpc": "2.0", "id": req_id, "result": {}}

    if method == "tools/list":
        return {"jsonrpc": "2.0", "id": req_id, "result": {"tools": TOOLS_SPEC}}

    if method == "tools/call":
        if not isinstance(params, dict):
            return _jsonrpc_error(req_id, -32602, "Invalid params")
        tool_name = params.get("name")
        arguments = params.get("arguments") or {}
        if not isinstance(arguments, dict):
            return _jsonrpc_error(req_id, -32602, "Tool arguments must be an object")
        if tool_name == "review_changes":
            result = handle_review_changes(arguments, runner=runner)
            return {"jsonrpc": "2.0", "id": req_id, "result": result}
        if tool_name == "ask_reviewers":
            result = handle_ask_reviewers(arguments, runner=runner)
            return {"jsonrpc": "2.0", "id": req_id, "result": result}
        return _jsonrpc_error(req_id, -32602, f"Unknown tool: {tool_name}")

    return _jsonrpc_error(req_id, -32601, f"Method not found: {method}")


def serve(
    stdin_stream: BinaryIO | None = None,
    stdout_stream: BinaryIO | None = None,
    runner: RunnerFn = default_runner,
) -> None:
    in_stream = stdin_stream if stdin_stream is not None else sys.stdin.buffer
    out_stream = stdout_stream if stdout_stream is not None else sys.stdout.buffer

    while True:
        raw_line = in_stream.readline()
        if not raw_line:
            break
        line = raw_line.decode("utf-8", errors="replace").strip()
        if not line:
            continue
        try:
            msg = json.loads(line)
        except json.JSONDecodeError as exc:
            response = _jsonrpc_error(None, -32700, f"Parse error: {exc}")
        else:
            try:
                response = handle_jsonrpc_message(msg, runner=runner)
            except Exception as exc:  # boundary guard so MCP loop reports error cleanly
                log_stderr(f"未捕获异常: {exc}")
                req_id = msg.get("id") if isinstance(msg, dict) else None
                response = _jsonrpc_error(req_id, -32603, f"Internal error: {exc}") if req_id is not None else None

        if response is not None:
            payload = (json.dumps(response, ensure_ascii=False) + "\n").encode("utf-8")
            out_stream.write(payload)
            out_stream.flush()


if __name__ == "__main__":
    serve()
