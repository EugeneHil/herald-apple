#!/usr/bin/env python3
"""The interactive peer of the iOS UI scenarios (Scripts/ui-rehearsal.sh).

The server repository's peer-drive.py plays a peer that sends a backlog and
leaves; the dialogue scenario (HeraldUIDialogueTests) needs a peer that acts
between the app's own steps: receive what the app sent, answer, advance the
receipt watermarks. The file scenario (HeraldUIFileTests) adds the two steps
a file takes through the server: send-file uploads bytes and records them as
a file message, await-file waits for the app's file message, fetches the
bytes and checks them against a digest. Every step is one short-lived WebSocket session over the
server's audit.Client (not a fork).

The UI-test runner is an iOS process and cannot spawn host processes, so the
orchestrator starts this tool as a tiny step server (`serve`) on the host's
loopback, which the simulator shares; the test calls one URL per step and
reads back exactly one JSON object. Each step is also a subcommand for
manual use, printing the same JSON; exit status 3 means "not seen in time".

The token never travels on a command line: the orchestrator registers the
peer once (register --code-file) and every other subcommand reads the token
file the register step wrote.

Example:
  python3 Scripts/ui-peer.py --audit-dir <herald-server>/scripts/acceptance \
      --token-file ~/herald-local/ui-rehearsal/ui-peer.token \
      await --contains "dlg-... a1"
  python3 Scripts/ui-peer.py --audit-dir ... --token-file ... serve --http-port 8765
"""

import argparse
import hashlib
import http.client
import importlib.util
import json
import os
import pathlib
import ssl
import sys
import time

NOT_SEEN = 3


