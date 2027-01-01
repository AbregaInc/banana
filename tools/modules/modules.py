#!/usr/bin/env python3
"""What a build's modules bring with them (Config/Modules.json), applied and checked.

    tools/modules/modules.py generate
        After `xcodegen generate` (project.yml's postGenCommand): writes the App Store app's
        Info.plist and entitlements (Config/Generated/) from the full ones xcodegen just wrote,
        with only the modules BANANA_APP_STORE_MODULES (Config/Base.xcconfig) lists, its privacy
        manifest (Config/Generated/AppStore-PrivacyInfo.xcprivacy, which
        tools/local-feature-resources.sh puts in the AppStore build in place of the full one), and
        Config/Generated/Modules.xcconfig, which embeds a target that serves only modules
        (the Watch app) beside the App Store app instead of inside it when it carries none of them.
    tools/modules/modules.py check ARTIFACT
        tools/check-release.sh: an .xcarchive, .app or folder must carry nothing of a module its
        app's BananaModules leaves out: no Info.plist key, background mode, task identifier, URL
        scheme, entitlement, linked framework, embedded target, privacy-manifest data type or
        purpose, or marker in any executable. It refuses an owner device build outright.
    tools/modules/modules.py owner-device APP
        tools/ios-install.sh owner: the built app must be the owner device build, with the primary
        identity, the production service and cloud, and the optional modules without WhatsApp.

A module is named in BANANA_MODULES by its compile condition (BANANA_MODULE_PODCASTS). An item
several modules list stays while any of them is carried.
"""
from __future__ import annotations

import fnmatch
import json
import os
import plistlib
import re
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
MAP = json.loads((ROOT / "Config/Modules.json").read_text())
MODULES: dict = {**MAP["modules"], **{k: v for k, v in MAP.get("features", {}).items() if isinstance(v, dict)}}
BETA_SERVICE_HOST = "beta-api.bananatheapp.com"
TESTFLIGHT_MODULES = set(MAP["modules"]) | {"whatsapp", "tripLearning", "voice"}
OWNER_CHANNEL = "owner"
OWNER_MODULES = (set(MAP["modules"]) | {"tripLearning"}) - {"email"}

APP_STORE_FILES = [
    ("Banana/Info.plist", "Config/Generated/Banana-AppStore-Info.plist"),
    ("Banana/Banana.entitlements", "Config/Generated/Banana-AppStore.entitlements"),
    ("BananaMac/Info.plist", "Config/Generated/BananaMac-AppStore-Info.plist"),
    ("BananaMac/BananaMacAppStore.entitlements", "Config/Generated/BananaMac-AppStore.entitlements"),
    ("BananaMac/InfoDirect.plist", "Config/Generated/BananaMacDirect-Stable-Info.plist"),
    ("BananaMac/BananaMacDirect.entitlements", "Config/Generated/BananaMacDirect-Stable.entitlements"),
]

PRIVACY_MANIFEST = ("Banana/PrivacyInfo.xcprivacy", "Config/Generated/AppStore-PrivacyInfo.xcprivacy")


def carried(setting: str) -> set[str]:
    """Module names (keys of Modules.json) a BANANA_MODULES value lists."""
    words = set(setting.split())
    return {name for name, module in MODULES.items() if module["condition"] in words}


def owners(kind: str, item: str) -> list[str]:
    """The modules that list `item` under `kind`; an item may be a pattern (`transcribe.*`)."""
    return [name for name, module in MODULES.items()
            if any(item == entry or fnmatch.fnmatchcase(item, entry) for entry in module.get(kind, []))]


def removed(kind: str, item: str, have: set[str]) -> bool:
    """Whether `item` belongs to modules, none of which this build carries."""
    names = owners(kind, item)
    return bool(names) and not (set(names) & have)


def xcconfig(name: str) -> str:
    for line in (ROOT / "Config/Base.xcconfig").read_text().splitlines():
        match = re.match(rf"^{re.escape(name)}\s*=(.*)$", line)
        if match:
            return match.group(1).strip()
    raise SystemExit(f"{name} is not in Config/Base.xcconfig")


