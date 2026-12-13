#!/usr/bin/env python3
"""Build the native tailnet core and TailDesk UI together."""

import argparse
from contextlib import nullcontext
import hashlib
import json
import os
from pathlib import Path
import platform
import re
import shutil
import subprocess
import sys
import tempfile
import xml.etree.ElementTree as ET


ROOT = Path(__file__).resolve().parents[1]
FLUTTER_VERSION = "3.24.5"
UPSTREAM_SHA = "23e5bb471a040d62f0a6ad52591fb30784265b73"
VERSION = "3.0.0"
COMMON_FEATURES = "flutter,tailnet,hwcodec"
FEATURES = {
    "Windows": COMMON_FEATURES + ",vram",
    "Darwin": COMMON_FEATURES + ",screencapturekit,unix-file-copy-paste",
    "Android": COMMON_FEATURES + ",taildesk-controller",
}
BRIDGE_FILES = (
    "flutter/lib/generated_bridge.dart",
    "flutter/lib/generated_bridge.freezed.dart",
    "flutter/macos/Runner/bridge_generated.h",
    "src/bridge_generated.rs",
    "src/bridge_generated.io.rs",
)


def check_contract():
    # Public Dart/JNI declarations from ca2d9e0. Ignore bodies, comments and whitespace.
    ffi = (ROOT / "src/flutter_ffi.rs").read_text(encoding="utf-8")
    declarations = re.findall(
        r"^[ \t]*pub (?:[^{};\n]*\bfn \w+[^{};]*?(?=\{)|(?:struct|enum) \w+ \{.*?^\}|type \w+[^;]*;)",
        re.sub(r"//[^\n]*", "", ffi), re.MULTILINE | re.DOTALL)
    normalized = "\n".join(sorted(re.sub(r"\s+", "", item) for item in declarations))
    if hashlib.sha256(normalized.encode()).hexdigest() != "d55c7064fab02f8c3d3e777b6be19f1e5dcd90a3302bcb2b7c663af129f39d83":
        raise RuntimeError("FFI 签名与 3.0 分支起点不一致，请核对 src/flutter_ffi.rs 和预生成接口")
    contract = (ROOT / "docs/3.0-ffi-contract.md").read_text(encoding="utf-8")
    profiles = (ROOT / "src/taildesk/profile.rs").read_text(encoding="utf-8")
    event = (ROOT / "src/flutter.rs").read_text(encoding="utf-8")
    engine = (ROOT / "src/taildesk/engine.rs").read_text(encoding="utf-8")
    adapter = (ROOT / "src/taildesk/adapter.rs").read_text(encoding="utf-8")
    for code, names in ((engine, ("taildesk-release-modifiers", "taildesk-warmup",
                                  "taildesk-present", "taildesk-fit-display")),
                        (adapter, ("taildesk-path", "taildesk-frame")),
                        (profiles, ("taildesk-quality", "smart_office", "text_ultra", "smooth")),
                        (event, ("update_quality_status", "taildesk"))):
        for name in names:
            if name not in contract or f'"{name}"' not in code:
                raise RuntimeError(f"缺少 3.0 契约或 Rust 接口 {name}")
    print(f"TailDesk {VERSION} 接口契约通过，{len(declarations)} 项声明未变")
    return 0


def missing_native_files(vcpkg_root, triplet):
    # hwcodec always links from VCPKG_ROOT/installed, even when scrap has a custom root.
    prefix = vcpkg_root / "installed" / triplet
    headers = ("libavcodec/avcodec.h", "libavformat/avformat.h", "libavutil/attributes.h",
               "opus/opus_multistream.h", "libyuv/convert.h", "vpx/vpx_codec.h", "aom/aom_codec.h")
    libs = ("avcodec", "avutil", "avformat")
    files = ["include/" + header for header in headers]
    if triplet == "x64-windows-static":
        files.extend(f"lib/{name}.lib" for name in (*libs, "libmfx"))
    else:
        files.extend(f"lib/lib{name}.a" for name in libs)
    return [name for name in files if not (prefix / name).is_file()]


