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


def verify_chat_state(helper, store, listener):
    chat = "1@g.us"
    for action in ("archive", "unarchive", "mark-read", "mark-unread"):
        command = [helper, "--store", str(store), "--json", "--timeout", "4s", "chats", action, "--chat", chat]
        with subprocess.Popen(command, stdout=subprocess.PIPE, stderr=subprocess.PIPE) as process:
            conn, _ = listener.accept()
            with conn, conn.makefile("rb") as reader:
                request = json.loads(reader.readline())
                assert request["to"] == chat
                if action.startswith("mark-"):
                    assert request["kind"] == "mark_read" and request["read"] == (action == "mark-read")
                else:
                    assert request["kind"] == "chat_state" and request["chat_state_action"] == action
                conn.sendall(json.dumps(dict(ok=True, to=chat, chat=chat, action=action)).encode() + b"\n")
            output, error = process.communicate(timeout=5)
            assert process.returncode == 0, error.decode()
            receipt = json.loads(output)["data"]
            assert receipt["ok"] and receipt["chat"] == chat and receipt["action"] == action


def verify_read_receipts(helper, store, listener):
    chat = "1@g.us"
    for through, kind, hidden in (("visible", "mark_read_through", False), ("", "mark_read_receipts", True)):
        bound = ["--through-message-id", through] if through else []
        command = [helper, "--store", str(store), "--json", "--timeout", "4s", "chats", "mark-read", "--chat", chat, *bound, "--receipts"]
        with subprocess.Popen(command, stdout=subprocess.PIPE, stderr=subprocess.PIPE) as process:
            conn, _ = listener.accept()
            with conn, conn.makefile("rb") as reader:
                request = json.loads(reader.readline())
                assert request["kind"] == kind and request["to"] == chat and request["receipts"] is True, request
                assert request.get("through_message_id", "") == through, request
                answer = dict(ok=True, to=chat, chat=chat, action="mark-read", receipts=2,
                              receipt_type="read-self" if hidden else "unknown")
                conn.sendall(json.dumps(answer).encode() + b"\n")
            output, error = process.communicate(timeout=5)
            assert process.returncode == 0, error.decode()
            receipt = json.loads(output)["data"]
            assert receipt["ok"] and receipt["chat"] == chat and receipt["action"] == "mark-read"
            assert receipt["receipts"] == 2 and receipt["receipt"] == ("read-self" if hidden else "unknown")


def verify_composer(helper, store, listener):
    chat, sender = "1@g.us", "2@lid"
    media = store / "sample.ogg"
    media.write_bytes(b"OggS")
    cases = [
        (["send", "poll", "--question", "When?", "--option", "Tue", "--option", "Fri", "--multi", "2"],
         dict(kind="poll", question="When?", options=["Tue","Fri"], selectable=2), dict(question="When?",options=["Tue","Fri"])),
        (["send","text","--message","Yes","--reply-to","parent","--reply-to-sender",sender,"--no-preview"],
         dict(kind="text",message="Yes",reply_to="parent",reply_to_sender=sender), {}),
        (["send","file","--file",str(media),"--caption","Sample","--reply-to","parent"],
         dict(kind="file",file=str(media),caption="Sample",reply_to="parent"), {}),
        (["send","voice","--file",str(media)], dict(kind="voice",file=str(media)), {}),
        (["messages","edit","--id","parent","--message","New"], dict(kind="edit",id="parent",message="New"), dict(target="parent")),
        (["messages","forward","--to",chat,"--id","parent"],dict(kind="forward",id="parent",source_chat=chat),dict(target="parent")),
        (["messages","delete","--id","parent"],dict(kind="revoke-stored",id="parent"),dict(target="parent")),
        (["send","select","--id","parent","--button-id","one","--type","list_row"],
         dict(kind="button_list_select",id="parent",button_id="one",type="list_row"),
         dict(target="parent",selected_option=dict(id="one",type="list_row",display_text="First"))),
    ]
    for action, value in [("add_option","Wed"),("event_response","GOING"),("join_invite","")]:
        cases.append((["messages","respond","--id","parent","--action",action,"--value",value],
                      dict(kind="card_response",id="parent",type=action),dict(target="parent",action=action,selected=[value])))
    for seconds in [0,86400,604800,7776000]:
        cases.append((["messages","timer","--seconds",str(seconds)],dict(kind="chat_timer",message=str(seconds)),
                      dict(action="timer",selected=[str(seconds)])))
    for args, expected, receipt in cases:
        flag = "--chat" if args[0] == "messages" else "--to"
        command = [helper,"--store",str(store),"--json","--timeout","4s",*args,flag,chat]
        with subprocess.Popen(command, stdout=subprocess.PIPE, stderr=subprocess.PIPE) as process:
            conn, _ = listener.accept()
            with conn, conn.makefile("rb") as reader:
                request = json.loads(reader.readline())
                assert request["to"] == chat
                assert all(request.get(k) == v for k,v in expected.items()), request
                conn.sendall(json.dumps(dict(ok=True,sent=True,to=chat,id="ack",**receipt)).encode() + b"\n")
            output, error = process.communicate(timeout=5)
            assert process.returncode == 0, error.decode()
            data = json.loads(output)["data"]
            if expected["kind"] == "chat_timer":
                assert data == dict(action="timer",to=chat,seconds=int(expected["message"]))
                continue
            assert data["id"] == "ack" and data["to"] == chat
            assert any(data.get(key) for key in ["sent","edited","forwarded","revoked"])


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
            verify_chat_state(helper, store, listener)
            verify_read_receipts(helper, store, listener)
            verify_composer(helper, store, listener)
    print("Single, multiple, changed and retracted ballots passed alongside poll creation, quoted replies, attachments, editing, forwarding, deletion, list selections, poll options, RSVPs, group invitations and read receipts.")


if __name__ == "__main__":
    main()