def derive_info(info: dict, have: set[str]) -> dict:
    out = {key: value for key, value in info.items() if not removed("info", key, have)}
    if "UIBackgroundModes" in out:
        out["UIBackgroundModes"] = [m for m in out["UIBackgroundModes"] if not removed("backgroundModes", m, have)]
        if not out["UIBackgroundModes"]:
            del out["UIBackgroundModes"]
    if "BGTaskSchedulerPermittedIdentifiers" in out:
        out["BGTaskSchedulerPermittedIdentifiers"] = [
            t for t in out["BGTaskSchedulerPermittedIdentifiers"] if not removed("taskIdentifiers", t, have)]
        if not out["BGTaskSchedulerPermittedIdentifiers"]:
            del out["BGTaskSchedulerPermittedIdentifiers"]
    if "CFBundleURLTypes" in out:
        types = []
        for entry in out["CFBundleURLTypes"]:
            entry = dict(entry)
            entry["CFBundleURLSchemes"] = [s for s in entry.get("CFBundleURLSchemes", [])
                                           if not removed("urlSchemes", s, have)]
            if entry["CFBundleURLSchemes"]:
                types.append(entry)
        out["CFBundleURLTypes"] = types
    if "NSBonjourServices" in out:
        out["NSBonjourServices"] = [name for name in out["NSBonjourServices"]
                                    if not removed("bonjourServices", name, have)]
        if not out["NSBonjourServices"]:
            del out["NSBonjourServices"]
    for name, module in MODULES.items():
        if name in have:
            continue
        done: set[str] = set()
        for reword in module.get("rewords", []):
            key = reword["key"]
            text = out.get(key)
            if key in done or not isinstance(text, str) or not describes(reword, text):
                continue
            done.add(key)
            if "replace" in reword:
                for old, new in reword["replace"]:
                    text = text.replace(old, new)
                out[key] = text
            elif reword["text"] is None:
                del out[key]
            else:
                out[key] = reword["text"]
    return out


def describes(reword: dict, text: str) -> bool:
    """Whether a purpose string still says what a left-out module does: the phrase the reword is
    named for, and the other phrase it needs, if it names one."""
    lowered = text.lower()
    return reword["when"] in lowered and reword.get("and", "") in lowered


def derive_privacy(manifest: dict, have: set[str]) -> dict:
    """The manifest without the collected data types, and purposes, only left-out modules collect
    (Modules.json "privacy": a type, or Type/Purpose)."""
    out = dict(manifest)
    kept = []
    for entry in manifest.get("NSPrivacyCollectedDataTypes", []):
        kind = entry.get("NSPrivacyCollectedDataType")
        if removed("privacy", kind, have):
            continue
        entry = dict(entry)
        entry["NSPrivacyCollectedDataTypePurposes"] = [
            purpose for purpose in entry.get("NSPrivacyCollectedDataTypePurposes", [])
            if not removed("privacy", f"{kind}/{purpose}", have)]
        kept.append(entry)
    out["NSPrivacyCollectedDataTypes"] = kept
    return out


def privacy_problems(manifest: dict, have: set[str]) -> list[str]:
    """What a bundled privacy manifest declares for modules the build leaves out."""
    problems = []
    for entry in manifest.get("NSPrivacyCollectedDataTypes", []):
        kind = entry.get("NSPrivacyCollectedDataType")
        if removed("privacy", kind, have):
            problems.append(f"privacy manifest data type {kind}")
            continue
        for purpose in entry.get("NSPrivacyCollectedDataTypePurposes", []):
            if removed("privacy", f"{kind}/{purpose}", have):
                problems.append(f"privacy manifest purpose {purpose} for {kind}")
    return problems


def derive_entitlements(entitlements: dict, have: set[str]) -> dict:
    return {key: value for key, value in entitlements.items() if not removed("entitlements", key, have)}


def refused_for_app_store(have: set[str]) -> list[str]:
    """The optional modules the App Store app carries without being allowed to (Modules.json "appStore")."""
    allowed = set(MAP.get("appStore", {}).get("allowedModules", []))
    return sorted(have - allowed)


