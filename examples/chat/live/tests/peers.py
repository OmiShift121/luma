"""Use independent WebSocket peers to check the Luma room and replay limit."""

import asyncio
from contextlib import contextmanager
import json
from pathlib import Path
import socket
import sqlite3
import subprocess
import sys
import tempfile
import websockets


def available_port():
    with socket.socket() as sock:
        sock.bind(("127.0.0.1", 0))
        return str(sock.getsockname()[1])


async def exercise(uri):
    async with connect(uri) as first, connect(uri) as second:
        assert await first.recv() == "Fern    "
        assert await second.recv() == "Sky    "
        await first.send(["สวัสดี ", "🌙"])
        assert await second.recv() == await first.recv() == "Fern    สวัสดี 🌙"
        for i in range(105):
            await second.send(str(i))
            assert await first.recv() == await second.recv() == f"Sky    {i}"
        async with connect(uri) as third:
            assert await third.recv() == "Plum    "
            replay = [await third.recv() for _ in range(100)]
            assert replay == [f"Sky    {i}" for i in range(5, 105)]
            await third.send("line\nbreak")
            await asyncio.wait_for(third.wait_closed(), timeout=3)
        await first.send("still here")
        assert await second.recv() == "Fern    still here"


@contextmanager
def server(exe, *options):
    port = available_port()
    uri = f"ws://127.0.0.1:{port}/room"
    with subprocess.Popen([exe, "server", port, *options], stdout=subprocess.PIPE, text=True) as proc:
        try:
            assert proc.stdout.readline().strip() == f"Listening on {uri}"
            yield uri, proc.pid
        finally:
            proc.terminate()
            proc.wait(timeout=3)


def connect(uri):
    return websockets.connect(uri, origin="http://luma.invalid", compression=None,
                              close_timeout=2)


def send(ticket, body):
    return json.dumps({"type": "send", "id": ticket, "text": body})


async def read(peer, kind):
    value = json.loads(await peer.recv())
    assert value["type"] == kind, value
    return value


async def hello(peer):
    return (await read(peer, "hello"))["seat"]


async def post(peer, ticket, body):
    await peer.send(send(ticket, body))
    event = await read(peer, "message")
    assert event["text"] == body and event["id"] == ticket
    assert await read(peer, "ack") == {"type": "ack", "id": ticket, "seq": event["seq"]}
    return event


SAMPLE = 'สวัสดี 🌙 \\ "O\'Neil"'


async def lose_receipt(uri):
    async with connect(uri) as writer, connect(uri) as observer:
        seat = await hello(writer)
        await hello(observer)
        frame = send("first", SAMPLE)
        await writer.send([frame[:9], frame[9:]])
        # The server has committed. Drop the socket before reading the ACK.
        event = await read(observer, "message")
        assert event == dict(type="message", id="first", text=SAMPLE, seat=seat, seq=1)
        writer.transport.abort()


async def recover(uri, db):
    async with connect(uri) as observer, connect(uri) as writer:
        for peer in (observer, writer):
            await hello(peer)
            replay = await read(peer, "message")
            assert replay == dict(type="message", id="first", text=SAMPLE, seat="Fern", seq=1)
        # A retry from a new seat returns the old sequence without broadcasting.
        await writer.send(send("first", SAMPLE))
        assert await read(writer, "ack") == dict(type="ack", id="first", seq=1)
        event = await post(writer, "second", "after restart")
        assert await read(observer, "message") == event
        assert event["seq"] > 1
        await writer.send(send("first", "different body"))
        await asyncio.wait_for(writer.wait_closed(), timeout=3)
        # The write transaction must fail without a broadcast or receipt.
        blocker = sqlite3.connect(db)
        try:
            blocker.execute("BEGIN EXCLUSIVE")
            await observer.send(send("locked", "retry me"))
            await asyncio.wait_for(observer.wait_closed(), timeout=3)
            try:
                unexpected = await observer.recv()
            except websockets.exceptions.ConnectionClosed:
                pass
            else:
                raise AssertionError(unexpected)
        finally:
            blocker.close()

    async with connect(uri) as writer:
        await hello(writer)
        assert (await read(writer, "message"))["id"] == "first"
        assert (await read(writer, "message"))["id"] == "second"
        await post(writer, "locked", "retry me")
        for i in range(104):
            await post(writer, f"m{i}", f"hello {i}")
        await writer.send('{"type":"send","id":"bad","id":"again","text":"reject"}')
        await asyncio.wait_for(writer.wait_closed(), timeout=3)


async def retained(uri):
    async with connect(uri) as peer:
        await hello(peer)
        replay = [await read(peer, "message") for _ in range(100)]
        assert [e["id"] for e in replay] == [f"m{i}" for i in range(4, 104)]
        assert all(a["seq"] < b["seq"] for a, b in zip(replay, replay[1:]))
        # A replay limit must not make old IDs reusable.
        await peer.send(send("first", SAMPLE))
        assert await read(peer, "ack") == dict(type="ack", id="first", seq=1)


def memory(pid):
    status = Path(f"/proc/{pid}/status").read_text()
    return int(status.split("VmRSS:")[1].split()[0])


async def check_memory(uri, pid):
    # Warm the queue and the database before measuring retained allocations.
    async with connect(uri) as writer:
        await hello(writer)
        body = "a" * 512
        for i in range(200):
            await post(writer, f"warm-{i}", body)
        samples = [memory(pid)]
        for i in range(3000):
            await post(writer, f"rss-{i}", body)
            if (i + 1) % 500 == 0:
                samples.append(memory(pid))
        print("Linux RSS in KiB after warmup and every 500 messages", samples)
        assert max(samples) - min(samples) < 4096, samples


def run(exe):
    with server(exe) as (uri, _):
        asyncio.run(asyncio.wait_for(exercise(uri), timeout=15))
    print("PASS cross-process room, bounded replay and malformed message")
    subprocess.run([exe, "test", available_port()], timeout=15, check=True)
    with tempfile.TemporaryDirectory() as tmp:
        db = Path(tmp) / "room history.db"
        with server(exe, "--db", db) as (uri, _):
            asyncio.run(asyncio.wait_for(lose_receipt(uri), timeout=10))
        with server(exe, "--db", db) as (uri, _):
            asyncio.run(asyncio.wait_for(recover(uri, db), timeout=20))
        with server(exe, "--db", db) as (uri, _):
            asyncio.run(asyncio.wait_for(retained(uri), timeout=10))
        conn = sqlite3.connect(db)
        assert conn.execute("PRAGMA integrity_check").fetchone() == ("ok",)
        assert conn.execute("SELECT count(*) FROM chat_messages").fetchone() == (107,)
        conn.close()
        print("PASS reconnect, lost receipt, conflict, lock, restart and ordered replay")
        gtk_db = Path(tmp) / "windows.db"
        subprocess.run([exe, "test", available_port(), "--db", gtk_db], timeout=25, check=True)
        existing = subprocess.run([exe, "test", available_port(), "--db", gtk_db],
                                  capture_output=True, timeout=5)
        assert existing.returncode == 2
        conn = sqlite3.connect(gtk_db)
        assert conn.execute("SELECT count(*) FROM chat_messages").fetchone() == (107,)
        conn.close()
        if sys.platform == "linux":
            with server(exe, "--db", Path(tmp) / "memory.db") as (uri, pid):
                asyncio.run(asyncio.wait_for(check_memory(uri, pid), timeout=120))


if __name__ == "__main__":
    run(Path(sys.argv[1]).resolve())