def capture(command):
    command = [shutil.which(str(command[0])) or str(command[0]), *command[1:]]
    try:
        result = subprocess.run(command, cwd=ROOT, capture_output=True,
                                encoding="utf-8", errors="replace", timeout=30, check=False)
        output = result.stdout if result.returncode == 0 else result.stdout + result.stderr
        return result.returncode == 0, output.strip()
    except (OSError, subprocess.TimeoutExpired) as error:
        return False, str(error)


def doctor():
    failures = []

    def check(label, ok, detail):
        print("[{}] {}: {}".format("OK" if ok else "MISSING", label, detail))
        if not ok:
            failures.append(label)

    host = platform.system()
    check("host", host in ("Darwin", "Windows"),
          "{} {}; 请在目标系统构建，不进行跨系统编译".format(host, platform.machine()))
    ok, head = capture(["git", "-C", str(ROOT / "libs/hbb_common"), "rev-parse", "HEAD"])
    _, pin = capture(["git", "ls-tree", "HEAD", "libs/hbb_common"])
    ready = ok and bool(pin) and head in pin
    check("hbb_common", ready,
          head if ready else "运行 git submodule update --init --recursive")

    ok, rust = capture(["rustc", "--version"])
    version = re.search(r"rustc (\d+)\.(\d+)", rust)
    minimum = (1, 81) if host == "Darwin" else (1, 75)
    check("Rust", bool(ok and version and tuple(map(int, version.groups())) >= minimum),
          rust if ok else "安装 Rust；macOS 至少 1.81，Windows 至少 1.75")
    check("Cargo", shutil.which("cargo") is not None, "需要 cargo 在 PATH 中")

    ok, flutter = capture(["flutter", "--version", "--machine"])
    try:
        flutter_version = json.loads(flutter).get("frameworkVersion", "") if ok else ""
    except (ValueError, AttributeError):
        flutter_version = ""
    check("Flutter", flutter_version == FLUTTER_VERSION,
          "需要 {}；当前 {}".format(FLUTTER_VERSION, flutter_version or "未找到"))
    ok, cmake = capture(["cmake", "--version"])
    version = re.search(r"cmake version (\d+)\.(\d+)", cmake)
    check("CMake", bool(ok and version and tuple(map(int, version.groups())) >= (4, 3)),
          "固定 vcpkg 基线需要 CMake 4.3 或更高")
    ok, nasm = capture(["nasm", "-v"])
    check("NASM", ok and "NASM version 2." in nasm, "需要 NASM 2.16.x，不使用 NASM 3.x")
    if host == "Darwin":
        check("pkg-config", shutil.which("pkg-config") is not None, "需要 pkg-config 在 PATH 中")

    if host == "Darwin":
        ok, xcode = capture(["xcodebuild", "-version"])
        check("Xcode", ok and xcode.startswith("Xcode "),
              xcode if ok else "安装完整 Xcode 并选择其 Developer 目录；Command Line Tools 不够")
        ok, sdk = capture(["xcrun", "--sdk", "macosx", "--show-sdk-path"])
        kit = Path(sdk) / "System/Library/Frameworks/ScreenCaptureKit.framework/Headers/ScreenCaptureKit.h"
        check("ScreenCaptureKit SDK", ok and kit.is_file(), "需要含 ScreenCaptureKit 的 macOS 12.3+ SDK")
        check("CocoaPods", shutil.which("pod") is not None, "需要 pod 在 PATH 中")
    elif host == "Windows":
        vswhere = Path(os.environ.get("ProgramFiles(x86)", r"C:\Program Files (x86)")) / (
            "Microsoft Visual Studio/Installer/vswhere.exe")
        ok, visual_studio = capture([str(vswhere), "-latest", "-products", "*", "-requires",
                                    "Microsoft.VisualStudio.Component.VC.Tools.x86.x64",
                                    "-property", "installationPath"])
        check("Visual Studio C++", ok and bool(visual_studio),
              visual_studio if ok else "需要 Visual Studio 2022 的桌面 C++ 工作负载和 Windows SDK")
        kits = Path(os.environ.get("WindowsSdkDir", os.environ.get("ProgramFiles(x86)", r"C:\Program Files (x86)")
                                   + r"\Windows Kits\10"))
        check("Windows SDK", any((folder / "um/d3d11.h").is_file() and (folder / "shared/dxgi1_2.h").is_file()
                                 and (kits / "Lib" / folder.name / "um/x64/d3d11.lib").is_file()
                                 for folder in (kits / "Include").glob("10.*")), "需要 Windows SDK x64 D3D11 和 DXGI")
        check("Windows architecture", platform.machine().lower() in ("amd64", "x86_64"),
              "首版构建入口支持 Windows x64；ARM64 需上游 Flutter 3.44 专用构建流程")

    vcpkg_root = Path(os.environ.get("VCPKG_ROOT", ""))
    executable = vcpkg_root / ("vcpkg.exe" if host == "Windows" else "vcpkg")
    check("vcpkg", bool(os.environ.get("VCPKG_ROOT")) and executable.is_file(),
          "设置 VCPKG_ROOT，使用 vcpkg.json 的 baseline 并完成依赖安装")
    triplet = "x64-windows-static" if host == "Windows" else (
        "arm64-osx" if platform.machine().lower() in ("arm64", "aarch64") else "x64-osx")
    missing_files = missing_native_files(vcpkg_root, triplet)
    check("vcpkg dependencies", bool(os.environ.get("VCPKG_ROOT")) and not missing_files,
          triplet if not missing_files else
          f"{triplet} 缺少 {', '.join(missing_files)}。在仓库根目录执行 "
          f'vcpkg install --triplet {triplet} --x-install-root="<VCPKG_ROOT>/installed"')

    missing = [name for name in BRIDGE_FILES if not (ROOT / name).is_file()]
    check("FFI bridge", not missing,
          "已就绪" if not missing else "缺少匹配 RustDesk 1.5.1 的上游 bridge-artifact: " + ", ".join(missing))
    tailscale = shutil.which("tailscale") or (
        "/Applications/Tailscale.app/Contents/MacOS/Tailscale"
        if Path("/Applications/Tailscale.app/Contents/MacOS/Tailscale").is_file() else None)
    if host == "Windows" and not tailscale:
        candidate = Path(os.environ.get("ProgramFiles", r"C:\Program Files")) / "Tailscale/tailscale.exe"
        tailscale = str(candidate) if candidate.is_file() else None
    print("[INFO] Tailscale: {}（运行时需要，编译不需要登录）".format(tailscale or "尚未安装"))
    print("\n{}".format("构建依赖已就绪。" if not failures else
                       "尚不能本机原生编译：" + "、".join(failures)))
    return not failures


