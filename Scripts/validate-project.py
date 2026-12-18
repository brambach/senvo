#!/usr/bin/env python3
"""Static checks for the shareable Senvo source tree. Run before adding Local.xcconfig."""
import json
import os
from pathlib import Path
import plistlib
import re
import struct
import sys
import xml.etree.ElementTree as ET

ROOT = Path(__file__).resolve().parents[1]
PROJECT = ROOT / "Senvo.xcodeproj"


def require(ok, message):
    if not ok:
        raise SystemExit("Senvo validation failed: " + message)


def read_project():
    # Read the subset of OpenStep plist syntax used here, without Apple's plutil.
    raw = (PROJECT / "project.pbxproj").read_text(encoding="utf-8")
    tokens = re.findall(r'//[^\n]*|/\*.*?\*/|"(?:\\.|[^"\\])*"|[{}()=;,]|[^\s{}()=;,"]+', raw, re.S)
    stack = [t for t in reversed(tokens) if not t.startswith(("//", "/*"))]

    def expect(t):
        require(stack.pop() == t, "Malformed project.pbxproj")

    def value():
        t = stack.pop()
        if t == "{":
            result = {}
            while stack[-1] != "}":
                key = value()
                require(key not in result, "Duplicate key in project.pbxproj")
                expect("=")
                result[key] = value()
                expect(";")
            stack.pop()
            return result
        if t == "(":
            entries = []
            while stack[-1] != ")":
                entries.append(value())
                if stack[-1] != ")":
                    expect(",")
            stack.pop()
            return entries
        return json.loads(t) if t.startswith('"') else t

    project = value()
    require(not stack, "Unexpected trailing content in project.pbxproj")
    return project["objects"], project["rootObject"]


def target():
    objects, root = read_project()
    project = objects[root]
    target_id, ui_id = project["targets"]
    ui = objects[ui_id]
    require(ui["name"] == "SenvoUITests" and ui["isa"] == "PBXNativeTarget"
            and objects[ui["productReference"]]["path"] == "SenvoUITests.xctest",
            "Missing native UI tests")
    require({objects[key]["path"] for key in ui["fileSystemSynchronizedGroups"]} == {"UITests"}
            and (ROOT / "UITests/SenvoUITests.swift").is_file(), "Missing UI test sources")
    for key in objects[ui["buildConfigurationList"]]["buildConfigurations"]:
        require(objects[key]["buildSettings"]["TEST_TARGET_NAME"] == "Senvo", "Wrong UI test host")
    app = objects[target_id]
    require(app["isa"] == "PBXNativeTarget" and app["name"] == "Senvo"
            and objects[app["productReference"]]["path"] == "Senvo.app", "Missing Senvo app target")
    phases = {objects[k]["isa"] for k in app["buildPhases"]}
    require({"PBXSourcesBuildPhase", "PBXResourcesBuildPhase"} <= phases, "Missing sources or resources phase")
    children = objects[project["mainGroup"]]["children"]
    groups = app["fileSystemSynchronizedGroups"]
    require(set(groups) <= set(children) and {objects[k]["path"] for k in groups} == {"App", "Sources/SenvoCore"},
            "Expected App and Sources/SenvoCore on the target and in the main group")
    for key in groups:
        group = objects[key]
        require(group["isa"] == "PBXFileSystemSynchronizedRootGroup" and not group.get("exceptions"),
                "Source folders must be synchronized without exclusions")
    config, = [objects[k] for k in children if objects[k].get("path") == "Config"]
    configs = [objects[k] for k in objects[app["buildConfigurationList"]]["buildConfigurations"]]
    require({c["name"] for c in configs} == {"Debug", "Release"}, "Expected Debug and Release")
    for c in configs:
        key = c["baseConfigurationReference"]
        require(key in config["children"] and objects[key]["path"] == "Senvo.xcconfig" and not c["buildSettings"],
                "Target settings must come from Config/Senvo.xcconfig")

    scheme = ET.parse(PROJECT / "xcshareddata/xcschemes/Senvo.xcscheme")
    tests = scheme.find("TestAction/Testables/TestableReference/BuildableReference")
    require(tests is not None and tests.get("BlueprintIdentifier") == ui_id, "Missing UI tests in shared scheme")
    for action in ("Build", "Launch", "Profile"):
        ref = scheme.find(action + "Action//BuildableReference")
        require(ref is not None and ref.get("BlueprintIdentifier") == target_id
                and ref.get("BuildableName") == "Senvo.app" and ref.get("ReferencedContainer") == "container:Senvo.xcodeproj",
                "Broken shared scheme reference for " + action)
    for action in ("Launch", "Test", "Analyze", "Profile", "Archive"):
        expected = "Release" if action in ("Profile", "Archive") else "Debug"
        require(scheme.find(action + "Action").get("buildConfiguration") == expected, "Broken scheme action " + action)