def generate() -> None:
    have = carried(xcconfig("BANANA_APP_STORE_MODULES"))
    refused = refused_for_app_store(have)
    if refused:
        raise SystemExit(
            f"BANANA_APP_STORE_MODULES lists {', '.join(refused)}, which the App Store app may not carry. "
            'Only the modules in Config/Modules.json "appStore.allowedModules" may go to the App Store: '
            "turning one on is a deliberate release decision, made in both places.")
    for source, target in APP_STORE_FILES:
        data = plistlib.loads((ROOT / source).read_bytes())
        derived = derive_entitlements(data, have) if source.endswith(".entitlements") else derive_info(data, have)
        path = ROOT / target
        path.parent.mkdir(parents=True, exist_ok=True)
        encoded = plistlib.dumps(derived, sort_keys=True)
        if not path.exists() or path.read_bytes() != encoded:
            path.write_bytes(encoded)
    source, target = PRIVACY_MANIFEST
    encoded = plistlib.dumps(derive_privacy(plistlib.loads((ROOT / source).read_bytes()), have), sort_keys=True)
    if not (ROOT / target).exists() or (ROOT / target).read_bytes() != encoded:
        (ROOT / target).write_bytes(encoded)
    point_entitlements()
    settings = ROOT / "Config/Generated/Modules.xcconfig"
    text = embed_settings(have)
    if not settings.exists() or settings.read_text() != text:
        settings.write_text(text)


def point_entitlements() -> None:
    """XcodeGen gives every configuration of a target with `entitlements:` that file, whatever
    the configuration says. A configuration that uses a derived Info.plist gets the derived
    entitlements of the same app (APP_STORE_FILES pairs them in order)."""
    project = ROOT / "Banana.xcodeproj/project.pbxproj"
    if not project.exists():
        return
    text = project.read_text()
    pairs = list(zip(APP_STORE_FILES[0::2], APP_STORE_FILES[1::2]))
    changed = text
    for (_, info), (full, derived) in pairs:
        pattern = re.compile(r"(isa = XCBuildConfiguration;\s*buildSettings = \{)(.*?)(\};\s*name = [^;]+;)", re.S)
        def fix(match):
            body = match.group(2)
            if f'INFOPLIST_FILE = "{info}"' not in body and f"INFOPLIST_FILE = {info};" not in body:
                return match.group(0)
            body = re.sub(r"CODE_SIGN_ENTITLEMENTS = [^;]+;", f'CODE_SIGN_ENTITLEMENTS = "{derived}";', body)
            return match.group(1) + body + match.group(3)
        changed = pattern.sub(fix, changed)
    if changed != text:
        project.write_text(changed)


def embed_settings(have: set[str]) -> str:
    """The xcconfig lines that leave out, for the App Store configuration, each embedded target
    whose modules it carries none of: BANANA_<FOLDER>_EMBED_PATH points outside the app."""
    lines = ["// Generated by tools/modules/modules.py from Config/Modules.json. Do not edit.", ""]
    left_out = sorted({name for module, entry in MODULES.items() if module not in have
                       for name in entry.get("resources", [])
                       if not set(owners("resources", name)) & have})
    lines.append("BANANA_STABLE_EXCLUSIONS =" + "".join(f" {name}" for name in left_out))
    lines.append("EXCLUDED_SOURCE_FILE_NAMES[config=AppStore] = $(inherited) $(BANANA_STABLE_EXCLUSIONS)")
    for folder, modules in MAP["embeds"].items():
        destination = "$(CONTENTS_FOLDER_PATH)" if set(modules) & have else "ModulesLeftOut"
        key = f"{folder.upper()}_EMBED_PATH"
        lines.append(f"BANANA_STABLE_{key} = {destination}/{folder}")
        lines.append(f"BANANA_{key}[config=AppStore] = $(BANANA_STABLE_{key})")
    return "\n".join(lines).rstrip() + "\n"


def primary_app(target: Path) -> Path:
    if target.suffix == ".app":
        return target
    apps = [p for p in target.rglob("*.app") if not any(part.endswith(".app") for part in p.relative_to(target).parts[:-1])]
    apps = [p for p in apps if p.parent.name in ("Applications", target.name) or len(apps) == 1]
    if len(apps) != 1:
        raise SystemExit(f"Expected one app under {target}, found {len(apps)}")
    return apps[0]


def info_plist(app: Path) -> dict:
    for candidate in (app / "Info.plist", app / "Contents/Info.plist"):
        if candidate.exists():
            return plistlib.loads(candidate.read_bytes())
    raise SystemExit(f"No Info.plist in {app}")


