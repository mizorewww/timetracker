#!/usr/bin/env python3
"""构建含 Watch 伴侣的 iOS/iPadOS app 与 Mac app,安装到物理 iOS 设备并将 Mac app 复制到 /Applications。

iOS 构建会嵌入 Watch App(两端 bundle ID 与伴侣关系由 Xcode 在构建时校验),安装前确认它已嵌入且签名有效。
Mac app(Mac Catalyst)经临时目录替换 /Applications 下的同名 app。

设备排除:仓库根 `.device-install-exclusions`(每行一个设备 identifier 或名称,`#` 开头为注释,
不入库)与环境变量 `DEVICE_EXCLUDE`(逗号分隔)中的设备会被跳过,永不安装。
"""

from __future__ import annotations

import json
import os
import shutil
import sys
import tempfile
from pathlib import Path

from timetracker_tools.cli_utils import PRODUCT_NAME, PROJECT, SCHEME, run

DEVICE_EXCLUSION_FILE = ".device-install-exclusions"
BUNDLE_ID = "me.mezorewww.timetracker"
APPLICATIONS = Path("/Applications")


def device_exclusions(root: Path) -> set[str]:
    """永不安装的设备集合:环境变量 `DEVICE_EXCLUDE`(逗号分隔)叠加仓库根
    `.device-install-exclusions` 文件(每行一个 identifier 或设备名,`#` 注释)。
    匹配对大小写不敏感。"""
    raw: list[str] = os.environ.get("DEVICE_EXCLUDE", "").split(",")
    file_path = root / DEVICE_EXCLUSION_FILE
    if file_path.is_file():
        raw.extend(file_path.read_text(encoding="utf-8").splitlines())
    exclusions: set[str] = set()
    for entry in raw:
        entry = entry.strip()
        if entry and not entry.startswith("#"):
            exclusions.add(entry.casefold())
    return exclusions


def require_app_bundle(path: Path, label: str) -> None:
    if not path.is_dir():
        raise SystemExit(f"Expected {label} app bundle was not found: {path}")


def available_ios_devices_json(json_path: Path) -> None:
    flt = (
        "(State BEGINSWITH 'available' OR State BEGINSWITH 'connected') "
        "AND hardwareProperties.platform == 'iOS' "
        "AND hardwareProperties.reality == 'physical' "
        "AND deviceProperties.developerModeStatus == 'enabled'"
    )
    run(
        ["xcrun", "devicectl", "list", "devices", "--filter", flt,
         "--timeout", "30", "--json-output", str(json_path)],
        check=True,
    )


def device_entries_from_json(json_path: Path) -> list[tuple[str, str]]:
    with json_path.open("rb") as handle:
        payload = json.load(handle)
    entries: list[tuple[str, str]] = []
    for device in payload.get("result", {}).get("devices", []):
        identifier = device.get("identifier")
        name = device.get("deviceProperties", {}).get("name", "Unknown Device")
        if identifier:
            entries.append((identifier, name))
    return entries


def install_app_on_device(
    device_id: str, device_name: str, app_path: Path, platform_label: str,
    launch_after_install: bool, failures: list[str],
) -> None:
    print(f"==> Installing {platform_label} app on {device_name} ({device_id})")
    result = run(
        ["xcrun", "devicectl", "device", "install", "app", "--device", device_id, str(app_path)],
        check=False,
    )
    if result.returncode == 0:
        if launch_after_install:
            print(f"==> Launching on {device_name}")
            launch = run(
                ["xcrun", "devicectl", "device", "process", "launch", "--device", device_id, BUNDLE_ID],
                check=False,
            )
            if launch.returncode != 0:
                failures.append(f"{device_name} launch")
    else:
        failures.append(f"{device_name} install")


def install_on_available_ios_devices(
    ios_app: Path, launch_after_install: bool, failures: list[str],
    exclusions: set[str],
) -> None:
    print("==> Looking for available or connected physical iOS/iPadOS development devices")
    with tempfile.NamedTemporaryFile(prefix="timetracker-devices.", suffix=".json", delete=False) as tmp:
        json_path = Path(tmp.name)
    try:
        available_ios_devices_json(json_path)
        entries = device_entries_from_json(json_path)
    finally:
        try:
            json_path.unlink()
        except OSError:
            pass

    if not entries:
        print("No available physical iOS/iPadOS development devices found. Skipping device install.")
        return

    for device_id, device_name in entries:
        if device_id.casefold() in exclusions or device_name.casefold() in exclusions:
            print(f"==> Skipping excluded device: {device_name} ({device_id})")
            continue
        install_app_on_device(
            device_id, device_name, ios_app, "iOS/iPadOS", launch_after_install, failures
        )


