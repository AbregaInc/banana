import os
from pathlib import Path
import plistlib
import shutil
import subprocess


def install():
    os.umask(0o077)
    home = Path.home()
    source = Path(__file__).resolve().parent
    root = Path(subprocess.check_output(["git", "-C", source, "rev-parse", "--path-format=absolute",
                                         "--git-common-dir"], text=True).strip()).parent
    dest = home / ".config/banana-agents"
    dest.mkdir(parents=True, exist_ok=True)
    for name in ("storage.py", "xcode-lock.sh"):
        temporary = dest / (name + ".new")
        shutil.copy(source / name, temporary)
        temporary.replace(dest / name)
    label = "local.banana.storage"
    plist = home / "Library/LaunchAgents" / (label + ".plist")
    plist.parent.mkdir(parents=True, exist_ok=True)
    log = home / "Library/Logs/Banana/storage.log"
    log.parent.mkdir(parents=True, exist_ok=True)
    log.touch(mode=0o600)
    log.chmod(0o600)
    config = {
        "Label": label,
        "ProgramArguments": [str(dest / "xcode-lock.sh"), "-l", "build", "/usr/bin/python3",
                             str(dest / "storage.py"), "--root", str(root), "--pressure"],
        "WorkingDirectory": str(dest),
        "StartCalendarInterval": {"Minute": 15},
        "ProcessType": "Background",
        "StandardOutPath": str(log),
        "StandardErrorPath": str(log),
    }
    temporary = plist.with_suffix(".new")
    temporary.write_bytes(plistlib.dumps(config))
    temporary.replace(plist)
    domain = f"gui/{os.getuid()}"
    service = f"{domain}/{label}"
    if subprocess.run(["launchctl", "print", service], capture_output=True).returncode == 0:
        subprocess.run(["launchctl", "bootout", service], check=True)
    subprocess.run(["launchctl", "bootstrap", domain, plist], check=True)
    print("Installed", service, "for", root, "logging to", log)


if __name__ == "__main__":
    install()
