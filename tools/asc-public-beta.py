#!/usr/bin/env python3
"""Put a build in front of the public beta: add it to `Banana Public Beta`, set what testers and
the reviewer read, and submit it for Beta App Review. Dry run unless --apply.

    python3 tools/asc-public-beta.py 54 --what-to-test notes.txt --review-notes review.txt
    python3 tools/asc-public-beta.py 54 --what-to-test notes.txt --review-notes review.txt --apply

Optional: --description file (the beta app description on the TestFlight page) and
--privacy-url URL. iOS and macOS are separate builds with the same number; both are handled, or
one with --platform IOS / MAC_OS.

Adding a build to an outside group is what releases it to strangers once Apple approves it, so
this is a decision, not a step of an upload: the upload scripts never call it. Uses the Banana
TestFlight API key, as `asc-builds.py` does (`~/.config/banana/release.env`).
"""
import argparse, importlib.util, json, sys, urllib.error, urllib.request
from pathlib import Path

sys.dont_write_bytecode = True


_spec = importlib.util.spec_from_file_location("asc_builds", Path(__file__).with_name("asc-builds.py"))
asc = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(asc)
GROUP = "Banana Public Beta"
PLATFORMS = ("IOS", "MAC_OS")


def beta_release(number, platform):
    app = asc.app_for_bundle(asc.BETA_BUNDLE_ID)
    if not app:
        raise ValueError("Beta TestFlight needs a separate .beta app record in App Store Connect")
    groups = asc.fetch(f"/v1/apps/{app}/betaGroups", **{"fields[betaGroups]": "name,isInternalGroup", "limit": "200"})
    matches = [group for group in groups["data"] if group["attributes"]["name"] == GROUP]
    if len(matches) != 1 or matches[0]["attributes"].get("isInternalGroup") is not False:
        raise ValueError(f"Expected one external {GROUP} group on the Beta app")
    available = asc.app_builds(app, number)
    selected = []
    for requested in (platform,) if platform else PLATFORMS:
        builds = [build for build in available if build["platform"] == requested]
        if not builds:
            raise ValueError(f"Missing Beta {requested} build {number}: wait until Apple finishes processing it")
        if len(builds) != 1:
            raise ValueError(f"Expected one Beta {requested} build {number}, found {len(builds)}")
        build = builds[0]
        if build["state"] == "PROCESSING":
            raise ValueError(f"{requested} {number}: wait until Apple finishes processing it")
        if build["state"] != "VALID" or build["expired"] is not False or not build["version"]:
            raise ValueError(f"Beta {requested} build {number} must have a version, be VALID and unexpired")
        selected.append(build)
    if len({build["version"] for build in selected}) != 1:
        raise ValueError(f"Beta build {number} has different versions on iOS and macOS")
    return app, matches[0]["id"], selected