def load(audit_dir, filename):
    """Import a module from the server's acceptance toolkit by path."""
    path = pathlib.Path(audit_dir) / filename
    spec = importlib.util.spec_from_file_location(path.stem, path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def emit(result):
    print(json.dumps(result), flush=True)


def fail(result):
    # The "not seen in time" answer: the same JSON on stdout, exit status 3.
    emit(result)
    raise SystemExit(NOT_SEEN)


def connect(audit, args):
    context = ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
    context.check_hostname = False
    context.verify_mode = ssl.CERT_NONE
    token = pathlib.Path(args.token_file).read_text().strip()
    return audit.Client(args.port, context, token)


def conversation_key(a, b):
    # ConversationKey.key on the wire: both parties' names, sorted, 0x1F-joined.
    return a + "\x1f" + b if a < b else b + "\x1f" + a


def held_open(client, seconds):
    """Keeps the session up so the server relays what was sent, then closes."""
    time.sleep(seconds)
    client.close()


def command_register(audit, peer_drive, args):
    # peer-drive.register posts /api/v1/register and returns the device token.
    code = pathlib.Path(args.code_file).read_text().strip()
    token = peer_drive.register(args.port, None, code, args.user)
    target = pathlib.Path(args.token_file)
    target.write_text(token)
    os.chmod(target, 0o600)
    return dict(user=args.user)


def command_await(audit, _peer_drive, args):
    """Waits for the app's message carrying the text; optionally acks it."""
    client = connect(audit, args)
    deadline = time.monotonic() + args.timeout
    acks = []
    while True:
        remaining = deadline - time.monotonic()
        if remaining <= 0:
            fail(dict(error="deliver not seen in time", contains=args.contains, appAcks=acks))
        client.socket.settimeout(remaining)
        try:
            frame = client.recv()
        except (TimeoutError, OSError):
            continue
        if frame["type"].startswith("msg.ack-"):
            # What the app told the peer while this session was up.
            acks.append(dict(type=frame["type"], uptoSeq=frame["body"]["uptoSeq"]))
        if frame["type"] == "msg.deliver" and args.contains in frame["body"]["message"].get("text", ""):
            break
    message = frame["body"]["message"]
    held_open(client, args.linger)
    result = dict(
        id=message["id"],
        seq=message["seq"],
        sender=message["from"],
        text=message["text"],
        appAcks=acks,
    )
    if args.ack:
        # The receipt step the scenario asks for; without it the app stays on "Sent".
        fields = dict(vars(args), level=args.ack, upto_seq=message["seq"])
        send_ack(audit, argparse.Namespace(**fields))
    return result

def https(audit, args):
    """A TLS connection to the server's HTTP API, the audit toolkit's way
    (self-signed rehearsal certificate)."""
    context = ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
    context.check_hostname = False
    context.verify_mode = ssl.CERT_NONE
    return http.client.HTTPSConnection("127.0.0.1", args.port, context=context, timeout=15)


def http_request(connection, token, method, path, body=None):
    headers = {"Authorization": f"Bearer {token}"}
    connection.request(method, path, body, headers)
    response = connection.getresponse()
    return response.status, dict(response.getheaders()), response.read()


def file_bytes(marker, size):
    """The scenario's file content, the same on both sides of a run:
    a text repeated from the marker, cut to size (readable in a preview)."""
    seed = f"Herald UI rehearsal file {marker}\n".encode()
    return (seed * (size // len(seed) + 1))[:size]


def command_send_file(audit, _peer_drive, args):
    """Uploads the file's bytes as the peer (PUT /api/v1/files), checks the
    server's digest, then records the file message (msg.send with file
    metadata) - the two steps the app takes for a server-transport send."""
    content = file_bytes(args.marker, args.size)
    digest = hashlib.sha256(content).hexdigest()
    connection = https(audit, args)
    token = pathlib.Path(args.token_file).read_text().strip()
    status, _, body = http_request(connection, token, "PUT", "/api/v1/files", content)
    assert status == 201, f"upload answered {status}: {body[:200]!r}"
    reply = json.loads(body)
    assert reply["sha256"] == digest and reply["size"] == args.size, f"server digest/size mismatch: {reply}"
    mid = f"{args.marker}-file"
    client = connect(audit, args)
    client.send("msg.send", dict(id=mid, to=args.to, text="", file=dict(
        name=args.name, size=args.size, sha256=digest, transport="server", fileId=reply["fileId"])))
    stored = client.wait("msg.stored")
    assert stored["id"] == mid, f"unexpected stored ack: {stored['id']}"
    held_open(client, args.linger)
    return dict(id=mid, seq=stored["seq"], name=args.name, size=args.size, sha256=digest, fileId=reply["fileId"])


def command_await_file(audit, _peer_drive, args):
    """Waits for the app's file message (the name carries the text), then
    fetches the bytes as the peer would and checks them against --sha256:
    what the peer received is what the app picked."""
    client = connect(audit, args)
    deadline = time.monotonic() + args.timeout
    while True:
        remaining = deadline - time.monotonic()
        if remaining <= 0:
            fail(dict(error="file message not seen in time", contains=args.contains))
        client.socket.settimeout(remaining)
        try:
            frame = client.recv()
        except (TimeoutError, OSError):
            continue
        meta = frame.get("body", {}).get("message", {}).get("file") if frame["type"] == "msg.deliver" else None
        if meta and args.contains in meta.get("name", ""):
            break
    message = frame["body"]["message"]
    held_open(client, args.linger)
    connection = https(audit, args)
    token = pathlib.Path(args.token_file).read_text().strip()
    status, headers, content = http_request(connection, token, "GET", f"/api/v1/files/{meta['fileId']}")
    digest = hashlib.sha256(content).hexdigest()
    result = dict(
        id=message["id"],
        seq=message["seq"],
        sender=message["from"],
        name=meta["name"],
        size=meta["size"],
        transport=meta["transport"],
        metaSha256=meta["sha256"],
        fetched=status,
        fetchedBytes=len(content),
        fetchedSha256=digest,
        headerSha256=headers.get("X-Herald-Sha256"),
        verified=status == 200 and digest == args.sha256 and digest == meta["sha256"] and len(content) == meta["size"],
    )
    if args.ack:
        fields = dict(vars(args), level=args.ack, upto_seq=message["seq"])
        send_ack(audit, argparse.Namespace(**fields))
    return result


def command_send(audit, _peer_drive, args):
    """Sends --messages texts whose ids and texts derive from the marker and
    the index (--first-index, so a later step of the same run sends new ids)."""
    client = connect(audit, args)
    ids, seqs = [], []
    for index in range(args.first_index, args.first_index + args.messages):
        mid = f"{args.marker}-p{index}"
        client.send("msg.send", dict(id=mid, to=args.to, text=f"{args.marker} p{index}"))
        ack = client.wait("msg.stored")
        assert ack["id"] == mid, f"unexpected stored ack: {ack['id']}"
        ids.append(mid)
        seqs.append(ack["seq"])
    held_open(client, args.linger)
    return dict(ids=ids, seqs=seqs)


def send_ack(audit, args):
    client = connect(audit, args)
    client.send(
        f"msg.ack-{args.level}",
        dict(conversation=conversation_key(args.user, args.to), uptoSeq=args.upto_seq),
    )
    held_open(client, args.linger)
    return dict(level=args.level, uptoSeq=args.upto_seq)


def build_parser():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--port", type=int, default=8443)
    parser.add_argument("--audit-dir", required=True, help="herald-server scripts/acceptance (audit.Client, peer-drive.py)")
    parser.add_argument("--token-file", required=True, help="the peer's device token (written by register)")
    parser.add_argument("--linger", type=float, default=0.5, help="seconds to hold a session after sending")
    commands = parser.add_subparsers(dest="command", required=True)

    register = commands.add_parser("register", help="register the peer from its invite code")
    register.add_argument("--code-file", required=True)
    register.add_argument("--user", required=True)

    await_message = commands.add_parser("await", help="wait for the app's message with the given text")
    await_message.add_argument("--contains", required=True)
    await_message.add_argument("--timeout", type=float, default=8.0)
    await_message.add_argument("--ack", choices=["delivered", "read"], help="ack the awaited message too")

    send = commands.add_parser("send", help="send texts derived from the marker")
    send.add_argument("--user", required=True)
    send.add_argument("--to", required=True)
    send.add_argument("--marker", required=True)
    send.add_argument("--messages", type=int, default=1)
    send.add_argument("--first-index", type=int, default=1)

    send_file = commands.add_parser("send-file", help="upload a file as the peer and record it as a file message")
    send_file.add_argument("--user", required=True)
    send_file.add_argument("--to", required=True)
    send_file.add_argument("--marker", required=True)
    send_file.add_argument("--name", required=True)
    send_file.add_argument("--size", type=int, default=2048)

    await_file = commands.add_parser("await-file", help="wait for the app's file message, fetch and verify the bytes")
    await_file.add_argument("--user", required=True)
    await_file.add_argument("--to", required=True)
    await_file.add_argument("--contains", required=True)
    await_file.add_argument("--sha256", required=True, help="the digest the fetched bytes must have")
    await_file.add_argument("--timeout", type=float, default=20.0)
    await_file.add_argument("--ack", choices=["delivered", "read"], help="ack the awaited message too")

    ack = commands.add_parser("ack", help="advance the receipt watermark")
    ack.add_argument("--user", required=True)
    ack.add_argument("--to", required=True)
    ack.add_argument("--level", choices=["delivered", "read"], required=True)
    ack.add_argument("--upto-seq", type=int, required=True)

    serve_command = commands.add_parser("serve", help="run as the step server the UI test calls")
    serve_command.add_argument("--http-port", type=int, required=True)
    return parser


def run(audit, peer_drive, args):
    """One step: returns its JSON answer or exits with NOT_SEEN."""
    if args.command == "register":
        return command_register(audit, peer_drive, args)
    if args.command == "await":
        return command_await(audit, peer_drive, args)
    if args.command == "send":
        return command_send(audit, peer_drive, args)
    if args.command == "send-file":
        return command_send_file(audit, peer_drive, args)
    if args.command == "await-file":
        return command_await_file(audit, peer_drive, args)
    return send_ack(audit, args)


def serve(audit, peer_drive, args):
    """The step server: GET /<command>?<field>=<value> answers the JSON line."""
    from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
    from urllib.parse import parse_qs, urlparse

    parser = build_parser()
    defaults = ["--port", str(args.port), "--audit-dir", args.audit_dir, "--token-file", args.token_file,
                "--linger", str(args.linger)]

    class Handler(BaseHTTPRequestHandler):
        def do_GET(self):
            url = urlparse(self.path)
            print(f"step {url.path} from {self.client_address[0]}", flush=True)
            query = parse_qs(url.query, keep_blank_values=True)
            fields = [part for key, values in query.items() for part in ("--" + key, values[0])]
            step = parser.parse_args(defaults + [url.path.lstrip("/")] + fields)
            status = 200
            try:
                body = run(audit, peer_drive, step)
            except SystemExit as exit:
                body, status = dict(error="peer step failed", code=exit.code), 500
            except Exception as error:  # the test must still get an answer it can report
                body, status = dict(error=f"peer step crashed: {error!r}"), 500
            payload = json.dumps(body).encode()
            print(f"step {url.path} -> {status} {len(payload)} bytes", flush=True)
            self.send_response(status)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(payload)))
            self.end_headers()
            self.wfile.write(payload)

        def log_message(self, *_):
            pass  # the query carries message texts, not secrets; keep the log clean anyway

    print(f"ui-peer step server on 127.0.0.1:{args.http_port}", flush=True)
    ThreadingHTTPServer(("127.0.0.1", args.http_port), Handler).serve_forever()


def main():
    args = build_parser().parse_args()
    audit = load(args.audit_dir, "audit.py")
    peer_drive = load(args.audit_dir, "peer-drive.py")
    if args.command == "serve":
        serve(audit, peer_drive, args)
        return 0
    emit(run(audit, peer_drive, args))
    return 0


if __name__ == "__main__":
    sys.exit(main())
