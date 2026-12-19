#!/usr/bin/python3
"""A stand-in for `opencode serve` used by OpenCodeSessionTests. Synthetic data only.

The "account" is the content of `auth.json` in the support folder (the parent of the working folder),
read once at launch, the way OpenCode keeps an API key. Every prompt is appended to `requests.jsonl`
there, with the account and everything said in that OpenCode session so far: what would go to the provider.
Every prompt is answered with "done".
"""
import base64
import json
import os
import queue
import socketserver
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

SUPPORT = os.path.dirname(os.getcwd())
EXPECTED = "Basic " + base64.b64encode(
    ("opencode:" + os.environ["OPENCODE_SERVER_PASSWORD"]).encode()).decode()


def read_account():
    try:
        with open(os.path.join(SUPPORT, "auth.json")) as f:
            return f.read()
    except OSError:
        return ""


ACCOUNT = read_account()
sessions = {}
events = queue.Queue()
lock = threading.Lock()


def emit(kind, session, **properties):
    events.put({"type": kind, "properties": dict(properties, sessionID=session)})


def prompt(session, body):
    with lock:
        sessions[session].append(body["parts"])
        number = len(sessions[session])
        with open(os.path.join(SUPPORT, "requests.jsonl"), "a") as f:
            f.write(json.dumps({"pid": os.getpid(), "account": ACCOUNT, "session": session,
                                "conversation": json.dumps(sessions[session])}) + "\n")
    message = "msg_%d" % number
    emit("session.status", session, status={"type": "busy"})
    emit("message.updated", session, info={"id": message, "role": "assistant"})
    emit("message.part.updated", session,
         part={"id": "prt_%d" % number, "type": "text", "messageID": message, "text": "done"})
    emit("session.status", session, status={"type": "idle"})


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def authorized(self):
        if self.headers.get("Authorization") == EXPECTED:
            return True
        self.send_error(401)
        return False

    def reply(self, value):
        data = json.dumps(value).encode()
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def do_GET(self):
        if not self.authorized():
            return
        if self.path != "/event":
            self.send_error(404)
            return
        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream")
        self.end_headers()
        while True:
            self.wfile.write(("data: %s\n\n" % json.dumps(events.get())).encode())
            self.wfile.flush()

    def do_POST(self):
        body = json.loads(self.rfile.read(int(self.headers.get("Content-Length", 0))) or b"{}")
        if not self.authorized():
            return
        path = self.path.strip("/").split("/")
        if path == ["session"]:
            with lock:
                session = "ses_%d_%d" % (os.getpid(), len(sessions) + 1)
                sessions[session] = []
            self.reply({"id": session})
        elif len(path) == 3 and path[0] == "session" and path[1] in sessions and path[2] == "prompt_async":
            self.reply({})
            prompt(path[1], body)
        elif len(path) == 3 and path[0] == "session" and path[2] == "abort":
            self.reply(True)
        else:
            self.send_error(404)


class Server(ThreadingHTTPServer):
    daemon_threads = True

    def server_bind(self):
        # HTTPServer's own also looks up the host name, which can take seconds on a CI machine.
        socketserver.TCPServer.server_bind(self)

    def handle_error(self, request, client_address):
        pass  # The client going away ends its event stream.


if __name__ == "__main__":
    server = Server(("127.0.0.1", 0), Handler)
    print("opencode server listening on http://127.0.0.1:%d" % server.server_address[1], flush=True)
    server.serve_forever()