def executable(app: Path, info: dict) -> Path:
    flat = app / info["CFBundleExecutable"]
    return flat if flat.exists() else app / "Contents/MacOS" / info["CFBundleExecutable"]


def entitlements(binary: Path) -> dict:
    result = subprocess.run(["codesign", "-d", "--entitlements", "-", "--xml", str(binary)],
                            capture_output=True)
    if result.returncode != 0 or not result.stdout.strip():
        return {}
    try:
        return plistlib.loads(result.stdout)
    except Exception:
        return {}


def macho_files(root: Path):
    for path in root.rglob("*"):
        if path.is_file() and not path.is_symlink():
            with path.open("rb") as handle:
                head = handle.read(4)
            if head in (b"\xcf\xfa\xed\xfe", b"\xce\xfa\xed\xfe", b"\xca\xfe\xba\xbe", b"\xbe\xba\xfe\xca"):
                yield path


def testflight_target(target: str, settings: dict) -> bool:
    primary = settings.get("BANANA_BUNDLE_ID")
    flags = settings.get("SWIFT_ACTIVE_COMPILATION_CONDITIONS", "").split()
    return bool(primary and target == "BananaBeta"
                and settings.get("TARGET_NAME") == target
                and settings.get("CONFIGURATION") == "TestFlight"
                and settings.get("BANANA_RELEASE_CHANNEL") == "testflight"
                and settings.get("PRODUCT_BUNDLE_IDENTIFIER") == primary
                and settings.get("BANANA_SERVICE_HOST_BETA") == BETA_SERVICE_HOST
                and settings.get("BANANA_LOCAL_AI") == "YES"
                and settings.get("BANANA_LOCAL_EMAIL") == "YES"
                and carried(settings.get("BANANA_MODULES", "")) == TESTFLIGHT_MODULES
                and "BANANA_BETA" in flags and "MAIL_FIXTURES" not in flags)


def testflight_problems(info: dict, have: set[str]) -> list[str]:
    primary = info.get("BananaPrimaryBundleIdentifier")
    if not primary or info.get("CFBundleIdentifier") != primary:
        return ["TestFlight requires the primary iOS app identity"]
    problems = []
    if info.get("BananaServiceHost") != BETA_SERVICE_HOST:
        problems.append("TestFlight requires the Beta service")
    if info.get("BananaCloudContainer") != f"iCloud.{primary}.beta":
        problems.append("TestFlight requires the Beta cloud container")
    if "SUFeedURL" in info or "SUPublicEDKey" in info:
        problems.append("TestFlight must not use a direct update feed")
    if missing := sorted(TESTFLIGHT_MODULES - have):
        problems.append("TestFlight missing Beta features: " + ", ".join(missing))
    return problems


def owner_device_problems(info: dict) -> list[str]:
    problems = []
    if info.get("BananaReleaseChannel") != OWNER_CHANNEL:
        problems.append("not built with the OwnerDevice configuration")
    primary = info.get("BananaPrimaryBundleIdentifier")
    if not primary or info.get("CFBundleIdentifier") != primary:
        problems.append("requires the primary app identity")
    host = info.get("BananaServiceHost")
    if not host or host == BETA_SERVICE_HOST:
        problems.append("requires the production service")
    container = info.get("BananaCloudContainer")
    if not container or container.endswith((".beta", ".dev")):
        problems.append("requires the production cloud container")
    have = carried(info.get("BananaModules", ""))
    if missing := sorted(OWNER_MODULES - have):
        problems.append("missing modules: " + ", ".join(missing))
    if extra := sorted(have - OWNER_MODULES - {"email"}):
        problems.append("carries " + ", ".join(extra))
    return problems


def owner_device(target: Path) -> int:
    app = primary_app(target)
    info = info_plist(app)
    problems = owner_device_problems(info)
    if problems:
        print(f"Not the owner device build: {app.name}")
        for problem in problems:
            print(f"  - {problem}")
        return 1
    print(f"OK: {app.name} is the owner device build of {info['CFBundleIdentifier']} on {info['BananaServiceHost']} "
          f"with {', '.join(sorted(carried(info['BananaModules'])))}")
    return 0