def config():
    text = (ROOT / "Config/Senvo.xcconfig").read_text(encoding="utf-8")
    example = (ROOT / "Config/Local.example.xcconfig").read_text(encoding="utf-8")
    require(all(not line.strip() or line.lstrip().startswith("//") for line in example.splitlines()),
            "Leave all local override examples commented")
    settings = dict(re.findall(r"^(\w+(?:\[sdk=macosx\*\])?)[ \t]*=[ \t]*(.*)$", text, re.M))
    for key, expected in {
        "SENVO_GOOGLE_CLIENT_ID": "org.senvo.unconfigured", "SENVO_GOOGLE_URL_SCHEME": "org.senvo.unconfigured",
        "MACOSX_DEPLOYMENT_TARGET": "26.0", "IPHONEOS_DEPLOYMENT_TARGET": "26.0",
        "ASSETCATALOG_COMPILER_APPICON_NAME": "AppIcon", "ASSETCATALOG_COMPILER_GLOBAL_ACCENT_COLOR_NAME": "AccentColor",
        "INFOPLIST_FILE": "Config/Info.plist", "CODE_SIGN_ENTITLEMENTS[sdk=macosx*]": "Config/Senvo.entitlements",
    }.items():
        require(settings.get(key) == expected, "Unexpected setting for " + key)
    info = plistlib.loads((ROOT / "Config/Info.plist").read_bytes())
    for key in ("NSMicrophoneUsageDescription", "NSSpeechRecognitionUsageDescription", "CFBundleExecutable",
                "CFBundleIdentifier", "CFBundleShortVersionString", "CFBundleVersion"):
        require(info.get(key, "").strip(), "Missing plist value for " + key)
    url, = info["CFBundleURLTypes"]
    require(info["SenvoGoogleClientID"] == "$(SENVO_GOOGLE_CLIENT_ID)" and url["CFBundleURLName"] == "Google"
            and url["CFBundleURLSchemes"] == ["$(SENVO_GOOGLE_URL_SCHEME)"], "Unexpected OAuth configuration")
    entitlements = plistlib.loads((ROOT / "Config/Senvo.entitlements").read_bytes())
    for key in ("app-sandbox", "network.client", "network.server", "device.audio-input", "files.user-selected.read-write"):
        require(entitlements.get("com.apple.security." + key) is True, "Missing entitlement " + key)


