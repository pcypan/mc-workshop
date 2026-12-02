"""Pure-function unit tests for the mcworkshop harness (no real machine needed)."""
from __future__ import annotations

import json
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from cli_anything.mcworkshop.core import ui as ui_backend  # noqa: E402
from cli_anything.mcworkshop.core.baseline import (  # noqa: E402
    compare_baseline,
    save_baseline,
)
from cli_anything.mcworkshop.core.diagnostics import (  # noqa: E402
    classify_launch,
    classify_overall,
)
from cli_anything.mcworkshop.core.localize import (  # noqa: E402
    _parse_value,
    parse_localize_stdout,
)
from cli_anything.mcworkshop.core.runtime import _line_after  # noqa: E402


class DiagnosticsTests(unittest.TestCase):
    def test_classify_launch_not_provided(self):
        result = classify_launch(None)
        self.assertEqual(result["category"], "not_provided")
        self.assertIn("未提供", result["label"])

    def test_classify_launch_auth_401(self):
        result = classify_launch(
            {"success": False, "auth_401": True, "stdout_tail": ["InvalidCredentialsException: Status: 401"]}
        )
        self.assertEqual(result["category"], "auth_401")

    def test_classify_launch_ok(self):
        result = classify_launch({"success": True, "exit_code": 0})
        self.assertEqual(result["category"], "ok")

    def test_classify_overall_capture_only_not_failed(self):
        """Regression: report used to say '未通过' when no launch result was fed."""
        overall = classify_overall(
            launch=None,
            capture={"success": True},
            probe={"success": True},
        )
        self.assertEqual(overall["category"], "ok")
        self.assertTrue(all(check["passed"] for check in overall["checks"]))

    def test_classify_overall_failed_stage(self):
        overall = classify_overall(
            launch={"success": True},
            capture={"success": True},
            probe=None,
            stages=[{"name": "baseline", "success": False, "optional": False}],
        )
        self.assertEqual(overall["category"], "failed")
        self.assertIn("baseline", overall["label"])

    def test_classify_overall_optional_failure_ignored(self):
        overall = classify_overall(
            launch={"success": True},
            capture=None,
            probe=None,
            stages=[{"name": "ui_click", "success": False, "optional": True, "provided": False}],
        )
        self.assertEqual(overall["category"], "ok")


class RuntimeHelperTests(unittest.TestCase):
    def test_line_after_uses_last_match(self):
        lines = ["找到窗口: old", "其它", "找到窗口: new"]
        self.assertEqual(_line_after(lines, "找到窗口:"), "new")


class BaselineTests(unittest.TestCase):
    def test_save_and_compare_identical(self):
        from PIL import Image

        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            image = root / "shot.png"
            Image.new("RGB", (40, 30), (12, 34, 56)).save(image)
            import cli_anything.mcworkshop.core.baseline as baseline_module

            original_dir = baseline_module.BASELINE_DIR
            baseline_module.BASELINE_DIR = root / "baselines"
            try:
                saved = save_baseline(name="unit", source=image)
                self.assertTrue(saved["success"])
                result = compare_baseline(name="unit", source=image, threshold=0.02)
                self.assertTrue(result["passed"])
                self.assertEqual(result["diff_ratio"], 0.0)
                self.assertTrue(result["size_match"])
            finally:
                baseline_module.BASELINE_DIR = original_dir


class UITests(unittest.TestCase):
    def test_macrocli_path_prefers_bundled_venv(self):
        path = ui_backend.macrocli_path()
        self.assertTrue(path)
        self.assertIn(".venv-macrocli", path)

    def test_run_yaml_rejects_missing_file(self):
        result = ui_backend.run_yaml(macro_file="C:/definitely/not/here.yaml")
        self.assertFalse(result["success"])
        self.assertIn("不存在", result["error"])

    def test_parse_macrocli_output(self):
        parsed = ui_backend._parse_macrocli_output('noise {"success": true, "steps": 2}')
        self.assertTrue(parsed["success"])
        self.assertEqual(parsed["steps"], 2)