def watch_problems(app: Path, info: dict) -> list[str]:
    watches = list((app / "Watch").glob("*.app"))
    if len(watches) != 1:
        return ["TestFlight requires one embedded Watch app"]
    widgets = list((watches[0] / "PlugIns").glob("*.appex"))
    if len(widgets) != 1:
        return ["TestFlight requires one embedded Watch widget"]
    companion = info.get("CFBundleIdentifier")
    versions = {key: info.get(key) for key in ("CFBundleVersion", "CFBundleShortVersionString")}
    if not companion or not all(versions.values()):
        return ["Missing companion app identity or version"]
    shared = dict(versions, BananaWatchCalendarGroup=companion + ".beta.watch.calendar")
    watch_id = companion + ".watchkitapp"
    problems = []
    for component, path, expected in (
        ("Watch app", watches[0], dict(shared, CFBundleIdentifier=watch_id, WKCompanionAppBundleIdentifier=companion)),
        ("Watch widget", widgets[0], dict(shared, CFBundleIdentifier=watch_id + ".watchface")),
    ):
        embedded = info_plist(path)
        for key, value in expected.items():
            if embedded.get(key) != value:
                problems.append(f"{component} {key} does not match the companion")
    return problems


def agenda_widget_problems(app: Path, info: dict, prefix: str) -> list[str]:
    primary = info["CFBundleIdentifier"]
    group = primary + ".beta.widget.agenda"
    widgets = [
        bundle for bundle in (app / "PlugIns").glob("*.appex")
        if info_plist(bundle).get("NSExtension", {}).get("NSExtensionPointIdentifier") == "com.apple.widgetkit-extension"
    ]
    if len(widgets) != 1:
        return ["TestFlight requires one embedded iOS widget extension"]
    bundle = widgets[0]
    widget = info_plist(bundle)
    expected = {key: info.get(key) for key in ("CFBundleVersion", "CFBundleShortVersionString")}
    expected.update(CFBundleIdentifier=primary + ".widget", BananaWidgetAgendaGroup=group)
    if info.get("BananaWidgetAgendaGroup") != group or any(not value or widget.get(key) != value for key, value in expected.items()):
        return ["TestFlight widget identity, agenda group or version does not match the app"]
    if not widget.get("CFBundleExecutable") or widget.get("NSExtension", {}).get("NSExtensionPointIdentifier") != "com.apple.widgetkit-extension":
        return ["TestFlight requires a WidgetKit extension"]
    signed = entitlements(executable(bundle, widget))
    if signed.get("application-identifier") != prefix + primary + ".widget" or signed.get("keychain-access-groups") != [prefix + group]:
        return ["TestFlight widget must use only the Beta agenda group"]
    return []


def notification_service_problems(app: Path, info: dict, prefix: str) -> list[str]:
    primary = info["CFBundleIdentifier"]
    app_group = "group." + primary + ".beta"
    auth_group = primary + ".beta.notification-service.auth"
    extensions = [
        bundle for bundle in (app / "PlugIns").glob("*.appex")
        if info_plist(bundle).get("NSExtension", {}).get("NSExtensionPointIdentifier") == "com.apple.usernotifications.service"
    ]
    if len(extensions) != 1:
        return ["TestFlight requires one embedded notification service extension"]
    bundle = extensions[0]
    service = info_plist(bundle)
    expected = {key: info.get(key) for key in ("CFBundleVersion", "CFBundleShortVersionString")}
    expected.update(
        CFBundleIdentifier=primary + ".notification-service",
        BananaAppGroup=app_group,
        BananaNotificationAuthGroup=auth_group,
    )
    if (info.get("BananaAppGroup") != app_group
            or info.get("BananaNotificationAuthGroup") != auth_group
            or any(not value or service.get(key) != value for key, value in expected.items())):
        return ["TestFlight notification service identity, app group or version does not match the app"]
    if not service.get("CFBundleExecutable"):
        return ["TestFlight requires a notification service executable"]
    signed = entitlements(executable(bundle, service))
    if (signed.get("application-identifier") != prefix + primary + ".notification-service"
            or signed.get("com.apple.security.application-groups") != [app_group]
            or signed.get("keychain-access-groups") != [prefix + auth_group]):
        return ["TestFlight notification service must use only the Beta app group and notification auth group"]
    return []


