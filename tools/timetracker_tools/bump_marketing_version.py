#!/usr/bin/env python3
"""手动递增 pbxproj 中全部 target 的版本信息。

MARKETING_VERSION 的 patch 加一,CURRENT_PROJECT_VERSION 加一。
发布前运行 `make bump-version`。
"""

from __future__ import annotations

from pathlib import Path

from timetracker_tools.cli_utils import (
    BUILD_VALUE_RE,
    MARKETING_VALUE_RE,
    PROJECT,
    next_version,
    set_project_version_bytes,
)


def main() -> int:
    project_file = Path(PROJECT) / "project.pbxproj"
    data = project_file.read_bytes()

    marketing_match = MARKETING_VALUE_RE.search(data)
    build_match = BUILD_VALUE_RE.search(data)
    if marketing_match is None or build_match is None:
        raise SystemExit(
            f"Unable to read MARKETING_VERSION or CURRENT_PROJECT_VERSION from {project_file}"
        )

    current_version = marketing_match.group(1).decode()
    current_build = build_match.group(1).decode()

    next_version_str, next_build = next_version(current_version, current_build)

    new_data = set_project_version_bytes(data, next_version_str, next_build)
    project_file.write_bytes(new_data)

    print(f"Bumped version: {current_version} ({current_build}) -> {next_version_str} ({next_build})")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())