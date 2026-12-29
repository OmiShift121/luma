# Luma Chat

A Linux desktop example with two local workspaces, four channels and
a separate draft and history for each channel. Messages live in the
window until you close it. The example uses synthetic conversations.
For a shared room, try the [WebSocket project](live/) in two windows.
Both projects run without a Discord account. Compare the
[features, platforms and Discord integration limits](discord.md).

## Build and run

Use Linux x86-64 with the full Luma compiler, a C linker, `pkg-config`
and GTK 3 development files. On Debian or Ubuntu the GTK package is
`libgtk-3-dev`. From the repository root, run

```sh
make
make -C examples/chat run
```

Choose **Night shift** or **Workshop** at the top and pick a channel
in the sidebar. Press Alt+M to focus the composer. Type some text and
press Enter or Alt+S to send. Try switching channels with a draft in
progress. Each channel keeps its own widgets when hidden.

## Find a message

Press **Alt+F** and type part of a name or message. The first match
is selected as you type. Press Enter or Alt+N for the next one and
Alt+P for the previous one. Search wraps at either end and ignores
case. Press Escape in the search field to clear it and return to
your draft. The search covers the active channel's last 200 lines.
Other channels keep their own queries.

## Install the desktop launchers on Linux

From the repository root, install the offline example for your user.

```sh
make -C examples/chat install PREFIX="$HOME/.local"
```

The application menu entry **Luma Chat Demo** runs `luma-chat`.
To install the shared room as well, first follow its [dependency
instructions](live/README.md#build), including `luma install --locked`.
Then run

```sh
make -C examples/chat install-live PREFIX="$HOME/.local"
luma-chat-live server 9141
```

Open **Luma Chat** from the menu to join that server. Each launch
opens another client window. The launcher leaves server startup and
database selection to you. For a different port, run
`luma-chat-live client PORT` directly.

Both launchers look up their executables on the desktop session's
`PATH`. Include `$HOME/.local/bin` in that path for a user install.
If you run the binaries directly, no menu integration is required.
The default prefix is `/usr/local`. Both targets also accept
`DESTDIR` for packaging. For example, `PREFIX=/usr DESTDIR="$PWD/pkg"`
stages the binaries in `pkg/usr/bin` and launchers in
`pkg/usr/share/applications`. The launchers use the desktop's
`internet-chat` icon.

## How a message reaches the screen

1. [channel](main.lm) builds a text view and entry for one channel. The
   entry's `activate` signal carries the view pointer back to `chatSend`.
   Clicking Send activates that same entry.
2. `gtk_entry_get_text` borrows UTF-8 bytes owned by GTK. Insert the text
   into the buffer before clearing the entry. A message is plain text,
   so typing `<b>hello</b>` displays the literal characters.
3. The entry limits input to 512 characters. The buffer keeps 200 lines
   plus a final empty line. GTK owns the widgets. The test explicitly
   frees the copy returned by `gtk_text_buffer_get_text`.

## Test the window

Run `make -C examples/chat test` on a graphical desktop. For a headless
Linux machine, install Xvfb and xauth and run

```sh
xvfb-run -a make -C examples/chat test
```

The test sends Thai, Japanese and emoji through the GTK signals, checks
that an empty submission does nothing, fills the history and switches
workspaces. It also checks search navigation, accessible names and the
Alt+M, Alt+F and Escape key bindings. It prints `Chat self-test passed`.

After restoring the shared room's packages, run
`make -C examples/chat test-install` with Python 3 and a graphical
display. The test stages both launchers and binaries in a new temporary
directory and runs the GTK tests there. Install `desktop-file-utils` to
also validate the launcher files. Check focus announcements, input
methods and screen readers separately on your desktop.

Try lowering the history limit to 50 lines. Update both occurrences of
201 in `chatSend` to 51, then rerun the test. The remaining assertion in
`checkComposer` still expects 201. Change it to 51 and verify the test
passes again.
