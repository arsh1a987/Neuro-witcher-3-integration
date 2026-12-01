"""A stand-in for Neuro to test the bridge without her: a Neuro API websocket server on port 8000.

    python mock_neuro.py [actions_file]

Prints every message from the bridge. Each new line appended to actions_file (default
mock_actions.txt next to this script) is sent to the bridge as an action:
    walk_to {"id": 3}
    combat
"""
import asyncio, json, os, sys, time, itertools
import websockets

FILE = sys.argv[1] if len(sys.argv) > 1 else os.path.join(os.path.dirname(os.path.abspath(__file__)), "mock_actions.txt")
ids = itertools.count(1)


def show(msg):
    c, d = msg.get("command"), msg.get("data") or {}
    if c == "actions/register":
        d = {"actions": [a["name"] for a in d.get("actions", [])]}
    print(time.strftime("%H:%M:%S"), c, json.dumps(d, ensure_ascii=False)[:600], flush=True)


async def feed(ws):
    open(FILE, "a").close()
    pos = os.path.getsize(FILE)
    pending = ""
    while True:
        await asyncio.sleep(0.3)
        size = os.path.getsize(FILE)
        if size < pos:
            pos = 0
            pending = ""
        if size <= pos:
            continue
        with open(FILE, encoding="utf-8") as f:
            f.seek(pos)
            pending += f.read()
            pos = f.tell()
        lines = pending.split("\n")
        pending = lines.pop()
        for line in filter(None, (l.strip() for l in lines)):
            name, _, args = line.partition(" ")
            msg = {"command": "action", "data": {"id": "a%d" % next(ids), "name": name}}
            if args:
                msg["data"]["data"] = args
            print(time.strftime("%H:%M:%S"), ">> action", name, args, flush=True)
            await ws.send(json.dumps(msg))


async def handler(ws):
    task = asyncio.create_task(feed(ws))
    try:
        async for raw in ws:
            show(json.loads(raw))
    finally:
        task.cancel()


async def main():
    async with websockets.serve(handler, "localhost", 8000):
        print("mock Neuro on ws://localhost:8000, actions from", FILE, flush=True)
        await asyncio.Future()

asyncio.run(main())