def fetch_bridge():
    ok, tag = capture(["git", "rev-parse", "1.5.1^{commit}"])
    if not ok or tag != UPSTREAM_SHA:
        raise RuntimeError("本地 1.5.1 tag 与固定上游提交不一致，停止获取 bridge")
    ok, response = capture(["gh", "api", "--paginate", "--slurp",
                            "repos/rustdesk/rustdesk/actions/artifacts?name=bridge-artifact&per_page=100"])
    if not ok:
        raise RuntimeError("无法读取上游 Actions 产物；请检查 gh 登录和网络：" + response)
    artifacts = [artifact for page in json.loads(response) for artifact in page.get("artifacts", [])
                 if artifact.get("name") == "bridge-artifact" and not artifact.get("expired")
                 and artifact.get("workflow_run", {}).get("head_sha") == UPSTREAM_SHA]
    for artifact in sorted(artifacts, key=lambda item: item["id"], reverse=True):
        run_id = artifact["workflow_run"]["id"]
        ok, response = capture(["gh", "api", "repos/rustdesk/rustdesk/actions/runs/{}".format(run_id)])
        if not ok:
            continue
        run = json.loads(response)
        if run.get("head_sha") != UPSTREAM_SHA or run.get("status") != "completed" or run.get("conclusion") != "success":
            continue
        with tempfile.TemporaryDirectory(prefix="taildesk-bridge-") as staging:
            subprocess.run(["gh", "run", "download", str(run_id), "--repo", "rustdesk/rustdesk",
                            "--name", "bridge-artifact", "--dir", staging], cwd=ROOT, check=True)
            missing = [name for name in BRIDGE_FILES if not (Path(staging) / name).is_file()]
            if missing:
                raise RuntimeError("上游产物缺少文件：" + ", ".join(missing))
            for name in BRIDGE_FILES:
                destination = ROOT / name
                destination.parent.mkdir(parents=True, exist_ok=True)
                shutil.copy2(Path(staging) / name, destination)
        print("已恢复 bridge-artifact；上游提交 {}，成功运行 {}".format(UPSTREAM_SHA, run_id))
        return 0
    raise RuntimeError("固定提交 {} 没有可下载的成功运行 bridge-artifact；请从该提交的上游构建产物恢复，不改用其他版本".format(UPSTREAM_SHA))


