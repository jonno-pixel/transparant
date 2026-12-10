"""Sign a copy of the saved archive using the installed App Store profile."""

import datetime
import hashlib
from pathlib import Path
import plistlib
import re
import shutil
import subprocess
import sys
import zipfile


def load_plist(path):
    with path.open("rb") as file:
        return plistlib.load(file)


def save_plist(path, value):
    with path.open("wb") as file:
        plistlib.dump(value, file)


def verify_archived_app(app, unsigned_ipa):
    root = "Payload/Turnline.app/"
    with zipfile.ZipFile(unsigned_ipa) as ipa:
        members = [entry.filename for entry in ipa.infolist() if not entry.is_dir()]
        files = {path.relative_to(app).as_posix(): path for path in app.rglob("*") if path.is_file()}
        if len(members) != len(files) or set(members) != {root + name for name in files}:
            raise ValueError("The archived app and the saved unsigned IPA contain different files.")
        for name, path in files.items():
            if ipa.read(root + name) != path.read_bytes():
                raise ValueError(f"The archive does not match the saved unsigned IPA: {name}")


def signing_identity(profile, identities):
    certificates = {hashlib.sha1(cert).hexdigest().upper() for cert in profile.get("DeveloperCertificates", [])}
    return next(((digest, name) for digest, name in identities if digest in certificates), None)


def select_profile(bundle, team, selected, installations, identities):
    for path in installations:
        decoded = subprocess.run(["security", "cms", "-D", "-i", path], capture_output=True)
        if decoded.returncode:
            continue
        profile = plistlib.loads(decoded.stdout)
        entitlements = profile["Entitlements"]
        expiry = profile["ExpirationDate"]
        if expiry.tzinfo is None:
            expiry = expiry.replace(tzinfo=datetime.timezone.utc)
        identifier = entitlements.get("application-identifier", "")
        if (selected not in {profile.get("UUID"), profile.get("Name")} or team not in profile.get("TeamIdentifier", [])
                or identifier.partition(".")[2] != bundle or "ProvisionedDevices" in profile
                or profile.get("ProvisionsAllDevices") or entitlements.get("get-task-allow") is not False
                or expiry <= datetime.datetime.now(datetime.timezone.utc)):
            continue
        identity = signing_identity(profile, identities)
        if identity:
            return path, profile, identity
    raise ValueError(f"No installed App Store profile and matching distribution identity for {bundle}.")


def prepare(archive, unsigned_ipa, options_path, work):
    app = archive / "Products/Applications/Turnline.app"
    verify_archived_app(app, unsigned_ipa)
    bundle = load_plist(app / "Info.plist")
    identifier = bundle["CFBundleIdentifier"]
    options = load_plist(options_path)
    if options.get("method") not in {"app-store", "app-store-connect"}:
        raise ValueError("Use export options created for App Store distribution.")
    selected = options["provisioningProfiles"].get(identifier)
    team = options.get("teamID")
    if not selected or not team:
        raise ValueError("The archive bundle ID needs a matching Apple team and App Store profile.")

    text = subprocess.check_output(["security", "find-identity", "-v", "-p", "codesigning"], text=True)
    identities = re.findall(r'([A-F0-9]{40}) "(Apple Distribution: [^"\n]+|iPhone Distribution: [^"\n]+)"', text)
    profile_dirs = [Path.home() / "Library/Developer/Xcode/UserData/Provisioning Profiles",
                    Path.home() / "Library/MobileDevice/Provisioning Profiles"]
    installations = [path for folder in profile_dirs for path in sorted(folder.glob("*.mobileprovision"))]
    path, profile, (digest, name) = select_profile(identifier, team, selected, installations, identities)
    available = profile["Entitlements"]
    entitlements = {key: available[key] for key in (
        "application-identifier", "com.apple.developer.team-identifier", "get-task-allow", "beta-reports-active"
    ) if key in available}
    entitlement_path = work / "Turnline.entitlements"
    save_plist(entitlement_path, entitlements)

    shutil.copyfile(path, app / "embedded.mobileprovision")
    subprocess.run(["codesign", "--force", "--sign", digest, "--entitlements", entitlement_path,
                    "--generate-entitlement-der", app], check=True)
    subprocess.run(["codesign", "--verify", "--strict", app], check=True)

    archive_path = archive / "Info.plist"
    archive_info = load_plist(archive_path)
    archive_info.setdefault("ApplicationProperties", {}).update({
        "ApplicationPath": "Applications/Turnline.app", "Architectures": ["arm64"],
        "CFBundleIdentifier": identifier, "CFBundleShortVersionString": bundle["CFBundleShortVersionString"],
        "CFBundleVersion": bundle["CFBundleVersion"], "SigningIdentity": name, "Team": team,
    })
    save_plist(archive_path, archive_info)
    options.update(method="app-store-connect", destination="export", signingStyle="manual", signingCertificate=digest,
                   manageAppVersionAndBuildNumber=False, stripSwiftSymbols=False)
    save_plist(work / "Turnline-export.plist", options)
    print(f"Signed a copy of {identifier} build {bundle['CFBundleVersion']} for App Store export.")


if __name__ == "__main__":
    if len(sys.argv) != 5:
        sys.exit("Usage: prepare-signing.py ARCHIVE UNSIGNED_IPA EXPORT_OPTIONS WORK_DIRECTORY")
    try:
        prepare(*(Path(arg) for arg in sys.argv[1:]))
    except (ValueError, KeyError, OSError, subprocess.CalledProcessError, zipfile.BadZipFile) as error:
        sys.exit(f"Unable to prepare the saved archive: {error}")
