"""Exercise the local helper's poll CLI against an isolated sync owner."""
import argparse
import fcntl
import json
import os
from pathlib import Path
import socket
import subprocess
import tempfile


def verify(helper, store, listener, options):
    arguments = ["--option=" + option for option in options] or ["--retract"]
    command = [helper, "--store", str(store), "--json", "--timeout", "4s",
               "poll", "vote", "--to", "1@g.us", "--id", "poll", *arguments]
    with subprocess.Popen(command, stdout=subprocess.PIPE, stderr=subprocess.PIPE) as process:
        conn, _ = listener.accept()
        with conn, conn.makefile("rb") as reader:
            request = json.loads(reader.readline())
            assert request["kind"] == "poll_vote"
            assert request["to"] == "1@g.us" and request["id"] == "poll"
            assert request.get("options", []) == options
            assert request.get("retract_vote", False) == (not options)
            response = dict(ok=True, sent=True, to="1@g.us", id="receipt", target="poll", selected=options)
            conn.sendall(json.dumps(response).encode() + b"\n")
        output, error = process.communicate(timeout=5)
        assert process.returncode == 0, error.decode()
        receipt = json.loads(output)["data"]
        assert receipt["sent"] and receipt["target"] == "poll"
        assert (receipt.get("selected") or []) == options


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("helper", type=Path)
    helper = parser.parse_args().helper.resolve()
    with tempfile.TemporaryDirectory(dir="/tmp") as directory:
        store = Path(directory)
        with (store / "LOCK").open("w") as lock, socket.socket(socket.AF_UNIX) as listener:
            fcntl.flock(lock, fcntl.LOCK_EX)
            endpoint = str(store / ".send.sock")
            listener.bind(endpoint)
            os.chmod(endpoint, 0o600)
            listener.settimeout(5)
            listener.listen(1)
            for options in [["Tuesday"], ["Tuesday", "Friday"], ["Friday"], []]:
                verify(helper, store, listener, options)
    print("Single, multiple, changed and retracted ballots passed through the installed helper.")


if __name__ == "__main__":
    main()