class LocalizeParsingTests(unittest.TestCase):
    def test_parse_value_types(self):
        self.assertEqual(_parse_value("244"), 244)
        self.assertEqual(_parse_value("0.5"), 0.5)
        self.assertTrue(_parse_value("true"))
        self.assertFalse(_parse_value("false"))
        self.assertEqual(_parse_value("终焉决斗"), "终焉决斗")

    def test_parse_localize_stdout_full(self):
        sample = "\n".join([
            "PHASE unpack 0.02 识别整合包",
            "RESULT pack=终焉决斗 mc=1.20.1 declaredMods=244",
            "PHASE fetch 1.000 补下完成",
            "RESULT appliedKeys=1234 ok=true",
            "WARN 直链解析失败 CF #915201/7125700",
            "ERROR 汉化失败: boom",
        ])
        parsed = parse_localize_stdout(sample)
        self.assertEqual(len(parsed["phases"]), 2)
        self.assertEqual(parsed["result"]["pack"], "终焉决斗")
        self.assertEqual(parsed["result"]["declaredMods"], 244)
        self.assertTrue(parsed["result"]["ok"])
        self.assertEqual(len(parsed["warnings"]), 1)
        self.assertEqual(parsed["errors"], ["汉化失败: boom"])
        self.assertEqual([p["name"] for p in parsed["phase_summary"]], ["unpack", "fetch"])

    def test_parse_localize_stdout_latest_phase_wins(self):
        sample = "PHASE fetch 0.5 下载中\nPHASE fetch 1.0 完成"
        parsed = parse_localize_stdout(sample)
        self.assertEqual(len(parsed["phases"]), 2)
        self.assertEqual(len(parsed["phase_summary"]), 1)
        self.assertEqual(parsed["phase_summary"][0]["ratio"], 1.0)
        self.assertEqual(parsed["phase_summary"][0]["detail"], "完成")

    def test_classify_overall_includes_localize(self):
        overall = classify_overall(
            launch=None,
            capture={"success": True},
            probe=None,
            localize={"success": False, "pack": "终焉决斗"},
        )
        names = [c["name"] for c in overall["checks"]]
        self.assertIn("整合包汉化", names)
        self.assertEqual(overall["category"], "failed")


class TourParsingTests(unittest.TestCase):
    def test_parse_tour_stdout_full(self):
        from cli_anything.mcworkshop.core.tour import parse_tour_stdout

        sample = "\n".join([
            "WINDOW 0,0,1280,800",
            "DPI_SCALE 1.250",
            "SCREEN_VISIBLE true",
            "TAB 0 22 工作台 ok C:/shot0.png stddev=12.1 diff=0.00",
            "TAB 1 9 游戏中心 stuck C:/shot1.png stddev=11.0 diff=0.10",
            "RESULT total=23 passed=22 failed=1 blank=0 stuck=1",
        ])
        parsed = parse_tour_stdout(sample)
        self.assertTrue(parsed["screen_visible"])
        self.assertEqual(parsed["dpi_scale"], 1.25)
        self.assertEqual(parsed["window_rect"], "0,0,1280,800")
        self.assertEqual(len(parsed["tabs"]), 2)
        self.assertEqual(parsed["tabs"][1]["label"], "游戏中心")
        self.assertEqual(parsed["tabs"][1]["status"], "stuck")
        self.assertEqual(parsed["summary"]["failed"], 1)

    def test_parse_tour_stdout_screen_hidden(self):
        from cli_anything.mcworkshop.core.tour import parse_tour_stdout

        parsed = parse_tour_stdout("SCREEN_VISIBLE false\nERROR 屏幕不可见（锁屏），UI 点击不可用")
        self.assertFalse(parsed["screen_visible"])
        self.assertEqual(len(parsed["errors"]), 1)


class ProbeInstallTests(unittest.TestCase):
    def test_probe_install_command_and_success(self):
        from unittest.mock import patch
        import subprocess

        from cli_anything.mcworkshop.core import probes

        class FakeCompleted:
            returncode = 0
            stdout = "\n".join([
                "PHASE unpack 1 解包就绪",
                "PHASE fetch 1 补下完成",
                "RESULT ok=true resolvedLinks=243 unresolvedLinks=1 downloadTasks=243 failed=0",
            ])
            stderr = ""

        with patch.object(probes, "_run", return_value=(FakeCompleted(), 3.5)):
            result = probes.probe_install(
                pack=Path(__file__).resolve(),
                data_dir="D:/data",
                dry_run=True,
                no_deps=True,
            )
        self.assertTrue(result["success"])
        self.assertEqual(result["result"]["resolvedLinks"], 243)
        self.assertEqual(result["result"]["unresolvedLinks"], 1)
        self.assertIn("--dry-run", result["command"])
        self.assertIn("--no-deps", result["command"])

    def test_probe_install_failed_exit(self):
        from unittest.mock import patch

        from cli_anything.mcworkshop.core import probes

        class FakeCompleted:
            returncode = 3
            stdout = "RESULT ok=false failed=2 unresolved=1\nERROR 补下失败"
            stderr = ""

        with patch.object(probes, "_run", return_value=(FakeCompleted(), 1.0)):
            result = probes.probe_install(pack=Path(__file__).resolve())
        self.assertFalse(result["success"])
        self.assertEqual(result["exit_code"], 3)
        self.assertIn("补下失败", result["diagnosis"])


if __name__ == "__main__":
    unittest.main(verbosity=2)
