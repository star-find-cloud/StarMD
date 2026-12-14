#!/usr/bin/env python3
"""Tests for tools/agent_supervisor_mcp.py."""

from __future__ import annotations

import io
import json
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

TOOLS_DIR = Path(__file__).resolve().parent
if str(TOOLS_DIR) not in sys.path:
    sys.path.insert(0, str(TOOLS_DIR))

import agent_supervisor_mcp as mcp


def _run_git(cwd: Path, *args: str) -> None:
    proc = subprocess.run(
        ["git", "-C", str(cwd), *args],
        capture_output=True,
        text=True,
        encoding="utf-8",
        errors="replace",
        check=False,
    )
    if proc.returncode != 0:
        raise AssertionError(f"git {' '.join(args)} failed: {proc.stderr}")


def _make_temp_git_repo(root: Path) -> Path:
    _run_git(root, "init")
    _run_git(root, "config", "user.email", "test@starmd.local")
    _run_git(root, "config", "user.name", "StarMD Test")
    (root / "tracked_a.txt").write_text("alpha\n", encoding="utf-8")
    (root / "tracked_b.txt").write_text("beta\n", encoding="utf-8")
    _run_git(root, "add", "tracked_a.txt", "tracked_b.txt")
    _run_git(root, "commit", "-m", "init")

    # Staged, unstaged, and untracked changes.
    (root / "tracked_a.txt").write_text("alpha staged\n", encoding="utf-8")
    _run_git(root, "add", "tracked_a.txt")
    (root / "tracked_b.txt").write_text("beta unstaged\n", encoding="utf-8")
    (root / "untracked_c.txt").write_text("gamma untracked\n", encoding="utf-8")
    return root


def _serve_messages(messages: list[dict], runner) -> list[dict]:
    stdin_bytes = ("\n".join(json.dumps(m) for m in messages) + "\n").encode("utf-8")
    in_buf = io.BytesIO(stdin_bytes)
    out_buf = io.BytesIO()
    mcp.serve(stdin_stream=in_buf, stdout_stream=out_buf, runner=runner)
    lines = [line for line in out_buf.getvalue().decode("utf-8").splitlines() if line.strip()]
    return [json.loads(line) for line in lines]