def build(dry_run=False):
    host = platform.system()
    if host not in ("Darwin", "Windows"):
        raise RuntimeError("请在 Windows 或 macOS 目标系统运行构建")
    if not dry_run and not doctor():
        return 1
    env = os.environ.copy()

    def run(command, cwd=ROOT):
        command = [shutil.which(str(command[0])) or str(command[0]), *command[1:]]
        print("{} > {}".format(cwd.relative_to(ROOT) if cwd != ROOT else ".",
                              subprocess.list2cmdline([str(item) for item in command])), flush=True)
        if not dry_run:
            subprocess.run(command, cwd=cwd, env=env, check=True)

    def copy(source, destination):
        print("copy {} -> {}".format(source.relative_to(ROOT), destination.relative_to(ROOT)))
        if not dry_run:
            shutil.copy2(source, destination)

    run(["flutter", "pub", "get"], ROOT / "flutter")
    cargo = ["cargo", "build", "--locked", "--release", "--features", FEATURES[host]]
    if host == "Darwin":
        # Use the same deployment floor for Rust, ScreenCaptureKit and Xcode.
        env["MACOSX_DEPLOYMENT_TARGET"] = "12.3"
        env["FLUTTER_XCODE_MACOSX_DEPLOYMENT_TARGET"] = env["MACOSX_DEPLOYMENT_TARGET"]
        env["FLUTTER_XCODE_ARCHS"] = "arm64" if platform.machine().lower() in ("arm64", "aarch64") else "x86_64"
        env["FLUTTER_XCODE_ONLY_ACTIVE_ARCH"] = "YES"
        env["FLUTTER_XCODE_CODE_SIGN_IDENTITY"] = "-"
        env["FLUTTER_XCODE_DEVELOPMENT_TEAM"] = ""
        run(cargo)
        copy(ROOT / "target/release/liblibrustdesk.dylib", ROOT / "target/release/librustdesk.dylib")
        run(["flutter", "build", "macos", "--release", "--build-name=" + VERSION,
             "--dart-define=TAILDESK=true"], ROOT / "flutter")
        output = ROOT / "flutter/build/macos/Build/Products/Release/RustDesk.app"
        copy(ROOT / "target/release/service", output / "Contents/MacOS/service")
        run(["codesign", "--force", "--deep", "--sign", "-", "--entitlements",
             str(ROOT / "flutter/macos/Runner/Release.entitlements"), str(output)])
    else:
        if platform.machine().lower() not in ("amd64", "x86_64"):
            raise RuntimeError("当前构建入口支持 Windows x64")
        run(["cargo", "build", "--locked", "--release"], ROOT / "libs/virtual_display/dylib")
        run(cargo + ["--lib"])
        run(["flutter", "build", "windows", "--release", "--build-name=" + VERSION,
             "--dart-define=TAILDESK=true"], ROOT / "flutter")
        output = ROOT / "flutter/build/windows/x64/runner/Release"
        copy(ROOT / "target/release/deps/dylib_virtual_display.dll", output / "dylib_virtual_display.dll")
    print("\n{}产物路径：{}".format("计划" if dry_run else "构建", output))
    if host == "Windows":
        print("分发时携带整个 Release 目录，包括 data 和 DLL；不要只复制 rustdesk.exe。")
    return 0