def check(target: Path) -> int:
    app = primary_app(target)
    info = info_plist(app)
    if info.get("BananaReleaseChannel") == OWNER_CHANNEL:
        print(f"Not for distribution: {app.name} is an owner device build")
        return 1
    setting = info.get("BananaModules")
    if setting is None:
        print(f"Not for distribution: {app.name} has no BananaModules in its Info.plist")
        return 1
    have = carried(setting)
    local_only = sorted(name for name in have if MODULES[name].get("localOnly"))
    if local_only:
        print(f"Not for distribution: {app.name} carries local-only features: {', '.join(local_only)}")
        return 1
    channel = info.get("BananaReleaseChannel")
    testflight = channel == "testflight"
    problems = testflight_problems(info, have) if testflight else []
    beta_only = sorted(name for name in have if MODULES[name].get("betaOnly"))
    if beta_only and channel != "beta" and (not testflight or problems):
        print(f"Not for distribution: {app.name} carries beta-only features: {', '.join(beta_only)}")
        for problem in problems:
            print(f"  - {problem}")
        return 1
    absent = [name for name in MODULES if name not in have]
    if channel in ("stable", "appstore"):
        refused = refused_for_app_store(have)
        if refused:
            print(f"Not for distribution: {app.name} is a {channel} build that carries {', '.join(refused)}, "
                  'which Config/Modules.json "appStore.allowedModules" does not allow')
            return 1
        primary = info.get("BananaPrimaryBundleIdentifier")
        if channel == "stable" or target.suffix == ".xcarchive" or primary or "email" in have:
            if not primary or info.get("CFBundleIdentifier") != primary:
                problems.append(f"{channel} requires the primary app identity")
            if info.get("BananaServiceHost") == BETA_SERVICE_HOST:
                problems.append(f"{channel} may not use the Beta service")

    for key in info:
        if removed("info", key, have):
            problems.append(f"Info.plist key {key}")
    for mode in info.get("UIBackgroundModes", []):
        if removed("backgroundModes", mode, have):
            problems.append(f"background mode {mode}")
    for task in info.get("BGTaskSchedulerPermittedIdentifiers", []):
        if removed("taskIdentifiers", task, have):
            problems.append(f"background task {task}")
    for entry in info.get("CFBundleURLTypes", []):
        for scheme in entry.get("CFBundleURLSchemes", []):
            if removed("urlSchemes", scheme, have):
                problems.append(f"URL scheme {scheme}")

    for service in info.get("NSBonjourServices", []):
        if removed("bonjourServices", service, have):
            problems.append(f"Bonjour service {service}")
    for name in absent:
        for reword in MODULES[name].get("rewords", []):
            text = info.get(reword["key"])
            if isinstance(text, str) and describes(reword, text) and "replace" not in reword and reword["text"] != text:
                problems.append(f"{reword['key']} still describes {name}: {text[:60]}")
            elif isinstance(text, str) and "replace" in reword and reword["when"] in text.lower():
                problems.append(f"{reword['key']} still describes {name}: {text[:60]}")

    binary = executable(app, info)
    signed = entitlements(binary)
    if channel in ("stable", "appstore") and (target.suffix == ".xcarchive" or "email" in have):
        resources = app / "Contents/Resources" if (app / "Contents").is_dir() else app
        if setting != "BANANA_MODULE_EMAIL" or info.get("BananaServiceHost") != "api.bananatheapp.com":
            problems.append("Production requires only Email and the production service")
        marker = resources / "banana-local-features.txt"
        if not marker.is_file() or set(marker.read_text().split()) != {"AI", "EMAIL"}:
            problems.append("Production requires the AI and Email markers only")
        manifest = resources / "PrivacyInfo.xcprivacy"
        entries = plistlib.loads(manifest.read_bytes()).get("NSPrivacyCollectedDataTypes", []) if manifest.is_file() else []
        email = [row for row in entries if row.get("NSPrivacyCollectedDataType") == "NSPrivacyCollectedDataTypeEmailsOrTextMessages"]
        if (len(email) != 1 or email[0].get("NSPrivacyCollectedDataTypeLinked") is not True
                or email[0].get("NSPrivacyCollectedDataTypeTracking") is not False
                or email[0].get("NSPrivacyCollectedDataTypePurposes") != ["NSPrivacyCollectedDataTypePurposeAppFunctionality"]):
            problems.append("Production requires the linked, non-tracking Email privacy declaration")
    if testflight and target.suffix == ".xcarchive":
        resources = app / "Contents/Resources" if (app / "Contents").is_dir() else app
        marker = resources / "banana-local-features.txt"
        if not marker.is_file() or set(marker.read_text().split()) != {"AI", "EMAIL", "WHATSAPP", "VOICE"}:
            problems.append("TestFlight missing Beta feature markers")
        if not (resources / "wacli-LICENSE").is_file():
            problems.append("TestFlight missing WhatsApp license")
        if resources != app:
            problems.append("Mac Beta ships by direct download")
        else:
            problems.extend(watch_problems(app, info))
        prefix = signed.get("application-identifier", "").removesuffix(info.get("CFBundleIdentifier", ""))
        beta_group = prefix + info.get("CFBundleIdentifier", "") + ".beta"
        expected_app_group = "group." + info.get("CFBundleIdentifier", "") + ".beta"
        expected_keychain_groups = [
            beta_group,
            beta_group + ".widget.agenda",
            beta_group + ".notification-service.auth",
        ]
        if not prefix.endswith(".") or signed.get("keychain-access-groups") != expected_keychain_groups:
            problems.append("TestFlight requires only the Beta app, agenda and notification auth keychain groups")
        elif signed.get("com.apple.security.application-groups") != [expected_app_group]:
            problems.append("TestFlight requires only the Beta app group")
        elif resources == app:
            problems.extend(agenda_widget_problems(app, info, prefix))
            problems.extend(notification_service_problems(app, info, prefix))
        if signed.get("com.apple.developer.icloud-container-identifiers") != [info.get("BananaCloudContainer")]:
            problems.append("TestFlight requires the Beta cloud entitlement alone")
    for key in signed:
        if removed("entitlements", key, have):
            problems.append(f"entitlement {key}")
    linked = subprocess.run(["otool", "-L", str(binary)], capture_output=True, text=True).stdout
    frameworks = set(re.findall(r"/([A-Za-z0-9]+)\.framework/", linked))
    for framework in sorted(frameworks):
        if removed("frameworks", framework, have):
            problems.append(f"linked framework {framework}")

    for path in app.rglob("*"):
        if testflight and path.name == "Sparkle.framework":
            problems.append("TestFlight must not carry Sparkle")
        if removed("resources", path.name, have):
            problems.append(f"bundled file {path.relative_to(app)}")
    for manifest in (app / "PrivacyInfo.xcprivacy", app / "Contents/Resources/PrivacyInfo.xcprivacy"):
        if manifest.exists():
            problems += privacy_problems(plistlib.loads(manifest.read_bytes()), have)
    for folder, modules in MAP["embeds"].items():
        if not set(modules) & have and (app / folder).exists():
            problems.append(f"embedded {folder} (serves {', '.join(modules)})")

    markers = {marker: name for name in absent for marker in MODULES[name].get("markers", [])}
    files = list(macho_files(app))
    for path in files:
        data = path.read_bytes()
        for marker, name in markers.items():
            if marker.encode() in data:
                problems.append(f"{name} marker \"{marker}\" in {path.relative_to(app)}")

    if problems:
        print(f"Not for distribution: {app.name} leaves out {', '.join(absent) or 'nothing'} but carries:")
        for problem in problems:
            print(f"  - {problem}")
        return 1
    print(f"OK: {app.name} carries {', '.join(sorted(have)) or 'no module'}; nothing of "
          f"{', '.join(absent) or 'no other module'} in {len(files)} executable(s)")
    return 0


def main(argv: list[str]) -> int:
    if len(argv) == 3 and argv[1] == "testflight-target":
        if testflight_target(argv[2], os.environ):
            return 0
        print("TestFlight requires the iOS Beta target with the primary identity, Beta features and Beta service", file=sys.stderr)
        return 1
    if len(argv) >= 2 and argv[1] == "generate":
        generate()
        return 0
    if len(argv) == 3 and argv[1] == "check":
        return check(Path(argv[2]))
    if len(argv) == 3 and argv[1] == "owner-device":
        return owner_device(Path(argv[2]))
    print(__doc__)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv))
