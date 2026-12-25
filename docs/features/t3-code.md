# T3 Code

A palette chat with one thread on the user's own [T3 Code](https://github.com/pingdotgg/t3code) server.
It is the same conversation T3 Code shows: what is typed here appears there, and a reply shows up in
both. **Settings → T3 Code** pairs the Mac and picks the thread; the `T3 Code Chat` command
(`command:t3-chat`) opens it, and so does Tab in the launcher once a thread is
chosen. This feature exists only in this fork.

## Invariants

- **Off out of the box, and off means no connection.** `T3ChatSettings.isEnabled` is the flag.
  `T3ChatCoordinator.applySettings()` drops the command and closes the socket while it is off.
- **Its settings are this Mac's alone.** `T3ChatSettings` keeps its own `UserDefaults` keys, outside
  `AppSettingsKey`, so the address, thread and pairing never enter a backup or settings.json.
- **The access lives in the Keychain and nowhere else.** `KeychainSecretStore.t3Code` holds one item per
  pairing, named by a random `pairingID`. The defaults keep that name and never the token. Settings
  writes the Keychain first and the defaults second, so the main app never sees a pairing without access.
- **It asks for two scopes**, `orchestration:read` and `orchestration:operate`: read threads, and send
  messages. A pairing link that offers more still yields only these.
- **The token is bound to a key.** Every request carries a DPoP proof (RFC 9449) signed with a P-256 key
  made for that pairing, so a copied token is useless without it. The app renews the token before it
  ends. The server ends a pairing nobody used for 30 days.
- **HTTPS only, except to this Mac.** `T3ServerAddress` accepts plain HTTP for loopback alone, and
  redirects are refused, so a code or message never goes to an address the user did not enter.
- **Only the main app holds a connection.** Settings' process pairs and lists threads over HTTP.
- **A message is never lost or doubled in silence.** `T3Outbox` keeps each one on disk until the thread
  itself shows it. The server runs a `commandId` once however often it arrives, so a repeat after a lost
  connection reuses the id. A new `commandId` starts a second run, even with the same `messageId`; only a
  message the server refused gets one. After two minutes, or a relaunch, nothing goes out by itself: the
  chat shows the message as undelivered and the user sends it again or takes it back.
- **Trouble is always on screen.** A lost connection is retried from 0.5 to 30 seconds apart. Ended
  access, a missing thread or an unknown protocol version stops and says what to do.
- **A question can be answered here; an approval or a secret cannot.** Those show a notice that points
  to T3 Code, since the app holds no permission meant for them.

## The connection

`T3ChatManager` owns it. One WebSocket carries a subscription to the thread and the commands beside it.
The server sends a snapshot, then each change with a sequence number, then `synchronized`, which is
when the chat is up to date and queued messages go out. A new connection asks for what came after the
last sequence, so a reconnect does not load the thread again. Streamed text arrives as chunks with an
offset; one that does not fit drops the position and loads a new snapshot.

The server writes at least every 20 seconds. After 45 silent seconds the socket is replaced, which is how
a line that died while the Mac slept is noticed. Waking the Mac and opening the chat also reconnect.

It speaks orchestration protocol 2. `T3Client.serverName(at:)` refuses another version at pairing, and
fields or events it does not know are ignored.

## The screen

`T3ChatScreen` uses the palette's search field as the composer and `ChatTranscriptView` for the thread.
`T3Transcript` maps the thread to `ChatMessage`: the last 80 messages, failed runs, undelivered messages
and a shortened version of notes that other agents wrote into the thread. Tool calls stay in T3 Code.

Tab in the launcher opens it with the typed text as an unsent draft, and Tab again goes on to Quick AI.
See [palette.md](palette.md#navigation) for where a draft goes.

While a question is open its options are the rows: ↑ and ↓ move, ↵ or ⌘1 to ⌘9 answers, and typed text
answers in the user's own words. Where several can be chosen, ↵ ticks and ⌘↵ sends.

| Key     | Action                                           |
| ------- | ------------------------------------------------ |
| `↵`     | Send, or answer the question                     |
| `⌘.`    | Stop the agent                                   |
| `⌘R`    | Send the undelivered message again, or reconnect |
| `⌃X`    | Take the undelivered message back to the field   |
| `⇧⌘C`   | Copy the last response                           |
| `⌥⌘,`   | T3 Code settings                                 |

## Ending access

**Disconnect** deletes the Keychain item. The app's scopes cannot end its own session on the server, so
that is done in T3 Code's settings.
