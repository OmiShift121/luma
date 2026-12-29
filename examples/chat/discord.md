# What a Discord integration could do

The [desktop example](README.md) and the [local WebSocket room](live/)
work without Discord. The room uses its own protocol and SQLite history.
None of the rows below connects to Discord today.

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
