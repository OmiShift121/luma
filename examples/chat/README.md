# Luma Chat

A Linux desktop example with two local workspaces, four channels and
a separate draft and history for each channel. Messages live in the
window until you close it. The example uses synthetic conversations.
For a shared room, try the [WebSocket project](live/) in two windows.
Both projects run without a Discord account. See the [Discord API and permission map](discord.md) for integration limits.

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
workspaces. It prints `Chat self-test passed`. Check keyboard input methods,
display scaling and screen readers separately on a real desktop.

Try lowering the history limit to 50 lines. Update both occurrences of
201 in `chatSend` to 51, then rerun the test. The remaining assertion in
`checkComposer` still expects 201. Change it to 51 and verify the test
passes again.