def send(method, path, body):
    req = urllib.request.Request("https://api.appstoreconnect.apple.com" + path, method=method,
                                 data=json.dumps(body).encode(),
                                 headers={"Authorization": "Bearer " + asc.token(), "Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(req, timeout=60) as r:
            raw = r.read()
            return json.loads(raw) if raw else {}
    except urllib.error.HTTPError as e:
        return {"error": e.code, "body": e.read().decode()[:800]}


def text(path):
    return Path(path).read_text(encoding="utf-8").strip() if path else None


def owner_approval():
    """The owner's word before anything is sent to Apple (tools/release/approval.py)."""
    spec = importlib.util.spec_from_file_location("approval", Path(__file__).resolve().parent / "release/approval.py")
    module = importlib.util.module_from_spec(spec); spec.loader.exec_module(module)
    return module


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("build")
    ap.add_argument("--what-to-test"); ap.add_argument("--review-notes")
    ap.add_argument("--description"); ap.add_argument("--privacy-url")
    ap.add_argument("--platform", choices=PLATFORMS)
    ap.add_argument("--no-submit", action="store_true", help="set the texts and add to the group, but don't submit for review")
    ap.add_argument("--apply", action="store_true")
    a = ap.parse_args()
    approval = owner_approval()
    if a.apply:
        approval.require("beta", a.build, bind_revision=True)
    what, notes, description = text(a.what_to_test), text(a.review_notes), text(a.description)
    if what and len(what) > 4000: sys.exit("What to Test is over Apple's 4,000 characters")
    if description and len(description) > 4000: sys.exit("The description is over Apple's 4,000 characters")
    do = a.apply
    say = (lambda s: print(s)) if do else (lambda s: print("would: " + s))
    failed = []

    def check(label, result):
        if isinstance(result, dict) and "error" in result:
            print(f"  FAILED {label}: {result['error']} {result['body'][:400]}"); failed.append(label)
        return result

    try:
        app, group, builds = beta_release(a.build, a.platform)
    except (KeyError, OSError, ValueError) as error:
        sys.exit(str(error))
    print(f"Beta TestFlight group: {GROUP}")
    for build in builds:
        print(f"build: {build['platform']} {build['version']} ({a.build})  {build['state']}")

    if description or a.privacy_url:
        locs = asc.fetch(f"/v1/apps/{app}/betaAppLocalizations", **{"fields[betaAppLocalizations]": "locale"})
        loc = next((l for l in locs.get("data", []) if l["attributes"]["locale"] == "en-US"), None)
        attributes = {}
        if description: attributes["description"] = description
        if a.privacy_url: attributes["privacyPolicyUrl"] = a.privacy_url
        say(f"set the tester page's {' and '.join(attributes)} ({len(description or '')} characters of description)")
        if not loc:
            sys.exit("Beta TestFlight has no en-US tester page")
        if do:
            check("tester page", send("PATCH", f"/v1/betaAppLocalizations/{loc['id']}",
                                      {"data": {"type": "betaAppLocalizations", "id": loc["id"], "attributes": attributes}}))

    if notes:
        say(f"set the notes for the reviewer ({len(notes)} characters)")
        if do:
            check("review notes", send("PATCH", f"/v1/betaAppReviewDetails/{app}",
                                       {"data": {"type": "betaAppReviewDetails", "id": app, "attributes": {"notes": notes}}}))

    for build in builds:
        platform, bid = build["platform"], build["id"]
        if what:
            say(f"set What to Test on {platform} {a.build} ({len(what)} characters)")
            if do:
                locs = asc.fetch(f"/v1/builds/{bid}/betaBuildLocalizations", **{"fields[betaBuildLocalizations]": "locale"})
                loc = next((l for l in locs.get("data", []) if l["attributes"]["locale"] == "en-US"), None)
                if loc:
                    check(f"What to Test {platform}", send("PATCH", f"/v1/betaBuildLocalizations/{loc['id']}",
                          {"data": {"type": "betaBuildLocalizations", "id": loc["id"], "attributes": {"whatsNew": what}}}))
                else:
                    check(f"What to Test {platform}", send("POST", "/v1/betaBuildLocalizations",
                          {"data": {"type": "betaBuildLocalizations", "attributes": {"locale": "en-US", "whatsNew": what},
                                    "relationships": {"build": {"data": {"type": "builds", "id": bid}}}}}))
        say(f"add {platform} {a.build} to {GROUP}")
        if do:
            check(f"add {platform} to the group", send("POST", f"/v1/betaGroups/{group}/relationships/builds",
                                                       {"data": [{"type": "builds", "id": bid}]}))
        if not a.no_submit:
            say(f"submit {platform} {a.build} for Beta App Review")
            if do and not failed:
                check(f"submit {platform}", send("POST", "/v1/betaAppReviewSubmissions",
                      {"data": {"type": "betaAppReviewSubmissions",
                                "relationships": {"build": {"data": {"type": "builds", "id": bid}}}}}))

    if not do:
        print("\nNothing was changed. Run again with --apply to do it.")
    elif failed:
        sys.exit("\nNot everything went through: " + ", ".join(failed))
    else:
        approval.consume("beta", a.build)
        print("\nDone. `python3 tools/asc-builds.py` shows the builds; the review's outcome comes by email.")


if __name__ == "__main__":
    main()
