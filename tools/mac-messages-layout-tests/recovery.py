import json
import os
import plistlib
import shlex
import subprocess
import sys
import tempfile
import uuid
from pathlib import Path


def fixture_response(payload):
    return shlex.quote(json.dumps({"success": True, "data": payload}))


def make_helper(path, stage):
    chat = "123@g.us"
    sender = "456@lid"
    row = dict(ChatJID=chat, MsgID="empty", SenderJID=sender, SenderName="", FromMe=False,
              Text="", DisplayText="(message)", MediaType="", DeletedForMe=False, Revoked=False)
    original = fixture_response(dict(messages=[row], page={}))
    delivered = fixture_response(dict(messages=[dict(row, Text="Recovered text", DisplayText="Recovered text")], page={}))
    warning = shlex.quote(json.dumps(dict(event="warning", data=dict(code="undecryptable_message",
        chat_jid=chat, msg_id="empty", fail_mode="show", is_unavailable=True, recovery="requested"))))
    commands = {
        "chats list": [dict(jid=chat, kind="group", name="Design group", unread=True, archived=False,
                            last_message_ts="2026-01-01T00:00:00Z")],
        "contacts search": [dict(jid=sender, name="Noor Haddad", system_name="", alias="")],
        "contacts resolve": [], "groups list": [], "auth status": dict(linked_jid="100@s.whatsapp.net"),
        "messages changes": dict(next_checkpoint="1", changes=[]),
    }
    read = shlex.quote(str(stage / "marked-read"))
    read_chats = fixture_response([dict(commands["chats list"][0], unread=False)])
    unread_chats = fixture_response(commands["chats list"])
    lines = [
        "#!/bin/sh", 'case " $* " in',
        f'*" chats mark-read --chat {chat} --through-message-id empty "*) touch {read}; echo {fixture_response(dict(ok=True, action="mark-read", chat=chat))} ;;',
        f'*" chats list "*" --unread "*) if test -f {read}; then echo {fixture_response([])}; else echo {unread_chats}; fi ;;',
        f'*" chats list "*) if test -f {read}; then echo {read_chats}; else echo {unread_chats}; fi ;;',
        f'''*" sync "*) echo '{{"event":"connected"}}' >&2; echo {warning} >&2; exec sleep 60 ;;''',
        f'''*" --since "*) test ! -f {shlex.quote(str(stage / "invalidate-checkpoint"))} || exit 2; echo {fixture_response(commands["messages changes"])} ;;''',
        f'''*" messages list "*) if test -f {shlex.quote(str(stage / "delivered"))}; then echo {delivered}; else echo {original}; fi ;;''',
    ]
    lines.extend(f'*" {command} "*) echo {fixture_response(data)} ;;' for command, data in commands.items())
    path.write_text("\n".join([*lines, "*) exit 2 ;;", "esac", ""]))
    path.chmod(0o755)


def run(derived, log):
    root = Path(__file__).resolve().parents[2]
    products = derived / "Build/Products/Debug"
    app = products / "Banana Local Beta.app/Contents"
    flags = shlex.split(next(line for line in log.read_text().splitlines()
                             if "builtin-SwiftDriver --" in line and " -module-name Banana_Local_Beta " in line))
    imports = [arg for index, flag in enumerate(flags[:-1]) if flag in {"-I", "-F", "-sdk", "-target", "-Xcc"}
               for arg in flags[index:index + 2]]
    account = str(uuid.uuid4())
    store = Path.home() / "Library/Application Support/WhatsApp" / account
    with tempfile.TemporaryDirectory() as tmp:
        stage = Path(tmp)
        contents = stage / "Review.app/Contents"
        executable = contents / "MacOS/Review"
        executable.parent.mkdir(parents=True)
        helper = contents / "Helpers/wacli"
        helper.parent.mkdir()
        make_helper(helper, stage)
        (contents / "Info.plist").write_bytes(plistlib.dumps(dict(CFBundleExecutable="Review", CFBundlePackageType="APPL",
            CFBundleIdentifier="org.example.banana-recovery-fixture")))
        subprocess.run([root / "tools/agents/xcode-lock.sh", "-l", "build", "--", "swiftc", "-parse-as-library",
            *imports, "-I", products, Path(__file__).with_name("RecoveryFixture.swift"),
            app / "MacOS/Banana Local Beta.debug.dylib", "-Xlinker", "-rpath", "-Xlinker", app / "MacOS",
            "-Xlinker", "-rpath", "-Xlinker", app / "Frameworks", "-o", executable], check=True)
        try:
            subprocess.run([executable, "--mail-fresh"], env=dict(os.environ, FIXTURE_ACCOUNT=account,
                           FIXTURE_STAGE=str(stage)), check=True, timeout=45)
        finally:
            if store.is_dir() and not any(store.iterdir()):
                store.rmdir()


if __name__ == "__main__":
    if len(sys.argv) != 3:
        sys.exit("Usage: recovery.py <local-beta-derived-data> <local-beta-build-log>")
    run(Path(sys.argv[1]).resolve(), Path(sys.argv[2]))