def assets():
    catalog = ROOT / "App/Assets.xcassets"
    icons = catalog / "AppIcon.appiconset"

    def contents(folder):
        data = json.loads((folder / "Contents.json").read_bytes())
        require(data["info"]["version"] == 1, "Invalid asset set " + folder.name)
        return data

    contents(catalog)
    require(contents(catalog / "AccentColor.colorset")["colors"], "Missing accent color")
    slots = {("mac", None, f"{n}x{n}", s) for n in (16, 32, 128, 256, 512) for s in ("1x", "2x")}
    slots.add(("universal", "ios", "1024x1024", "1x"))
    for item in contents(icons)["images"]:
        scale = item.get("scale", "1x")
        slot = (item["idiom"], item.get("platform"), item["size"], scale)
        require(slot in slots, "Duplicate or unexpected icon slot")
        slots.remove(slot)
        name = item["filename"]
        require(Path(name).name == name and name.endswith(".png"), "Invalid icon filename")
        data = (icons / name).read_bytes()
        size = int(item["size"].split("x")[0]) * int(scale[0])
        require(data.startswith(b"\x89PNG\r\n\x1a\n\0\0\0\rIHDR") and data.endswith(b"IEND\xaeB\x60\x82")
                and struct.unpack(">II", data[16:24]) == (size, size), f"Expected a {size}px square PNG for {name}")
        if item.get("platform") == "ios":
            require(data[25] == 2 and b"tRNS" not in data, "iOS icon must be opaque RGB")
    require(not slots, "Missing app icon sizes")


def files():
    required = {"Scripts/check-apple.sh", "Scripts/benchmark.sh", "Scripts/SessionChecks/run.sh"}
    for group, units in {
        "App": "Art Composer Conversation GoogleAuth Inbox LocalSpeech LocalWriter Panels Preferences "
               "ProviderHub ProviderLoopback ProviderSettings SenvoApp Session StyleEditor",
        "Sources/SenvoCore": "Desk GmailClient GmailMIME GoogleOAuth LocalSession Mail ProviderOAuth "
                             "ProviderWire Rules SampleMail Storage Style",
    }.items():
        required.update(f"{group}/{unit}.swift" for unit in units.split())
    # A packaging guard for known credential formats, not a general secret scanner.
    private = re.compile(r"(?i)(?:\.env(?:\..*)?|local\.xcconfig|GoogleService-Info.*\.plist|"
                         r"(?:credentials|client_secret.*|tokens?)\.json|.*\.(?:p8|p12|pem|mobileprovision))$")
    secret = re.compile(rb"\b(?:sk-|AIza|GOCSPX-|ya29\.)[\w.-]{20,}|[\w-]+\.apps\.googleusercontent\.com")
    count = 0
    for folder, dirs, names in os.walk(ROOT):
        dirs[:] = [d for d in dirs if d not in (".build", ".git", ".swiftpm", "DerivedData", "xcuserdata")]
        for name in names:
            path = Path(folder) / name
            rel = path.relative_to(ROOT).as_posix()
            required.discard(rel)
            require(not private.fullmatch(name), "Remove private configuration file " + rel)
            if name.endswith(".xcconfig"):
                require(rel in {"Config/Senvo.xcconfig", "Config/Local.example.xcconfig"}, "Extra config " + rel)
            if name.endswith(".sh"):
                # The optional brand renderer is documented as “sh Docs/Brand/render.sh”.
                mode = 0o400 if rel == "Docs/Brand/render.sh" else 0o500
                require(path.stat().st_mode & mode == mode, "Incorrect permissions on " + rel)
            if rel.startswith(("App/", "Sources/SenvoCore/")) and name.endswith(".swift"):
                require(path.stat().st_size > 0 and not name.endswith("Tests.swift"), "Unexpected source " + rel)
                count += 1
            if rel.startswith(("App/", "Sources/", "Config/", "Senvo.xcodeproj/")) and path.suffix != ".png":
                require(not secret.search(path.read_bytes()), "Possible embedded credential in " + rel)
    require(not required, "Missing files: " + ", ".join(sorted(required)))
    return count


if __name__ == "__main__":
    try:
        count = files()
        target()
        config()
        assets()
    except (OSError, KeyError, ValueError, IndexError, TypeError, AttributeError, ET.ParseError,
            plistlib.InvalidFileException, struct.error) as exc:
        sys.exit(f"Senvo validation failed ({type(exc).__name__}). Check the project, scheme, plists and assets.")
    print(f"Senvo static checks passed ({count} target Swift files, shared scheme, configuration, assets and scripts).")
