#!/usr/bin/env python3
"""构建公开发布的 nightly:未签名的 IPA,和 Mac DMG。

IPA 不签名:开发签名会公开设备 UDID。它没有 iCloud 等需要描述文件的权限,所以用
WITHOUT_ICLOUD 编译:没有权限时 CloudKit 会终止进程。要重新签名才能安装。

设置 MAC_PROVISIONING_PROFILE(Developer ID 描述文件的路径)时,Mac app 用钥匙串里的
Developer ID 证书签名,可以用 iCloud(Production 环境)。再设置 NOTARY_KEY_PATH、NOTARY_KEY_ID
和 NOTARY_ISSUER_ID 时会公证 DMG。没有描述文件时(例如外部 PR)只做临时签名,
同样用 WITHOUT_ICLOUD 编译,并有自己的名字和 ID。

用法:build_nightly [ios] [mac],默认两个都构建。
产物:build/Nightly/Timetracker.ipa 与 build/Nightly/Timetracker.dmg。
"""

from __future__ import annotations

import os
import plistlib
import shutil
import sys
from pathlib import Path

from timetracker_tools.cli_utils import PRODUCT_NAME, PROJECT, SCHEME, run

ROOT = Path(__file__).resolve().parents[2]
OUTPUT = ROOT / "build" / "Nightly"
MAC_IDENTITY = "Developer ID Application"


def archive_app(work: Path, destination: str, with_icloud: bool = False) -> Path:
    archive = work / "App.xcarchive"
    conditions = "$(inherited)" if with_icloud else "$(inherited) WITHOUT_ICLOUD"
    run([
        "xcodebuild", "archive", "-project", PROJECT, "-scheme", SCHEME, "-configuration", "Release",
        "-destination", destination, "-archivePath", archive, "-derivedDataPath", work / "DerivedData",
        "CODE_SIGNING_ALLOWED=NO", "COMPILER_INDEX_STORE_ENABLE=NO",
        f"SWIFT_ACTIVE_COMPILATION_CONDITIONS={conditions}",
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
    profile = os.environ.get("MAC_PROVISIONING_PROFILE")
    archived = archive_app(work, "generic/platform=macOS,variant=Mac Catalyst", with_icloud=bool(profile))
    dmg = OUTPUT / "Timetracker.dmg"
    dmg.unlink(missing_ok=True)
    image = work / "Image"
    if profile:
        volume = "Time Tracker"
        sign_with_developer_id(archived, image / archived.name, profile)
    else:
        volume = "Time Tracker Nightly"
        sign_ad_hoc(archived, image / f"{volume}.app")
    (image / "Applications").symlink_to("/Applications")
    run(["hdiutil", "create", "-volname", volume, "-srcfolder", image, "-format", "UDZO", dmg])
    if profile:
        run(["codesign", "--timestamp", "--sign", MAC_IDENTITY, dmg])
        notarize(dmg)
    return dmg


def sign_with_developer_id(archived: Path, app: Path, profile: str) -> None:
    run(["ditto", archived, app])
    shutil.copyfile(profile, app / "Contents" / "embedded.provisionprofile")
    # Mac 版没有内嵌的扩展或动态库,只需签 app 本身;多出来时 --strict --deep 校验会失败。
    run([
        "codesign", "--force", "--options", "runtime", "--timestamp", "--sign", MAC_IDENTITY,
        "--entitlements", ROOT / "BuildSupport" / "DeveloperID.entitlements", app,
    ])
    run(["codesign", "--verify", "--deep", "--strict", "--verbose=2", app])


def notarize(dmg: Path) -> None:
    key = os.environ.get("NOTARY_KEY_PATH")
    if not key:
        print("==> NOTARY_KEY_PATH is not set: the DMG is not notarized", flush=True)
        return
    # 不通过时 notarytool 仍可能返回 0,stapler 会因为没有公证票据而失败。
    run([
        "xcrun", "notarytool", "submit", dmg, "--wait", "--key", key,
        "--key-id", os.environ["NOTARY_KEY_ID"], "--issuer", os.environ["NOTARY_ISSUER_ID"],
    ])
    run(["xcrun", "stapler", "staple", dmg])


def sign_ad_hoc(archived: Path, app: Path) -> None:
    run(["ditto", archived, app])

    # 自己的名字和 ID:与正式版并存,不共用它的偏好设置。
    info_path = app / "Contents" / "Info.plist"
    info = plistlib.loads(info_path.read_bytes())
    info["CFBundleIdentifier"] += ".nightly"
    info_path.write_bytes(plistlib.dumps(info))

    # Apple 芯片只运行有签名的代码,临时签名就够。
    run(["codesign", "--force", "--deep", "--sign", "-", app])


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
