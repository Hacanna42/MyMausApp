#!/usr/bin/env python3
"""Stages the README demo on a server started by `tools/qa-server.sh start --demo`.

  stage.py setup <datadir>          write the demo engine's scripts, create the agents, play their earlier chats
  stage.py live <datadir> [key...]  send the messages that leave a card waiting for you (all agents, or those named)

Everything the agents say comes from scenes.json next to this file; the fake engine answers each message with the
work, card and reply written for it, so every run looks the same. A bot's `extra` turns are scripted but never sent
from here: type their `say` in the app and the engine answers with the matching reply, for takes that show a message
arriving. Scout's sign-in card previews a live page once its browser is open: run sign-in-page.mjs for that.
"""

import json
import shlex
import sys
import time
import urllib.request
import uuid
from pathlib import Path

SCENES = json.loads((Path(__file__).parent / "scenes.json").read_text())


def qa_env(datadir):
    env = {}
    for line in (Path(datadir) / "qa.env").read_text().splitlines():
        if "=" in line and not line.startswith("#"):
            key, value = line.split("=", 1)
            env[key] = (shlex.split(value) or [""])[0]
    return env


class Server:
    def __init__(self, datadir):
        self.origin = f"http://127.0.0.1:{qa_env(datadir)['QA_PORT']}"

    def call(self, method, path, body=None):
        data = None if body is None else json.dumps(body).encode()
        request = urllib.request.Request(self.origin + path, data=data, method=method,
                                         headers={"content-type": "application/json"})
        with urllib.request.urlopen(request, timeout=20) as response:
            raw = response.read()
            return json.loads(raw) if raw else {}

    def bots(self):
        return self.call("GET", "/api/bots?messages=0")["bots"]

    def messages(self, thread):
        found = self.call("GET", f"/api/threads/{thread}/messages?limit=20")
        return found.get("messages", found if isinstance(found, list) else [])


def write_engine_scripts(datadir):
    tools, replies, streams, titles = {}, {}, {}, {}
    for bot in SCENES["bots"]:
        # The computer names a conversation after its first message; that name heads the agent's cards.
        titles[bot["turns"][0]["say"]] = bot["thread"]
        for turn in bot.get("turns", []) + bot.get("extra", []):
            if "tools" in turn:
                tools[turn["say"]] = turn["tools"]
            if "reply" in turn:
                replies[turn["say"]] = turn["reply"]
            if "stream" in turn:
                streams[turn["say"]] = turn["stream"]
    demo = Path(datadir) / "demo"
    demo.mkdir(exist_ok=True)
    (demo / "tool-calls.json").write_text(json.dumps(tools, indent=1, ensure_ascii=False))
    (demo / "replies.json").write_text(json.dumps(replies, indent=1, ensure_ascii=False))
    (demo / "stream-script.json").write_text(json.dumps(streams, indent=1, ensure_ascii=False))
    (demo / "reply.txt").write_text("On it.")
    # The empty marker answers the computer's other short questions.
    titles[""] = "Working on it"
    (demo / "text-routes.json").write_text(json.dumps(titles, indent=1, ensure_ascii=False))


def agent(server, scene):
    """The bot for this scene, made on first use: (id, main thread)."""
    for bot in server.bots():
        if scene.get("chief") and bot.get("chiefOfStaff") or bot.get("name") == scene.get("name"):
            return bot["id"], bot["threadId"]
    made = server.call("POST", "/api/bots", {
        "name": scene["name"],
        "title": scene["title"],
        "modelSelection": {"instanceId": "claude", "model": "claude-sonnet-5"},
    })["bot"]
    server.call("PATCH", f"/api/bots/{made['id']}", {
        "approvalMode": "ask",
        "color": scene["color"],
        "mascotBody": scene["mascotBody"],
    })
    return made["id"], made["threadId"]


def send(server, bot, thread, text):
    server.call("POST", f"/api/bots/{bot}/messages", {"threadId": thread, "text": text, "sendId": str(uuid.uuid4())})


def said(server, thread, text):
    return any(m.get("role") == "user" and m.get("text") == text for m in server.messages(thread))


def answered(server, thread, text, reply):
    """True once the thread holds the scripted reply after this message."""
    seen = False
    for message in server.messages(thread):
        if message.get("role") == "user" and message.get("text") == text:
            seen = True
        elif seen and message.get("role") == "bot" and (message.get("text") or "").startswith(reply[:40]):
            return True
    return False


def setup(datadir):
    write_engine_scripts(datadir)
    server = Server(datadir)
    for scene in SCENES["bots"]:
        bot, thread = agent(server, scene)
        for turn in scene.get("turns", []):
            if turn.get("live") or said(server, thread, turn["say"]):
                continue
            send(server, bot, thread, turn["say"])
            reply = turn.get("reply") or next(s["say"] for s in turn["stream"] if "say" in s)
            deadline = time.time() + 90
            while not answered(server, thread, turn["say"], reply):
                if time.time() > deadline:
                    raise SystemExit(f"{scene.get('name', 'MausBot')} did not answer: {turn['say']}")
                time.sleep(0.5)
        print(f"staged {scene.get('name', 'MausBot')}")


def live(datadir, keys):
    server = Server(datadir)
    for scene in SCENES["bots"]:
        if keys and scene["key"] not in keys:
            continue
        bot, thread = agent(server, scene)
        for turn in scene.get("turns", []):
            if turn.get("live"):
                send(server, bot, thread, turn["say"])
                print(f"sent to {scene.get('name', 'MausBot')}: {turn['say']}")
                time.sleep(2)


if __name__ == "__main__":
    if len(sys.argv) < 3 or sys.argv[1] not in ("setup", "live"):
        raise SystemExit(__doc__)
    if sys.argv[1] == "setup":
        setup(sys.argv[2])
    else:
        live(sys.argv[2], set(sys.argv[3:]))
