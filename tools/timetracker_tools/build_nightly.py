#!/usr/bin/env python3
"""构建公开发布的 nightly:未签名的 IPA,和只做临时签名(ad-hoc)的 Mac DMG。

不用维护者的证书,公开的文件里就不会有设备 UDID 和证书上的名字。代价是没有 iCloud、
App Group 等需要描述文件的权限,所以用 WITHOUT_ICLOUD 编译:没有权限时 CloudKit 会终止进程。
IPA 要重新签名才能安装。

用法:build_nightly [ios] [mac],默认两个都构建。
产物:build/Nightly/Timetracker.ipa 与 build/Nightly/Timetracker.dmg。
"""

from __future__ import annotations

import plistlib
import shutil
import sys
from pathlib import Path

from timetracker_tools.cli_utils import PRODUCT_NAME, PROJECT, SCHEME, run

OUTPUT = Path(__file__).resolve().parents[2] / "build" / "Nightly"


def archive_app(work: Path, destination: str) -> Path:
    archive = work / "App.xcarchive"
    run([
        "xcodebuild", "archive", "-project", PROJECT, "-scheme", SCHEME, "-configuration", "Release",
        "-destination", destination, "-archivePath", archive, "-derivedDataPath", work / "DerivedData",
        "CODE_SIGNING_ALLOWED=NO", "COMPILER_INDEX_STORE_ENABLE=NO",
        "SWIFT_ACTIVE_COMPILATION_CONDITIONS=$(inherited) WITHOUT_ICLOUD",
    ])
    return archive / "Products" / "Applications" / f"{PRODUCT_NAME}.app"


def build_ios(work: Path) -> Path:
    app = archive_app(work, "generic/platform=iOS")
    ipa = OUTPUT / "Timetracker.ipa"
    ipa.unlink(missing_ok=True)
    run(["ditto", app, work / "Payload" / app.name])
    run(["ditto", "-c", "-k", "--keepParent", work / "Payload", ipa])
    return ipa


def build_mac(work: Path) -> Path:
    archived = archive_app(work, "generic/platform=macOS,variant=Mac Catalyst")
    dmg = OUTPUT / "Timetracker.dmg"
    dmg.unlink(missing_ok=True)
    image = work / "Image"
    app = image / "Time Tracker Nightly.app"
    run(["ditto", archived, app])

    # 自己的名字和 ID:与正式版并存,不共用它的偏好设置。
    info_path = app / "Contents" / "Info.plist"
    info = plistlib.loads(info_path.read_bytes())
    info["CFBundleIdentifier"] += ".nightly"
    info_path.write_bytes(plistlib.dumps(info))

    # Apple 芯片只运行有签名的代码,临时签名就够。
    run(["codesign", "--force", "--deep", "--sign", "-", app])
    (image / "Applications").symlink_to("/Applications")
    run(["hdiutil", "create", "-volname", "Time Tracker Nightly", "-srcfolder", image, "-format", "UDZO", dmg])
    return dmg


BUILDERS = {"ios": build_ios, "mac": build_mac}


def main() -> int:
    platforms = sys.argv[1:] or list(BUILDERS)
    if unknown := set(platforms) - set(BUILDERS):
        raise SystemExit(f"Unknown platform: {', '.join(sorted(unknown))}")
    products = []
    for platform in platforms:
        print(f"==> Building the {platform} nightly", flush=True)
        work = OUTPUT / platform
        shutil.rmtree(work, ignore_errors=True)
        work.mkdir(parents=True)
        products.append(BUILDERS[platform](work))
    print("\nDone.", *products, sep="\n")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
