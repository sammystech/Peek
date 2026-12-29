# Peek

Ask about anything on your Mac's screen. Drag the menu bar icon onto something, or double-tap ⌘, and ask. Peek looks at the screen, answers next to it, points at what it means, and can do the steps for you if you say yes.

**[Download Peek](https://github.com/sammystech/Peek/releases/latest)** (Apple silicon, macOS 26 or later)

## Set up

1. Open the download, drag Peek to Applications and open it.
2. The setup page walks you through it: connect Claude or ChatGPT, allow Accessibility and Screen Recording, then press **Check it works**.

On macOS 27.3 and later, Accessibility is called **System & App Protection Override**, and macOS shows no pop-up for it. Peek opens the page and an arrow shows you what to press. Click **+**, choose Peek in Applications, then click **Override System Protections**.

Peek uses the official command line tools, [Claude Code](https://code.claude.com/docs) or [Codex](https://github.com/openai/codex), and installs one if you don't have it. You sign in on Anthropic's or OpenAI's own page, and Peek never sees your password or keys.

- **Claude:** Connect signs in with an Anthropic Console account, which is billed by use. Anthropic [doesn't allow](https://code.claude.com/docs/en/legal-and-compliance) other people's apps to offer Claude plan sign-in.
- **ChatGPT:** Connect signs in with your ChatGPT plan through Codex.

## What it does

- **Ask by typing or talking.** Double-tap ⌘ to type. Hold the second tap to talk.
- **A real conversation.** Click the microphone and just talk. Speak over Peek and it stops and listens, with or without headphones.
- **Points at things.** Answers can outline the button or text they mean.
- **Does things for you.** It offers, you say yes, it clicks and types. Your own click, key or Esc stops it.
- **Its own window** keeps your chats, in `~/.peek/chats.json` on your Mac.
- **Natural voice.** Optional, about 2 GB, runs on your Mac. Without it, Peek uses the Mac's built-in voice.

## Before you turn on Bypass permissions

Peek normally asks before it does anything, and again before it sends, deletes or buys. **Bypass permissions** (off by default, in Settings, and you have to approve two warnings to turn it on) removes both questions. Text on your screen, such as a web page or an email, could then trick it into doing something you didn't want. It still never types passwords. Leave it off unless you're watching.

## Privacy

A screenshot is taken when you ask a question or start a task, and goes to the AI service you connected. Turn that off with "See my screen". Speech is turned into text on your Mac. Peek has no server, no analytics and no ads.

## Build it yourself

```bash
./build.sh install
```

Needs Xcode 27. `FAST=1` skips optimizing. Name, colors and mark are in `Sources/Brand.swift`.

`Peek --check` runs the logic tests, `--render <folder>` draws every screen to PNG, `--setup` runs the real sign-in check.

## Credits

The permission guide follows System Settings the way [PermissionFlow](https://github.com/jaywcjlove/PermissionFlow) (MIT) does. [Chatterbox Turbo](https://github.com/resemble-ai/chatterbox) by Resemble AI (MIT) and [mlx-audio](https://github.com/Neywa-Labs/mlx-audio) (MIT) power the voice. The sample voices in `Resources/voices` were made with [Kokoro](https://huggingface.co/hexgrad/Kokoro-82M) (Apache 2.0).

Peek is an independent project. It isn't made by, or affiliated with, Anthropic or OpenAI. Claude and ChatGPT are their trademarks. MIT license.
