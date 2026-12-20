#!/bin/bash
# Prove Steam is disabled in the WolkaraForever product: no Steam Cloud in the
# product shell/app project, no Steam download/profile path, and packaging
# refuses Steam profiles while shipping only the Forever profile.
set -euo pipefail
cd "$(dirname "$0")/../.."
WOLKARA_PREPARE_REUSE=1 wolkaraforever/tools/prepare.sh > /dev/null
python3 - <<'PY'
from pathlib import Path
import json, re, subprocess, tempfile

def check(condition, message):
    if not condition:
        raise SystemExit("FAIL: " + message)
    print("PASS: " + message)

root = Path(".")
shell = (root / "wolkaraforever/Shell/main.m").read_text()
for token in ("TKSteamCloudCoordinator", "SteamCloudCoordinator",
              "--steam-cloud-sync=", "FlushSteamCloud", "pendingSteamCloud",
              "shell.cloudSync", "shell.cloudFailed"):
    check(token not in shell, f"product shell has no {token}")
check("NonSteamProfiles" in shell and 'profile[@"steamCloud"]' in shell,
      "product shell drops Steam profiles when opening the library")
for language in ("en", "de", "fr"):
    strings = (root / f"wolkaraforever/Shell/{language}.lproj/Localizable.strings").read_text()
    check("shell.cloudSync" not in strings and "shell.cloudFailed" not in strings
          and "steam" not in strings.lower(),
          f"{language} localization has no Steam Cloud strings")
bad = []
source_files = [p for p in (root / "wolkaraforever").rglob("*")
                if p.is_file() and p.suffix in (".m", ".h", ".c", ".swift")
                and p.name != "main.m"]
for path in source_files:
    text = path.read_text(errors="ignore")
    if "SteamCloudCoordinator" in text or "TKSteamCloudCoordinator" in text:
        bad.append(str(path))
check(not bad, f"{len(source_files)} product source files have no Steam Cloud integration")

prepared = root / "build/platform"
main = (prepared / "launcher/App/main.m").read_text()
check("SteamCloudCoordinator" not in main and "--steam-cloud-sync=" not in main,
      "prepared app main is the Steam-free product overlay")
check("NonSteamProfiles" in main, "prepared app main filters Steam profiles")
pbx = (prepared / "Tolkara.xcodeproj/project.pbxproj").read_text()
check("SteamCloud" not in pbx, "generated app project excludes launcher/Cloud")
check("TOLKARA_DISABLE_STEAM=1" in pbx,
      "generated app project defines TOLKARA_DISABLE_STEAM=1")
for name in ("launcher/App/AppLibrary.m", "launcher/Download/GameDownload.m",
             "launcher/App/LibraryViewController.m"):
    check("TOLKARA_DISABLE_STEAM" in (prepared / name).read_text(),
          f"prepared {name} carries the Steam-disable guards")
packer = (prepared / "tools/build_emulated_guest.sh").read_text()
check("reject_steam_profile" in packer and
      'PROFILE="$ROOT/profiles/wow-forever/profile.json"' in packer,
      "guest packaging ships only the Forever profile and rejects Steam profiles")

product_profiles = sorted((root / "profiles").glob("*/profile.json"))
check(bool(product_profiles), "product profiles are present")
for path in product_profiles:
    profile = json.loads(path.read_text())
    download = profile.get("download")
    check("steamCloud" not in profile and
          not (isinstance(download, dict) and download.get("service") == "steam"),
          f"{path} has no Steam Cloud or Steam download configuration")

match = re.search(r"(?ms)^reject_steam_profile\(\) \{\n.*?^\}\n", packer)
check(match is not None, "prepared packaging keeps the Steam profile guard")
with tempfile.TemporaryDirectory() as temp:
    guard = Path(temp) / "guard.sh"
    guard.write_text(match.group(0))
    good = Path(temp) / "good.json"
    bad_cloud = Path(temp) / "cloud.json"
    bad_download = Path(temp) / "download.json"
    good.write_text(json.dumps({"id": "wow-forever", "name": "W",
                                "workingDirectory": "W", "executable": "run"}))
    bad_cloud.write_text(json.dumps({"id": "x", "name": "X", "workingDirectory": "X",
                                     "executable": "run", "steamCloud": {}}))
    bad_download.write_text(json.dumps({"id": "x", "name": "X", "workingDirectory": "X",
                                        "executable": "run",
                                        "download": {"service": "steam"}}))
    command = ['bash', '-c', 'set -e; source "$1"; reject_steam_profile "$2"',
               'guard', str(guard)]
    subprocess.run(command + [str(good)], check=True, capture_output=True, text=True)
    for rejected in (bad_cloud, bad_download):
        result = subprocess.run(command + [str(rejected)], capture_output=True, text=True)
        check(result.returncode != 0 and              "Steam profiles are not part of WolkaraForever" in result.stderr,
              f"packaging guard refuses {rejected.name}")
PY
echo 'STEAM DISABLED PASS: no Steam Cloud, Steam download or Steam profile is exposed by the product'
