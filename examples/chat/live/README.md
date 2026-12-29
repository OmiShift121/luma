# Chat over a local WebSocket

Open two GTK windows and send messages between them through a Luma
server. This is a separate project from the [offline demo](../).
It has one shared room, eight temporary seats and a replay buffer for
the last 100 messages. Use it with trusted local peers. Anyone on the
machine can join and read the recent conversation.

## Start a conversation

Use the full Luma compiler 0.10.10 or later on Linux x86-64, Git,
a C linker, GTK 3 and libsoup 3. On Ubuntu install
`git build-essential libgtk-3-dev libsoup-3.0-dev glib-networking`.
From this directory, restore the pinned
[WebSocket package](https://github.com/luma-lang/library/tree/e142f500edae9f49f1f0f0dae68c16903830435d/network/websocket)
and start the server.

```sh
luma install --locked
luma build --release
./build/release/chat-live server 9141
```

In two more terminals in this directory, run the same command.

```sh
./build/release/chat-live client 9141
```

Each window shows its seat name after joining. Type a message and press
Enter or Alt+S. Both windows display the server's copy of the message.
Close a window and open it again to see the recent conversation. A seat
can be reused by a different person.

Stop the server with Ctrl+C. While disconnected, type a draft and press
Enter. The draft stays in the entry. Start the server again, wait for
a seat name and press Enter to send it. Restarting the server clears
the room. Closing a client discards its draft.

## How it works

- [room.lm](src/room.lm) listens on `ws://127.0.0.1:9141/room` by default.
  The server checks the path and origin. These checks do not authenticate
  a user. The room uses plain loopback traffic and has no persistent
  accounts or Discord connection.
- The first text message assigns a seat. The client replaces its previous
  transcript, then displays replayed and new messages in arrival order.
  The server sends a copy to the sender too. GTK inserts plain text,
  including literal angle brackets.
- [main.lm](src/main.lm) uses GTK's main loop for WebSocket callbacks and
  retries every 1.5 seconds while disconnected. The client limits a draft
  to 512 characters. The server accepts single-line UTF-8 up to 2048
  bytes. Its replay limit does not bound libsoup's outbound queue.
- Pressing Send clears the draft when the WebSocket accepts the send.
  A disconnect before delivery can lose that message. There are no
  delivery receipts, durable retries, edits or deletions yet.

## Run the tests

Install the Python `websockets` package. For a headless Ubuntu host,
install `python3-websockets xvfb xauth` and run

```sh
xvfb-run -a python3 tests/peers.py build/release/chat-live
```

The test connects independent WebSocket peers to the server, checks
replay after 105 messages and disconnects a malformed sender. Then it
opens two GTK windows on a temporary port, sends Thai, Japanese and
emoji, reconnects one window and checks both transcripts. On a graphical
desktop you can run `./build/release/chat-live test 9142` to exercise
only the window test.
