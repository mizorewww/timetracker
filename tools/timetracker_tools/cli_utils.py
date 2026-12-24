"""共享 CLI 辅助:子进程包装、git 调用、pbxproj 版本读写。"""

from __future__ import annotations

import re
import subprocess
from pathlib import Path
from typing import Sequence

PROJECT = str(Path(__file__).resolve().parents[2] / "timetracker.xcodeproj")
SCHEME = "timetracker"
PRODUCT_NAME = "timetracker"

# pbxproj 中版本字段的正则:
# MARKETING_VERSION 形如 1.2 或 1.2.3,CURRENT_PROJECT_VERSION 为纯整数。
MARKETING_VALUE_RE = re.compile(rb"MARKETING_VERSION = ([0-9]+(?:\.[0-9]+){1,2});")
BUILD_VALUE_RE = re.compile(rb"CURRENT_PROJECT_VERSION = ([0-9]+);")


def run(
    cmd: Sequence[str | Path],
    *,
    check: bool = True,
    capture_output: bool = False,
) -> subprocess.CompletedProcess[str]:
    """运行子进程。默认不捕获输出,以保留 xcodebuild/git 的实时日志。"""
    return subprocess.run([str(c) for c in cmd], check=check, capture_output=capture_output, text=True)


def git_text(repo: str | Path, *args: str) -> str:
    """运行 git 并返回去除首尾空白后的 stdout;失败时返回空字符串(不抛错)。"""
    result = run(["git", "-C", str(repo), *args], check=False, capture_output=True)
    return result.stdout.strip() if result.returncode == 0 else ""


def set_project_version_bytes(project_bytes: bytes, marketing_version: str, build_version: str) -> bytes:
    """在 pbxproj 字节中全局替换版本字段,返回新字节。"""
    new = MARKETING_VALUE_RE.sub(f"MARKETING_VERSION = {marketing_version};".encode(), project_bytes)
    new = BUILD_VALUE_RE.sub(f"CURRENT_PROJECT_VERSION = {build_version};".encode(), new)
    return new


def next_version(marketing: str, build: str) -> tuple[str, str]:
    """计算下一版本:marketing patch +1(缺省为 0),build +1(发布前手动 bump 用)。"""
    major, minor, patch = (marketing.split(".") + ["0", "0"])[:3]
    next_marketing = f"{major}.{minor}.{int(patch) + 1}"
    next_build = str(int(build) + 1)
    return next_marketing, next_build