def controller_manifest(source):
    android = "http://schemas.android.com/apk/res/android"
    tools = "http://schemas.android.com/tools"
    ET.register_namespace("android", android)
    ET.register_namespace("tools", tools)
    name = "{" + android + "}name"
    tree = ET.parse(source)
    application = tree.find("application")
    for component in list(application):
        if component.get(name) in (".BootReceiver", ".InputService", ".MainService",
                                   ".FloatingWindowService", ".PermissionRequestTransparentActivity"):
            application.remove(component)
    for permission in tree.findall("uses-permission"):
        kind = permission.get(name, "").removeprefix("android.permission.")
        if kind.startswith("FOREGROUND_SERVICE") or kind in (
                "RECEIVE_BOOT_COMPLETED", "REQUEST_IGNORE_BATTERY_OPTIMIZATIONS", "SYSTEM_ALERT_WINDOW"):
            permission.set("{" + tools + "}node", "remove")
    return tree


def stage_controller(stage, signing):
    # Keep the Android host manifest, Gradle cache and JNI payload out of the shared UI tree.
    source = ROOT / "flutter"
    ui = stage / "ui"
    shutil.copytree(ROOT / "libs/base/protos", stage / "libs/base/protos")
    for folder in ("lib", "assets", "android"):
        shutil.copytree(source / folder, ui / folder, ignore=shutil.ignore_patterns(
            ".gradle", "build", "jniLibs", "local.properties", "key.properties", "*.jks", "*.keystore", "*.p12"))
    for name in ("pubspec.yaml", "pubspec.lock", ".metadata"):
        shutil.copy2(source / name, ui / name)
    shutil.copy2(signing, ui / "android/key.properties")
    path = ui / "android/app/src/main/AndroidManifest.xml"
    controller_manifest(path).write(path, encoding="utf-8", xml_declaration=True)
    return ui


def build_android(dry_run=False, build_number=1):
    if not dry_run and platform.system() != "Linux":
        raise RuntimeError("Android 构建入口使用 Linux；请运行 platform=android-arm64 的私有 Actions")
    if build_number < 1 or build_number > 2100000000:
        raise RuntimeError("Android build number 必须介于 1 和 2100000000")
    ndk = Path(os.environ.get("ANDROID_NDK_HOME", ""))
    vcpkg = Path(os.environ.get("VCPKG_ROOT", ""))
    env = os.environ.copy()
    env["ANDROID_NDK_ROOT"] = str(ndk)
    signing = Path(env.get("TAILDESK_ANDROID_KEY_PROPERTIES", ROOT / "flutter/android/key.properties"))
    if not dry_run:
        missing = [name for name in BRIDGE_FILES if not (ROOT / name).is_file()]
        if missing:
            raise RuntimeError("缺少本次源码生成的 bridge-artifact：" + ", ".join(missing))
        ok, flutter = capture(["flutter", "--version", "--machine"])
        if not ok or json.loads(flutter).get("frameworkVersion") != FLUTTER_VERSION:
            raise RuntimeError("Android 构建需要 Flutter " + FLUTTER_VERSION)
        ok, cargo_ndk = capture(["cargo", "ndk", "--version"])
        if not ok or not re.search(r"\b3\.1\.2\b", cargo_ndk):
            raise RuntimeError("需要 cargo install cargo-ndk --version 3.1.2 --locked")
        revision = ndk / "source.properties"
        if not os.environ.get("ANDROID_NDK_HOME") or not revision.is_file() or "28.2.13676358" not in revision.read_text():
            raise RuntimeError("设置 ANDROID_NDK_HOME 指向 NDK r28c (28.2.13676358)")
        sdk = Path(env.get("ANDROID_HOME") or env.get("ANDROID_SDK_ROOT", ""))
        if not (sdk / "platforms/android-36/android.jar").is_file():
            raise RuntimeError("请设置 ANDROID_HOME 并安装 Android SDK Platform 36")
        missing_native = missing_native_files(vcpkg, "arm64-android")
        if not env.get("VCPKG_ROOT") or missing_native:
            raise RuntimeError("arm64-android 缺少原生依赖 " + ", ".join(missing_native))
        if not signing.is_file():
            raise RuntimeError("缺少 Android release 签名配置，请指定 TAILDESK_ANDROID_KEY_PROPERTIES")

    def run(command, cwd=ROOT):
        command = [shutil.which(str(command[0])) or str(command[0]), *command[1:]]
        print("{} > {}".format(cwd.relative_to(ROOT) if cwd != ROOT else ".",
                              subprocess.list2cmdline([str(item) for item in command])), flush=True)
        if not dry_run:
            subprocess.run(command, cwd=cwd, env=env, check=True)

    output = ROOT / "target/TailDesk-android-arm64.apk"
    if not dry_run:
        output.parent.mkdir(parents=True, exist_ok=True)
    staging = (nullcontext(output.parent / "taildesk-android-TEMP") if dry_run
               else tempfile.TemporaryDirectory(prefix="taildesk-android-", dir=output.parent))
    with staging as directory:
        ui = directory / "ui" if dry_run else stage_controller(Path(directory), signing)
        run(["flutter", "pub", "get"], ui)
        run(["cargo", "ndk", "--bindgen", "--platform", "21", "--target", "aarch64-linux-android", "build",
             "--locked", "--release", "--lib", "--features", FEATURES["Android"]])
        libraries = ui / "android/app/src/main/jniLibs/arm64-v8a"
        for source, name in (
            (ROOT / "target/aarch64-linux-android/release/liblibrustdesk.so", "librustdesk.so"),
            (ndk / "toolchains/llvm/prebuilt/linux-x86_64/sysroot/usr/lib/aarch64-linux-android/libc++_shared.so",
             "libc++_shared.so"),
        ):
            print("copy {} -> {}".format(source, libraries / name))
            if not dry_run:
                libraries.mkdir(parents=True, exist_ok=True)
                shutil.copy2(source, libraries / name)
        run(["flutter", "build", "apk", "--release", "--target-platform", "android-arm64", "--split-per-abi",
             "--dart-define=TAILDESK=true", "--dart-define=TAILDESK_CONTROLLER_ONLY=true",
             "--android-project-arg=taildesk=true", "--build-name=" + VERSION, "--build-number=" + str(build_number)], ui)
        if not dry_run:
            shutil.copy2(ui / "build/app/outputs/flutter-apk/app-arm64-v8a-release.apk", output)
    print("\n{}产物路径：{}".format("计划" if dry_run else "构建", output))
    return 0


