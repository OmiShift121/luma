"""Use independent WebSocket peers to check the Luma room and replay limit."""

import asyncio
from pathlib import Path
import socket
import subprocess
import sys
import websockets


def available_port():
    with socket.socket() as sock:
        sock.bind(("127.0.0.1", 0))
        return str(sock.getsockname()[1])


async def exercise(uri):
    def connect():
        return websockets.connect(uri, origin="http://luma.invalid", compression=None,
                                  close_timeout=2)

    async with connect() as first, connect() as second:
        assert await first.recv() == "Fern    "
        assert await second.recv() == "Sky    "
        await first.send(["สวัสดี ", "🌙"])
        assert await second.recv() == await first.recv() == "Fern    สวัสดี 🌙"
        for i in range(105):
            await second.send(str(i))
            assert await first.recv() == await second.recv() == f"Sky    {i}"
        async with connect() as third:
            assert await third.recv() == "Plum    "
            replay = [await third.recv() for _ in range(100)]
            assert replay == [f"Sky    {i}" for i in range(5, 105)]
            await third.send("line\nbreak")
            await asyncio.wait_for(third.wait_closed(), timeout=3)
        await first.send("still here")
        assert await second.recv() == "Fern    still here"


def run(exe):
    port = available_port()
    uri = f"ws://127.0.0.1:{port}/room"
    with subprocess.Popen([exe, "server", port], stdout=subprocess.PIPE, text=True) as proc:
        try:
            assert proc.stdout.readline().strip() == f"Listening on {uri}"
            asyncio.run(asyncio.wait_for(exercise(uri), timeout=15))
        finally:
            proc.terminate()
            proc.wait(timeout=3)
    print("PASS cross-process room, bounded replay and malformed message")
    subprocess.run([exe, "test", available_port()], timeout=15, check=True)


if __name__ == "__main__":
    run(Path(sys.argv[1]).resolve())
