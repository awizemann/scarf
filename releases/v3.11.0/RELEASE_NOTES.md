# Scarf v3.11.0

**Chat now shows the images Hermes refers to, right in the reply, on the Mac and in ScarfGo.** Scarf also supports Hermes v1.1.0. The image feature was designed by @johnkiniston in gh#153 — thank you, John.

## Images in chat replies (gh#153)

When a finished reply mentions an image, Scarf shows it directly under the line it came from. Click or tap it to open it full size.

- **Files on your Hermes machine** load straight away. That covers Hermes's `MEDIA:/path` tags, plain file paths, and markdown images such as `![chart](/tmp/chart.png)`. Scarf reads them over the same connection the window already uses, and refuses a file that is itself a link to another file.
- **Web images** ask first, once per site: **Load Once** shows it for this chat until Scarf restarts, and **Always Allow** remembers the site for that server. Loading an image tells the site you viewed the reply, so nothing is fetched until you say so.
- **Never loaded:** plain `http://` addresses, SVG files, `file://` links, and anything over 20 MB.
- **Saving:** on the Mac, the viewer has **Share** and **Save…**, and saving always writes the original file to your Mac, whichever machine Hermes runs on. In ScarfGo it has **Share** and **Save to Photos**, which asks only for permission to add photos, never to read your library.
- Long chats stay light: at most three images load at a time, and each picture keeps only a small preview in memory.

Images appear once a reply has finished arriving, and come back when you reopen the chat. No newer Hermes is needed.

## ScarfGo: a bigger message field

The message field now has its own full-width line, with the tools on a row underneath: attach on the left, and the mic, Live Voice, Stop and Send on the right.

## Hermes v1.1.0

- **Skills Hub (v1.1.0+).** Hermes no longer searches skills.sh or ClawHub, so Scarf stops offering them. Skills that Hermes marks as revoked, or whose source it no longer searches, are shown as problems under Updates, never as updates.
- **Plugins (v1.1.0+).** If Hermes refuses to disable or remove a plugin because another profile is using it, Scarf reports the refusal instead of treating it as done.
- **Curator (v1.1.0+).** A purge that removes some skills before stopping now counts as a partial success, and Hermes's rollback hint is no longer listed as a skill.
- **New settings (v1.1.0+ only):** Suggest Scheduled Jobs, Private Account Usage, and Allow "Always" in Shared Chats.

## Under the hood

- Scarf checks that Hermes v1.1.0 sends only text in chat messages, and tests make sure any image or attachment blocks a future Hermes sends are skipped safely.
- The new Mac texts are translated into all six languages.
- Images in chat were tested end to end against a real Hermes v1.1.0 install, on the Mac and in ScarfGo over SSH.

## Upgrade notes

- Updates arrive via Sparkle's built-in updater; or grab the zip from this release.
- macOS 15.0+ (Apple Silicon and Intel).
- Compatible with Hermes v0.6.0 through v1.1.0. Features named above need the Hermes version given next to them.
- The ScarfGo changes arrive with the next ScarfGo build.

## Privacy

Scarf for macOS collects **usage statistics** (event names + fixed-vocabulary properties, never content, paths, or hostnames) to guide development. A random per-install identifier is stored on your Mac and sent only as a hash, so active installs can be counted and followed over time without knowing who you are. Opt out any time in **Settings → Advanced → Usage Analytics**. ScarfGo for iOS collects nothing. Details in the [Privacy Policy](https://awizemann.github.io/scarf/privacy/). Web images in chat are fetched from their site only after you allow it, as described above. The one voice feature that sends data to a third party is [Live Voice (GPT-Live mode)](https://github.com/awizemann/scarf/wiki/Chat#voice-conversation-mac-and-scarfgo), and only when you start it: your voice streams directly from your Mac or phone to OpenAI, with recent chat messages as context and Hermes's replies so the voice can speak them, and both apps ask before the first session.
