# Chat over a local WebSocket

Open two GTK windows and send messages through a Luma server. There
is one room with eight seats. Each window shows the last 100 messages.
Choose a temporary room or save messages in SQLite.

Use this example with trusted local peers. Anyone on the machine can
join, read the room and send messages. Seat names are temporary and
can be reused. The server listens on loopback, checks the path and
origin and uses plain WebSocket traffic. There is no authentication,
encryption or Discord connection.

## Build

Use Linux x86-64 and the full Luma compiler, version 0.10.11 or later.
On Ubuntu, install the native dependencies with

```sh
sudo apt install git build-essential libgtk-3-dev libsoup-3.0-dev glib-networking libsqlite3-dev
```

From `examples/chat/live`, restore the three packages pinned in
[luma.lock](luma.lock) and build the server and client together.

```sh
luma install --locked
luma build --release
```

## Save messages across restarts

Start one server. Choose a database file in a private directory you
control. Give each server its own file.

```sh
./build/release/chat-live server 9141 --db room.db
```

Run this command in two other terminals on the same desktop.

```sh
./build/release/chat-live client 9141
```

Type a message and press Enter or Alt+S. Both windows display the
server's copy. **Saved** means the server committed the message to
SQLite. It says nothing about whether someone else read it.

Stop the server with Ctrl+C, then start it again with the same database.
The windows reconnect and reload the latest 100 messages. SQLite
retains older messages and their IDs until you remove the database.
The server reads and writes synchronously, so a slow disk can stall
the room.

## Run a temporary room

Omit `--db` to keep the original plain-text protocol. The server forgets
all messages on restart. Clients clear a draft as soon as the socket
accepts it, so an interrupted send can lose a message.

```sh
./build/release/chat-live server 9141
```

In either mode, a draft typed while offline stays in the entry. Wait
for a seat name and press Enter to send it. Closing a window discards
its draft and any unconfirmed send.

## How a saved message travels

1. [The server](src/room.lm) sends a JSON greeting with the seat name,
   then replays messages in increasing sequence order.
2. [The GTK client](src/main.lm) assigns an ID and keeps a single
   unconfirmed frame. You can edit your next draft while it waits.
3. [The store](src/store.lm) uses bound parameters and a unique ID.
   The server broadcasts a new message after the transaction commits
   and sends an acknowledgment to the sender.
4. A missed acknowledgment triggers a retry with the same ID. The server
   returns the original sequence number without a second broadcast.
   A conflicting body for an existing ID closes that connection.
   The client checks the ID before clearing an unchanged draft.

For example, a client sends the following frame.

```json
{"type":"send","id":"example-1","text":"สวัสดี 🌙"}
```

The sender sees two frames for a new message in an empty database.

```json
{"type":"message","seq":1,"id":"example-1","seat":"Fern","text":"สวัสดี 🌙"}
{"type":"ack","id":"example-1","seq":1}
```

[The protocol](src/messages.lm) accepts IDs of 1–64 ASCII letters,
digits, hyphens or underscores. The client limits drafts to 512 characters.
The server accepts up to 2,048 UTF-8 bytes of single-line text. Both the
input frame and the encoded broadcast must fit in 4,096 bytes. Malformed
frames and database errors close the connection without acknowledging
a write. The client retries every 1.5 seconds while the window stays open.
The replay limit does not bound the outgoing queue for slow clients.

## Run the tests

Install `python3-websockets xvfb xauth` on Ubuntu, then run

```sh
xvfb-run -a python3 tests/peers.py build/release/chat-live
```

The tests use temporary databases and ports. They cover both protocols,
two GTK windows, Thai and Japanese text, emoji, a dropped receipt,
a locked database, restarts and ordered replay. On Linux they also
sample server memory every 500 messages after warmup. The 3,000-message
run fails if the samples span 4 MiB or more.