class AgentSupervisorMcpTests(unittest.TestCase):
    def test_stdio_handshake_and_tools_list_subprocess(self) -> None:
        script_path = TOOLS_DIR / "agent_supervisor_mcp.py"
        requests = [
            {
                "jsonrpc": "2.0",
                "id": 1,
                "method": "initialize",
                "params": {"protocolVersion": "2025-03-26", "capabilities": {}, "clientInfo": {"name": "test"}},
            },
            {"jsonrpc": "2.0", "method": "notifications/initialized"},
            {"jsonrpc": "2.0", "id": 2, "method": "ping"},
            {"jsonrpc": "2.0", "id": 3, "method": "tools/list"},
            {"jsonrpc": "2.0", "id": 4, "method": "nonexistent/method"},
        ]
        stdin_payload = "\n".join(json.dumps(r) for r in requests) + "\n"
        proc = subprocess.run(
            [sys.executable, str(script_path)],
            input=stdin_payload,
            capture_output=True,
            text=True,
            encoding="utf-8",
            errors="replace",
            timeout=15,
            check=False,
        )
        self.assertEqual(proc.returncode, 0, msg=proc.stderr)
        lines = [line for line in proc.stdout.splitlines() if line.strip()]
        self.assertEqual(len(lines), 4)
        responses = [json.loads(line) for line in lines]

        init_resp, ping_resp, list_resp, unknown_resp = responses
        self.assertEqual(init_resp["id"], 1)
        self.assertEqual(init_resp["result"]["protocolVersion"], "2025-03-26")
        self.assertIn("tools", init_resp["result"]["capabilities"])

        self.assertEqual(ping_resp, {"jsonrpc": "2.0", "id": 2, "result": {}})

        self.assertEqual(list_resp["id"], 3)
        tools = {t["name"]: t for t in list_resp["result"]["tools"]}
        self.assertEqual(set(tools.keys()), {"review_changes", "ask_reviewers"})
        self.assertEqual(tools["review_changes"]["inputSchema"]["required"], ["summary"])
        self.assertEqual(tools["ask_reviewers"]["inputSchema"]["required"], ["question"])

        self.assertEqual(unknown_resp["id"], 4)
        self.assertEqual(unknown_resp["error"]["code"], -32601)

    def test_review_changes_consensus_pass_reject_and_paths_filter(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            repo = _make_temp_git_repo(Path(tmp))
            calls: list[tuple[str, str, str]] = []

            def pass_runner(reviewer: str, prompt: str, cwd: Path, model: str) -> mcp.ReviewerResult:
                calls.append((reviewer, prompt, model))
                return mcp.ReviewerResult(reviewer, True, "VERDICT: PASS\n阻塞项:\n- 无\n建议项:\n- 无", "", 0)

            resps = _serve_messages(
                [
                    {
                        "jsonrpc": "2.0",
                        "id": 10,
                        "method": "tools/call",
                        "params": {
                            "name": "review_changes",
                            "arguments": {"summary": "测试改动", "cwd": str(repo)},
                        },
                    }
                ],
                runner=pass_runner,
            )
            self.assertEqual(len(calls), 2)
            result = resps[0]["result"]
            self.assertFalse(result["isError"])
            text = result["content"][0]["text"]
            self.assertTrue(text.startswith("VERDICT: PASS"))
            self.assertIn("是否执行交叉复核: 否", text)
            # Both blind prompts receive staged, unstaged, untracked, and repo rules fallback.
            for _, prompt, model in calls:
                self.assertEqual(model, "deepseek/deepseek-flash")
                self.assertIn("alpha staged", prompt)
                self.assertIn("beta unstaged", prompt)
                self.assertIn("gamma untracked", prompt)
                self.assertIn("agents_codex.md", prompt)

            # Test paths filter only captures tracked_a.txt.
            calls.clear()
            _serve_messages(
                [
                    {
                        "jsonrpc": "2.0",
                        "id": 11,
                        "method": "tools/call",
                        "params": {
                            "name": "review_changes",
                            "arguments": {"summary": "仅看 A", "cwd": str(repo), "paths": ["tracked_a.txt"]},
                        },
                    }
                ],
                runner=pass_runner,
            )
            self.assertIn("alpha staged", calls[0][1])
            self.assertNotIn("beta unstaged", calls[0][1])
            self.assertNotIn("gamma untracked", calls[0][1])

            # Test consensus REJECT skips cross-check too.
            calls.clear()

            def reject_runner(reviewer: str, prompt: str, cwd: Path, model: str) -> mcp.ReviewerResult:
                calls.append((reviewer, prompt, model))
                return mcp.ReviewerResult(reviewer, True, "VERDICT: REJECT\n阻塞项:\n- 发现真实故障\n建议项:\n- 无", "", 0)

            resps = _serve_messages(
                [
                    {
                        "jsonrpc": "2.0",
                        "id": 12,
                        "method": "tools/call",
                        "params": {
                            "name": "review_changes",
                            "arguments": {"summary": "测试拒绝", "cwd": str(repo)},
                        },
                    }
                ],
                runner=reject_runner,
            )
            self.assertEqual(len(calls), 2)
            self.assertFalse(resps[0]["result"]["isError"])
            self.assertTrue(resps[0]["result"]["content"][0]["text"].startswith("VERDICT: REJECT"))

    def test_review_changes_disagreement_cross_check(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            repo = _make_temp_git_repo(Path(tmp))
            seen_prompts: list[tuple[str, str]] = []

            def converge_pass_runner(reviewer: str, prompt: str, cwd: Path, model: str) -> mcp.ReviewerResult:
                seen_prompts.append((reviewer, prompt))
                if "交叉复核阶段" not in prompt:
                    if reviewer == "agy":
                        return mcp.ReviewerResult("agy", True, "VERDICT: PASS\n阻塞项:\n- 无\n建议项:\n- 无", "", 0)
                    return mcp.ReviewerResult("deepseek", True, "VERDICT: REJECT\n阻塞项:\n- 怀疑空值问题\n建议项:\n- 无", "", 0)
                return mcp.ReviewerResult(reviewer, True, "VERDICT: PASS\n复核回应:\n- 已确认非阻塞\n阻塞项:\n- 无\n建议项:\n- 无", "", 0)

            res = mcp.handle_review_changes(
                {"summary": "交叉复核转 PASS", "cwd": str(repo)},
                runner=converge_pass_runner,
            )
            self.assertFalse(res["isError"])
            text = res["content"][0]["text"]
            self.assertTrue(text.startswith("VERDICT: PASS"))
            self.assertIn("是否执行交叉复核: 是", text)
            self.assertEqual(len(seen_prompts), 4)
            # Round 2 prompts include each other's round 1 text.
            r2_agy_prompt = [p for r, p in seen_prompts[2:] if r == "agy"][0]
            self.assertIn("怀疑空值问题", r2_agy_prompt)

            # One final PASS is enough. Keep the dissenting review visible.
            def split_runner(reviewer: str, prompt: str, cwd: Path, model: str) -> mcp.ReviewerResult:
                if reviewer == "agy":
                    return mcp.ReviewerResult("agy", True, "VERDICT: PASS\n阻塞项:\n- 无", "", 0)
                return mcp.ReviewerResult("deepseek", True, "VERDICT: REJECT\n阻塞项:\n- 仍阻塞", "", 0)

            res_split = mcp.handle_review_changes(
                {"summary": "分歧仍存在", "cwd": str(repo), "cross_check": True},
                runner=split_runner,
            )
            self.assertFalse(res_split["isError"])
            split_text = res_split["content"][0]["text"]
            self.assertTrue(split_text.startswith("VERDICT: PASS"))
            self.assertIn("仍阻塞", split_text)
            self.assertIn("是否执行交叉复核: 是", split_text)

            # With cross-check off, a DeepSeek-only PASS also suffices.
            calls_no_cc: list[str] = []

            def no_cc_runner(reviewer: str, prompt: str, cwd: Path, model: str) -> mcp.ReviewerResult:
                calls_no_cc.append(reviewer)
                verdict = "PASS" if reviewer == "deepseek" else "REJECT"
                return mcp.ReviewerResult(reviewer, True, f"VERDICT: {verdict}", "", 0)

            res_no_cc = mcp.handle_review_changes(
                {"summary": "关闭交叉复核", "cwd": str(repo), "cross_check": False},
                runner=no_cc_runner,
            )
            self.assertEqual(len(calls_no_cc), 2)
            self.assertTrue(res_no_cc["content"][0]["text"].startswith("VERDICT: PASS"))
            self.assertIn("是否执行交叉复核: 否", res_no_cc["content"][0]["text"])

            # A withdrawn first-round PASS does not override two final rejections.
            def converge_reject_runner(reviewer: str, prompt: str, cwd: Path, model: str) -> mcp.ReviewerResult:
                if "交叉复核阶段" in prompt:
                    return mcp.ReviewerResult(reviewer, True, "VERDICT: REJECT", "", 0)
                return split_runner(reviewer, prompt, cwd, model)

            rejected = mcp.handle_review_changes(
                {"summary": "复核后一致拒绝", "cwd": str(repo)}, runner=converge_reject_runner
            )
            self.assertTrue(rejected["content"][0]["text"].startswith("VERDICT: REJECT"))

    def test_review_changes_cli_failure_and_missing_verdict_return_error(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            repo = _make_temp_git_repo(Path(tmp))

            def failing_runner(reviewer: str, prompt: str, cwd: Path, model: str) -> mcp.ReviewerResult:
                if reviewer == "agy":
                    return mcp.ReviewerResult("agy", True, "VERDICT: PASS\n阻塞项:\n- 无", "", 0)
                return mcp.ReviewerResult("deepseek", False, "", "model auth failed", 1, "opencode 返回非零退出码 1")

            err_res = mcp.handle_review_changes({"summary": "失败测试", "cwd": str(repo)}, runner=failing_runner)
            self.assertTrue(err_res["isError"])
            err_text = err_res["content"][0]["text"]
            self.assertTrue(err_text.startswith("VERDICT: ERROR"))
            self.assertIn("model auth failed", err_text)

            def missing_verdict_runner(reviewer: str, prompt: str, cwd: Path, model: str) -> mcp.ReviewerResult:
                return mcp.ReviewerResult(reviewer, True, "看起来不错，但我忘了按格式写裁决。", "", 0)

            proto_res = mcp.handle_review_changes(
                {"summary": "缺少裁决测试", "cwd": str(repo)},
                runner=missing_verdict_runner,
            )
            self.assertTrue(proto_res["isError"])
            self.assertTrue(proto_res["content"][0]["text"].startswith("VERDICT: ERROR"))

            # Quoted VERDICT inside body must not be misparsed as an opening verdict.
            self.assertIsNone(
                mcp.parse_verdict("一\n二\n三\n引用示例：\nVERDICT: PASS\n")
            )
            self.assertEqual(
                mcp.parse_verdict("\n> **VERDICT: REJECT**\n阻塞项:\n- x"),
                "REJECT",
            )

    def test_ask_reviewers_rounds_cap_and_context_files(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            ctx = root / "sample.md"
            ctx.write_text("CONTEXT_MARKER_123", encoding="utf-8")

            calls: list[tuple[str, str]] = []

            def ask_runner(reviewer: str, prompt: str, cwd: Path, model: str) -> mcp.ReviewerResult:
                calls.append((reviewer, prompt))
                if "交叉互评" in prompt:
                    return mcp.ReviewerResult(reviewer, True, f"{reviewer} 核心结论:\n- 保持克制\n共识点:\n- 不加冗余检查\n分歧点:\n- 无", "", 0)
                return mcp.ReviewerResult(reviewer, True, f"{reviewer} 独立意见：不要过度防御。", "", 0)

            res0 = mcp.handle_ask_reviewers(
                {
                    "question": "是否需要额外路径白名单？",
                    "context_files": ["sample.md"],
                    "cwd": str(root),
                    "debate_rounds": 0,
                },
                runner=ask_runner,
            )
            self.assertFalse(res0["isError"])
            self.assertEqual(len(calls), 2)
            self.assertIn("CONTEXT_MARKER_123", calls[0][1])

            calls.clear()
            res_capped = mcp.handle_ask_reviewers(
                {
                    "question": "需要互评",
                    "cwd": str(root),
                    "debate_rounds": 5,
                },
                runner=ask_runner,
            )
            self.assertFalse(res_capped["isError"])
            # Initial round (2) + max 2 debate rounds (4) = 6 calls.
            self.assertEqual(len(calls), 6)
            self.assertIn("debate_rounds=2", res_capped["content"][0]["text"])
            self.assertIn("共识与分歧汇总", res_capped["content"][0]["text"])

            missing_file_res = mcp.handle_ask_reviewers(
                {"question": "读不存在文件", "context_files": ["missing.md"], "cwd": str(root)},
                runner=ask_runner,
            )
            self.assertTrue(missing_file_res["isError"])
            self.assertIn("VERDICT: ERROR", missing_file_res["content"][0]["text"])

    def test_cli_resolution_model_override_and_long_prompt_transport(self) -> None:
        with mock.patch.dict(os.environ, {"SUPERVISOR_DEEPSEEK_MODEL": "deepseek/deepseek-reasoner"}, clear=False):
            self.assertEqual(mcp.resolve_deepseek_model(None), "deepseek/deepseek-reasoner")
            self.assertEqual(mcp.resolve_deepseek_model(""), "deepseek/deepseek-reasoner")
            self.assertEqual(mcp.resolve_deepseek_model("deepseek/deepseek-chat"), "deepseek/deepseek-chat")

        with mock.patch.dict(os.environ, {"SUPERVISOR_DEEPSEEK_MODEL": ""}, clear=False):
            self.assertEqual(mcp.resolve_deepseek_model(None), "deepseek/deepseek-flash")

        with mock.patch("agent_supervisor_mcp.shutil.which", side_effect=[None, None, r"C:\npm\opencode.cmd"]):
            self.assertEqual(mcp.resolve_agy_bin(), str(mcp.DEFAULT_AGY_FALLBACK))
            self.assertEqual(mcp.resolve_opencode_bin(), r"C:\npm\opencode.cmd")

        # Verify opencode sends prompt via stdin (never on cmdline) with --standalone --agent plan --format json.
        long_prompt = "x" * 10000
        ndjson_out = "\n".join([
            json.dumps({"type": "step_start", "part": {"type": "step-start"}}),
            json.dumps({"type": "text", "part": {"type": "text", "text": "VERDICT: PASS\n阻塞项:\n- 无"}}),
            json.dumps({"type": "step_finish", "part": {"type": "step-finish"}}),
        ])
        with (
            mock.patch("agent_supervisor_mcp.resolve_opencode_bin", return_value=r"C:\npm\opencode.exe"),
            mock.patch("agent_supervisor_mcp._run_subprocess") as mock_sub,
        ):
            mock_sub.return_value = subprocess.CompletedProcess([], 0, ndjson_out, "")
            res = mcp.run_opencode(long_prompt, Path("."), "deepseek/deepseek-flash")
            self.assertTrue(res.ok)
            self.assertEqual(res.output, "VERDICT: PASS\n阻塞项:\n- 无")
            cmd = mock_sub.call_args.args[0]
            self.assertEqual(
                cmd,
                [
                    r"C:\npm\opencode.exe",
                    "run",
                    "--standalone",
                    "-m",
                    "deepseek/deepseek-flash",
                    "--agent",
                    "plan",
                    "--archived",
                    "--format",
                    "json",
                ],
            )
            self.assertEqual(mock_sub.call_args.kwargs["input_text"], long_prompt)

        # Verify agy uses temp file for >6000-char prompt and deletes it afterwards.
        created_tmp_paths: list[Path] = []

        def fake_agy_sub(cmd: list[str], **kwargs) -> subprocess.CompletedProcess[str]:
            prompt_arg = cmd[-1]
            # Extract temp file path from instruction and verify it exists during execution.
            for token in prompt_arg.split():
                if "starmd_agy_prompt_" in token:
                    p = Path(token)
                    self.assertTrue(p.is_file())
                    self.assertEqual(p.read_text(encoding="utf-8"), long_prompt)
                    created_tmp_paths.append(p)
            return subprocess.CompletedProcess(cmd, 0, "VERDICT: PASS", "")

        with (
            mock.patch("agent_supervisor_mcp.resolve_agy_bin", return_value=r"C:\bin\agy.exe"),
            mock.patch("agent_supervisor_mcp._run_subprocess", side_effect=fake_agy_sub),
        ):
            res_agy = mcp.run_agy(long_prompt, Path("."))
            self.assertTrue(res_agy.ok)
            self.assertEqual(len(created_tmp_paths), 1)
            self.assertFalse(created_tmp_paths[0].exists())


if __name__ == "__main__":
    unittest.main()