def report_device_failures(failures: list[str], allow_failures: bool) -> None:
    if not failures:
        return
    print("Some device operations failed:", file=sys.stderr)
    for entry in failures:
        print(f"  - {entry}", file=sys.stderr)
    if not allow_failures:
        raise SystemExit(1)


def copy_mac_app_to_applications(mac_app: Path) -> Path:
    require_app_bundle(mac_app, "macOS")
    mac_dest = APPLICATIONS / f"{PRODUCT_NAME}.app"

    temp_dest = APPLICATIONS / f".{PRODUCT_NAME}.app.installing.{os.getpid()}"
    print(f"==> Copying macOS app to {mac_dest}")
    if temp_dest.exists():
        shutil.rmtree(temp_dest)
    run(["ditto", str(mac_app), str(temp_dest)], check=True)
    if mac_dest.exists():
        shutil.rmtree(mac_dest)
    run(["mv", str(temp_dest), str(mac_dest)], check=True)
    run(["codesign", "--verify", "--deep", "--strict", "--verbose=2", str(mac_dest)], check=True)
    return mac_dest


def main() -> int:
    root = Path(__file__).resolve().parents[2]
    # Release by default: this target installs onto the user's real devices and
    # /Applications. A Debug binary there defines DEBUG, which unlocks the demo
    # data and cloud smoke-test entry points against the production CloudKit
    # store. Pass CONFIGURATION=Debug explicitly to opt back in.
    configuration = os.environ.get("CONFIGURATION", "Release")
    team_id = os.environ.get("DEVELOPMENT_TEAM", "LT98S43NKA")
    launch_after_install = os.environ.get("LAUNCH_AFTER_INSTALL", "0") == "1"
    allow_device_failures = os.environ.get("ALLOW_DEVICE_FAILURES", "0") == "1"

    build_root = root / "build" / "Install"
    derived_data = build_root / "DerivedData"
    ios_products = derived_data / "Build" / "Products" / f"{configuration}-iphoneos"
    mac_products = derived_data / "Build" / "Products" / f"{configuration}-maccatalyst"
    ios_app = ios_products / f"{PRODUCT_NAME}.app"
    ios_embedded_watch_app = ios_app / "Watch" / "timetrackerWatchApp.app"
    mac_app = mac_products / f"{PRODUCT_NAME}.app"

    build_root.mkdir(parents=True, exist_ok=True)
    derived_data.mkdir(parents=True, exist_ok=True)

    failures: list[str] = []

    def run_xcodebuild(*extra: str) -> None:
        run([
            "xcodebuild",
            "-project", PROJECT,
            "-scheme", SCHEME,
            "-configuration", configuration,
            "-derivedDataPath", str(derived_data),
            f"DEVELOPMENT_TEAM={team_id}",
            "-allowProvisioningUpdates",
            "-allowProvisioningDeviceRegistration",
            *extra,
        ], check=True)

    print(f"==> Building iOS/iPadOS app with embedded Watch companion ({configuration}, team {team_id})")
    run_xcodebuild("-sdk", "iphoneos", "-destination", "generic/platform=iOS", "build")
    require_app_bundle(ios_app, "iOS")
    require_app_bundle(ios_embedded_watch_app, "embedded watchOS companion")
    run(["codesign", "--verify", "--deep", "--strict", "--verbose=2", str(ios_app)], check=True)
    exclusions = device_exclusions(root)
    install_on_available_ios_devices(ios_app, launch_after_install, failures, exclusions)

    print(f"==> Building macOS app ({configuration}, team {team_id})")
    run_xcodebuild("-destination", "generic/platform=macOS,variant=Mac Catalyst", "build")
    mac_dest = copy_mac_app_to_applications(mac_app)
    report_device_failures(failures, allow_device_failures)

    print(
        f"\nDone.\n"
        f"iOS app:       {ios_app}\n"
        f"embedded watch: {ios_embedded_watch_app}\n"
        f"macOS app:     {mac_dest}\n"
        f"Derived data:  {derived_data}\n\n"
        "The paired Apple Watch installs the embedded companion when Automatic App Install "
        "is enabled in the iPhone Watch app.\n\n"
        "Tips:\n"
        "  CONFIGURATION=Debug make build-install-all   # unlocks demo/smoke-test entry points\n"
        "  LAUNCH_AFTER_INSTALL=1 make build-install-all\n"
        "  ALLOW_DEVICE_FAILURES=1 make build-install-all\n"
        f"  在 {DEVICE_EXCLUSION_FILE} 写入设备 identifier/名称可永久排除该设备\n"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())