def main():
    parser = argparse.ArgumentParser(description="TailDesk 开发入口；不安装依赖、不修改系统服务")
    commands = parser.add_subparsers(dest="command", required=True)
    commands.add_parser("doctor", help="只读检查本机原生构建依赖")
    commands.add_parser("check-contract", help="只读核对 3.0 共享契约和现有 FFI 声明")
    commands.add_parser("fetch-bridge", help="恢复固定上游提交的 FFI 产物；需要 gh 登录")
    features = commands.add_parser("features", help="打印与发行包一致的 Cargo 特性")
    features.add_argument("target", choices=FEATURES, nargs="?", default=platform.system())
    builder = commands.add_parser("build", help="同时构建 tailnet 核心和 TailDesk 界面")
    builder.add_argument("--dry-run", action="store_true", help="只显示准确构建命令，不执行")
    android = commands.add_parser("build-android", help="Linux 上构建持久签名的 TailDesk arm64 APK")
    android.add_argument("--dry-run", action="store_true", help="只显示准确构建命令，不执行")
    android.add_argument("--build-number", type=int, default=1, help="Android 升级版本号；每次发布递增")
    args = parser.parse_args()
    try:
        if args.command == "features":
            if args.target not in FEATURES:
                parser.error("请指定目标平台 Windows、Darwin 或 Android")
            print(FEATURES[args.target])
            return 0
        if args.command == "doctor":
            return 0 if doctor() else 1
        if args.command == "check-contract":
            return check_contract()
        if args.command == "fetch-bridge":
            return fetch_bridge()
        if args.command == "build-android":
            return build_android(args.dry_run, args.build_number)
        return build(args.dry_run)
    except (OSError, RuntimeError, ValueError, subprocess.CalledProcessError) as error:
        print("构建失败：{}".format(error), file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.stdout.reconfigure(encoding="utf-8")
    sys.stderr.reconfigure(encoding="utf-8")
    sys.exit(main())
