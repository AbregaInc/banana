#!/usr/bin/env python3
"""List public app and Beta TestFlight builds and recent uploads in App Store Connect.

    python3 tools/asc-builds.py
"""
import json
import os
from pathlib import Path
import re
import sys
import time
import urllib.error
import urllib.parse
import urllib.request


def _config(name):
    directory = Path(__file__).resolve().parents[1] / "Config"
    for file in ("Local.xcconfig", "Base.xcconfig"):
        path = directory / file
        if path.exists():
            match = re.search(rf"^{name}\s*=\s*(\S+)", path.read_text(), re.M)
            if match:
                return match.group(1)
    raise SystemExit(f"{name} is not set in Config/")


def _release(name):
    if name in os.environ:
        return os.environ[name]
    path = Path.home() / ".config/banana/release.env"
    match = re.search(rf"^(?:export\s+)?{name}=(\S+)", path.read_text() if path.exists() else "", re.M)
    if not match:
        raise SystemExit(f"set {name} (see tools/config.sh)")
    return match.group(1)


BUNDLE_ID = _config("BANANA_BUNDLE_ID")
RELEASES = Path(__file__).resolve().parents[1] / "private" / "releases"


def token():
    import jwt
    key_id = _release("ASC_KEY_ID")
    issuer = _release("ASC_ISSUER_ID")
    path = Path(os.environ.get("ASC_KEY_PATH", f"~/.appstoreconnect/private_keys/AuthKey_{key_id}.p8"))
    now = int(time.time())
    return jwt.encode({"iss": issuer, "iat": now, "exp": now + 900, "aud": "appstoreconnect-v1"},
                      path.expanduser().read_bytes(), algorithm="ES256", headers={"kid": key_id})


def get(path, **params):
    url = "https://api.appstoreconnect.apple.com" + path
    if params:
        url += "?" + urllib.parse.urlencode(params)
    request = urllib.request.Request(url, headers={"Authorization": "Bearer " + token()})
    try:
        with urllib.request.urlopen(request, timeout=30) as response:
            return json.load(response)
    except urllib.error.HTTPError as error:
        return {"error": error.code, "body": error.read().decode()[:600]}


def fetch(path, **params):
    result = get(path, **params)
    if "error" in result:
        raise ValueError(f"App Store Connect returned {result['error']} on {path}: {result.get('body', '')[:400]}")
    if not isinstance(result.get("data"), list):
        raise ValueError(f"Unexpected App Store Connect response on {path}")
    return result


def app_for_bundle(bundle_id=BUNDLE_ID):
    matches = fetch("/v1/apps", **{"filter[bundleId]": bundle_id, "fields[apps]": "name,bundleId"})["data"]
    if not matches:
        raise ValueError("No primary app record in App Store Connect")
    if len(matches) != 1 or matches[0]["attributes"]["bundleId"] != bundle_id:
        raise ValueError("Expected one exact bundle ID match in App Store Connect")
    return matches[0]["id"]


def app_builds(app, number=None):
    params = {"filter[app]": app, "sort": "-uploadedDate", "limit": "200", "include": "preReleaseVersion",
              "fields[builds]": "version,uploadedDate,processingState,expired,preReleaseVersion",
              "fields[preReleaseVersions]": "version,platform"}
    if number is not None:
        params["filter[version]"] = number
        params["fields[builds]"] += ",app"
        params["include"] += ",app"
    builds = []
    while True:
        result = fetch("/v1/builds", **params)
        versions = {item["id"]: item["attributes"] for item in result.get("included", [])
                    if item["type"] == "preReleaseVersions"}
        for build in result["data"]:
            attrs = build["attributes"]
            links = build.get("relationships") or {}
            release_id = (links.get("preReleaseVersion", {}).get("data") or {}).get("id")
            version = versions.get(release_id, {})
            if number is not None:
                owner = (links.get("app", {}).get("data") or {}).get("id")
                if owner != app or attrs["version"] != number:
                    raise ValueError("Returned build does not match the requested app and build number")
            builds.append({"id": build["id"], "number": attrs["version"], "version": version.get("version"),
                           "platform": version.get("platform"), "expired": attrs["expired"],
                           "state": attrs["processingState"], "date": attrs.get("uploadedDate") or ""})
        next_page = result.get("links", {}).get("next")
        if not next_page:
            return builds
        query = urllib.parse.parse_qs(urllib.parse.urlsplit(next_page).query)
        cursor = query.get("cursor", [None])[0]
        if not cursor or cursor == params.get("cursor"):
            raise ValueError("Invalid App Store Connect builds cursor")
        params["cursor"] = cursor


def build_numbers(builds):
    return [int(build["number"]) for build in builds if str(build["number"]).isdigit()]


def uploaded_build_numbers():
    return build_numbers(app_builds(app_for_bundle()))


def require_ios_upload(number, channel, version=None, revision=None):
    if not re.fullmatch(r"[1-9][0-9]*", number) or channel not in ("appstore", "testflight"):
        raise ValueError("Expected an iOS App Store or TestFlight build number")
    release, environment = ("beta", "beta") if channel == "testflight" else ("stable", "production")
    path = RELEASES / f"{release}-{number}" / "ios-upload.json"
    if not path.is_file():
        raise ValueError(f"Missing iOS {channel} upload receipt for build {number}")
    receipt = json.loads(path.read_text())
    expected = dict(action="upload", platform="ios", channel=channel, build=number, bundle=BUNDLE_ID, environment=environment)
    if version is not None:
        expected["version"] = version
    if revision is not None:
        expected["revision"] = revision
    if (not isinstance(receipt, dict) or any(receipt.get(k) != v for k, v in expected.items())
            or not re.fullmatch(r"[0-9a-f]{40}", str(receipt.get("revision", "")))
            or not re.fullmatch(r"[0-9]+(?:[.][0-9]+){1,2}", str(receipt.get("version", "")))):
        raise ValueError(f"Wrong iOS {channel} upload receipt for build {number}")
    return receipt


def show_builds(label, builds, count):
    for build in builds[:count]:
        print(f"  {label} {build['platform'] or '?':6} {build['version'] or '?':7} build {build['number']:5} "
              f"{build['date'][:10]}  {build['state']}" + (" expired" if build["expired"] else ""))


def main():
    try:
        app = app_for_bundle()
        label = "Primary"
        show_builds(label, app_builds(app), 12)
        uploads = fetch(f"/v1/apps/{app}/buildUploads", limit="6")
        print(f"  {label} latest uploads:")
        for upload in uploads["data"]:
            attrs = upload["attributes"]
            state = attrs.get("state") or {}
            date = attrs.get("uploadedDate") or attrs.get("createdDate") or ""
            print(f"  {attrs.get('platform', '?'):8} {attrs.get('cfBundleShortVersionString', '?')} "
                  f"({attrs.get('cfBundleVersion', '?')})  {date[:16]}  {state.get('state')}")
            for kind in ("errors", "warnings"):
                for issue in state.get(kind, []):
                    print(f"      {kind[:-1]} {issue.get('code')}: {(issue.get('description') or '')[:230]}")
    except (ValueError, KeyError, OSError) as error:
        print(f"  Primary unavailable: {error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
