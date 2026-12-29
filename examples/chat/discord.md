# Chat features and platform support

The [desktop example](README.md) and the [local WebSocket room](live/)
work without Discord. The room uses its own protocol and SQLite history.
Neither example connects to Discord. The API notes below describe
work a separate integration would need.

## Choose an example

| Feature | Desktop demo | WebSocket room |
| --- | --- | --- |
| Identity | Sample names and a local composer | Eight temporary seats. No accounts or authentication |
| Workspaces and channels | Two workspaces, four channels, separate drafts | One shared room on loopback |
| Messages | Local text only | Plain text or JSON with SQLite. Reconnect and retry with receipts in saved rooms |
| History | 200 lines per channel until close | Latest 100 messages by default. Saved rooms can page through 1,000 cached messages and limit stored rows |
| Search | Current channel | Current page. The query stays in GTK |
| Unread messages | No counter | Count while browsing an older page |
| Edit and delete | Unavailable | Original connection only, while the post is cached. The window offers the most recent post |
| Keyboard access | Search, result navigation, composer and send | Same controls plus paging, editing and deletion in saved rooms |
| Private messages, roles and moderation | Unavailable | Unavailable |
| Uploads, push notifications, voice and video | Unavailable | Unavailable |

## Desktop build coverage

| Target | Build and tests | What remains |
| --- | --- | --- |
| Linux x86-64, Wayland | Both GTK 3 examples run under headless Weston. The staged installation test runs both binaries outside the checkout. | Check actual desktop menus, input methods and a screen reader on a user's session. |
| Linux x86-64, X11 | Both installed binaries and the WebSocket suite pass under Xvfb. | Check desktop launchers and focus with a window manager. |
| Linux ARM64 | The live project currently targets x86-64. | Build both against native GTK, libsoup and SQLite, then run the callback and UI tests on ARM64. |
| Windows, macOS and BSD | No tested chat builds or installers in this example. | Verify native dependencies, callbacks, keyboard behavior and desktop packaging per platform. |

The Linux install targets depend on system libraries and a desktop icon
theme. Search uses GTK's text iterator and a labelled entry. Automated
tests cover accessible names, focus and keyboard shortcuts. They cannot
confirm the quality of speech output.

## Discord API and permissions

| Feature | Identity and API | Limits on a Discord integration |
| --- | --- | --- |
| Sign in and show a profile | A person authorizes an app through [OAuth2](https://docs.discord.com/developers/topics/oauth2) with `identify`. Use [Get Current User](https://docs.discord.com/developers/resources/user#get-current-user). | Profile access does not grant the ability to operate the person's account. Use the browser for authorization. Never request a password or a Discord client token. |
| Servers and channels | A person can grant `guilds` for [Get Current User Guilds](https://docs.discord.com/developers/resources/user#get-current-user-guilds). A bot sees channels where it has [access](https://docs.discord.com/developers/topics/permissions). | A server list grants no message access. Check channel overrides for the bot. |
| Read channel history | An installed bot uses [Get Channel Messages](https://docs.discord.com/developers/resources/message#get-channel-messages) with `VIEW_CHANNEL` and `READ_MESSAGE_HISTORY`. | Use a cursor to request older messages. The privileged [message content intent](https://docs.discord.com/developers/events/gateway#message-content-intent) affects available fields. |
| Live events | A service with a bot identity subscribes to the [Gateway](https://docs.discord.com/developers/events/gateway) with the required guild or direct message intents. | Handle heartbeat acknowledgements, reconnect and resume separately from local room replay. Discard invalid sessions and respect rate limits. |
| Send, edit and delete | A bot uses [message endpoints](https://docs.discord.com/developers/resources/message) under its own identity. In a guild text channel it needs `SEND_MESSAGES`. Threads have a separate send permission. | Edit only the bot's messages. Deleting another author's message requires `MANAGE_MESSAGES`. Files require `ATTACH_FILES`. |
| Direct messages | A bot can participate in its own [DM channels](https://docs.discord.com/developers/resources/user#create-dm). | This cannot mirror a person's inbox. The metadata scope `dm_channels.read` is restricted to approved partners. |
| Voice, video and sharing | A bot would need the [voice protocol](https://docs.discord.com/developers/topics/voice-connections), including supported encryption, and [channel permissions](https://docs.discord.com/developers/topics/permissions) such as `CONNECT` and `SPEAK`. | Voice is unimplemented. Video and screen capture need separate protocol, device, consent and permission testing. |

Keep bot credentials on the operator's service. Store any authorized desktop
tokens in the OS credential store, support revocation and exclude secrets
from logs. Test denied access and a revoked grant before enabling a feature.
Discord [prohibits automating a normal account outside its supported APIs](https://support.discord.com/hc/en-us/articles/115002192352-Automated-User-Accounts-Self-Bots).
