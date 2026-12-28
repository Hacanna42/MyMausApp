<div align="center">

<img src="docs/media/app-icon.png" width="96" alt="MyMausApp icon">

# MyMausApp

**The alternative mobile companion for [OpenMausBot](https://github.com/milind-soni/OpenMausBot).**<br>
Open source, built UX-first for the agents running on your Mac.

[![Flutter](https://img.shields.io/badge/Flutter-3.41-02569B?logo=flutter&logoColor=white)](https://flutter.dev)
[![Platforms](https://img.shields.io/badge/platforms-Android%20%7C%20iOS-1A7A48)](#getting-started)
[![License](https://img.shields.io/badge/license-Apache--2.0-blue)](LICENSE)
[![Philosophy](https://img.shields.io/badge/philosophy-No.1%20UX-F2B33D)](#philosophy-no1-ux)

<a href="https://github.com/user-attachments/assets/a04eee59-9d39-4536-b0e3-977badb58c2e"><img src="docs/media/film-preview.gif" alt="The 44-second MyMausApp film: swipe to reply, the unfolded split view, the Updates sheet, one-tap approvals, signing in through the agent's browser, answering a question, routines, sealed API keys and color themes" width="100%"></a><br>

</div>

---

## Why MyMausApp

I run [OpenMausBot](https://github.com/milind-soni/OpenMausBot) on my MacBook as the server for my agents, and I talk to them from my phone all day. The official mobile app isn't open source, so there was no way to fix what bothered me or shape it around how I actually use it.

OpenMausBot itself is open source, though. MyMausApp is a new client written against the server code in its public repository: the same pairing, the same end-to-end encrypted relay, the same events and cards. Your computer, your agents and your data stay exactly where they are. Only the app in your hand is different.

> MyMausApp is an independent project. It isn't affiliated with or endorsed by the OpenMausBot maintainers.

## Philosophy: No.1 UX

User experience comes first, ahead of feature count.

Most mobile apps for developer tools hand you every remote control the desktop has. The screen gets busy, everything looks equally important, and a quick check-in turns into a hunt through menus.

MyMausApp assumes the heavy work happens on the computer running the server. The phone is for the moments when an agent needs **you**, so it shows those moments and keeps everything else quiet and good-looking.

- **Show what needs you, hide the rest.** Tool calls, steps and other internal progress stay out of the chat unless there's something for you to act on.
- **One tap to whatever needs you.** Approvals, questions and sign-ins from every agent are collected in one place.
- **Gestures over menus.** If a messenger already taught you a gesture, it works here too.
- **Secrets never pass through the chat.** Passwords stay in the agent's browser. API keys go straight to your computer.
- **Fit the device in your hand.** One chat on a small screen, the list and the chat side by side on a big one.

## Design highlights

### A quiet chat
Unlike the official app, MyMausApp doesn't list every search, file read and shell command your agent runs. You see what you asked and what the agent answered. The work behind it only shows up when it needs a decision from you.

### It calls you when it matters
Agents that need you are marked **Your turn** on the home screen. The **Updates** sheet gathers every approval, question and sign-in across all your agents, with chats to review below them. Inside a chat, a small chip says how many *other* chats are waiting. Open one from either place and the app scrolls to the card that needs you and highlights it.

### Cards you answer with a tap
- **Approvals** show what the agent wants to run, with Allow and Deny, or a longer allow for the session or that exact command. Your answer stays on the card together with the device it came from, so later you can see what was approved, and from where.
- **Questions** turn the agent's choices into buttons, and you can still type your own answer.

### Sign-ins without sharing a password
When an agent needs you to sign in somewhere, the card shows a live preview of the agent's own browser with the line *Don't type passwords in the chat.* Tap **Open the bot's browser**, take control, sign in on the real page, then tap **Done**. The password never touches the conversation.

### Secure credential cards
When an agent asks for an API key, the card seals it on your phone with HPKE for the paired computer, bound to that agent, task and card. It's delivered straight to your Mac and never shows up in the transcript.

### Computer and VM cards
When an agent works on a desktop or a VM, its card shows a still of that screen, and you can open a live view. Control is an explicit grant from your computer, scoped to that one conversation.

### Swipe left to reply
Slide any message to the left to quote it. A light vibration marks the point where letting go replies, and the message springs back. There's no long-press menu to dig through.

### Also made for foldables
On a folded phone or the cover screen, you get one chat at a time. Unfold it and the agent list and the chat sit side by side, split along the hinge so nothing is cut in half. The conversation you were in stays open through the fold.

## Screenshots

<table>
  <tr>
    <td align="center"><img src="docs/media/shots/phone-home.png" width="190" alt="Home"><br><sub>Home · who needs you</sub></td>
    <td align="center"><img src="docs/media/shots/phone-updates.png" width="190" alt="Updates sheet"><br><sub>Updates · everything waiting</sub></td>
    <td align="center"><img src="docs/media/shots/phone-approval.png" width="190" alt="Approval card"><br><sub>Approve in one tap</sub></td>
    <td align="center"><img src="docs/media/shots/phone-question.png" width="190" alt="Question card"><br><sub>Answer with a tap</sub></td>
  </tr>
  <tr>
    <td align="center"><img src="docs/media/shots/phone-sign-in.png" width="190" alt="Sign-in card"><br><sub>Sign-in card · live preview</sub></td>
    <td align="center"><img src="docs/media/shots/phone-browser.png" width="190" alt="Agent browser"><br><sub>The agent's browser</sub></td>
    <td align="center"><img src="docs/media/shots/phone-swipe-reply.png" width="190" alt="Swipe to reply"><br><sub>Swipe left to reply</sub></td>
    <td align="center"><img src="docs/media/shots/phone-replied.png" width="190" alt="Reply quote"><br><sub>Quoted in the chat</sub></td>
  </tr>
</table>

<table>
  <tr>
    <td align="center" width="24%"><img src="docs/media/shots/foldable-cover.png" width="190" alt="Cover screen"><br><sub>Folded · one chat</sub></td>
    <td align="center"><img src="docs/media/shots/foldable-open-scout.png" width="300" alt="Unfolded, sign-in"><br><sub>Unfolded · list and chat side by side</sub></td>
    <td align="center"><img src="docs/media/shots/foldable-open-forge.png" width="300" alt="Unfolded, approval"><br><sub>Split along the hinge</sub></td>
  </tr>
</table>

<sub>All agents, chats, people, businesses and prices in the screenshots and the film are made up for the demo, including Neibor, the coworking site Scout signs in to. Real place, airline and service names appear only as examples. See <a href="#reproducing-the-demo">Reproducing the demo</a>.</sub>

## Features

- **Pairing:** computer address and code, a QR code (camera or a saved photo) or a pairing link. Works on your private network or through the MausBot Relay with end-to-end encryption. Save several computers and switch between them.
- **Chats:** agents, groups and threads, streaming replies, Markdown, swipe-to-reply, link previews, photos and files with in-app previews, and sharing into an agent from other apps.
- **Cards:** approvals, questions, sign-ins with the agent's live browser, secure credentials, computer and VM screens, app and widget cards.
- **Voice:** dictation in Korean and English, push-to-talk, live calls with an agent, and read-aloud with your computer's voices. Dictation updates the current phrase in place. Tap the mic again to add another phrase to your draft.
- **Your agents on the go:** routines with a calendar, webhooks, activity, apps, memory, profile, instructions and approval level, appearance, AI usage, and a pause switch for one agent or all of them.
- **Staying in touch:** device notifications you can answer inline while connected, a history of past alerts, Android home-screen widgets (including the ones your agents make), and an encrypted offline copy of recently opened chats.
- **Looks:** skins, a split layout for tablets and foldables, English and Korean.

MyMausApp doesn't include the paid MausBot Cloud (My Cloud) integration. It connects to the OpenMausBot server you run yourself.

On supported computers, open **Settings → Notifications → Notification history** to find a missed alert. **Settings → Connect & manage** shows AI usage and pause controls. Open **Routines → Webhooks** to connect an external service. Copy the address before closing the dialog. Treat it like a password.

## Getting started

### What you need

- [OpenMausBot](https://github.com/milind-soni/OpenMausBot) running on your computer. See its [self-hosting guide](https://github.com/milind-soni/OpenMausBot/blob/83d18e3af95960a9791aacd662c0d6e38a929934/docs/self-hosting.md) for phone pairing.
- Flutter 3.41 or newer, plus the Android SDK and/or Xcode.
- CMake and a C/C++ compiler. The encryption library (`webcrypto`) builds native code. On a Mac, the CMake that ships with the Android SDK works:

  ```sh
  export PATH="$HOME/Library/Android/sdk/cmake/<version>/bin:$PATH"
  ```

### Build and run

```sh
flutter pub get
flutter run                     # on a connected device or emulator
flutter build apk --debug       # build/app/outputs/flutter-apk/app-debug.apk
flutter build ios --simulator   # build/ios/iphonesimulator/Runner.app (iOS 15+)
```

Open the app, enter your computer's address or scan its pairing QR code, check that it's the right computer, and pair. Addresses on the same network and HTTPS addresses both work.

### Checks

```sh
flutter analyze
flutter test
```

Protocol and interoperability tests against a real server are described in [docs/qa/protocol.md](docs/qa/protocol.md) (in Korean).

## Reproducing the demo

The screenshots and the film come from an isolated test server staged with made-up agents. You can run the same demo on a Mac with OpenMausBot installed:

```sh
tools/qa-server.sh start --demo                  # temp data dir, fake engines, demo agents, pairing code
python3 -I tools/demo/stage.py live <datadir>    # leave cards waiting for you
node tools/demo/sign-in-page.mjs <datadir>       # after opening Scout's browser: show the made-up sign-in page
tools/qa-server.sh stop <datadir>
```

You need Node.js 23.6 or newer for the fake engines. The server never touches your real OpenMausBot data or ports. Everything the agents say is written in [tools/demo/scenes.json](tools/demo/scenes.json). Quill's follow-ups under `extra` are typed by hand in the app, so the film can show them arriving.

## Project layout

```text
lib/
  home/         home screen, agent list, Updates sheet, split layout
  chat/         transcript, composer, cards, attachments, swipe-to-reply
  connection/   pairing, encrypted relay (Noise), sealed credentials (HPKE)
  remote/       the agent's browser and computer screens
  voice/        dictation, push-to-talk, live calls, read-aloud
  features/     routines, activity, apps, memory, agent profile
  settings/     settings, skins, diagnostics
  share/        sharing into an agent from other apps
test/           widget, protocol and encryption tests
tools/          isolated QA server, fake engines, demo staging
docs/           QA notes and the README media
```

## Contributing

Issues and pull requests are welcome. Please read [CONTRIBUTING.md](CONTRIBUTING.md) first. In short:

1. For a new feature or a visible UX change, open an issue first and describe the moment it helps.
2. Keep to the No.1 UX rules: show what needs the user, hide the rest, no new remote controls.
3. Run `flutter analyze` and `flutter test`, and add tests for what you change.
4. Attach before and after screenshots, or a short recording, for anything you can see.

Everyone taking part follows the [Code of Conduct](CODE_OF_CONDUCT.md).

## License

MyMausApp is © 2026 [hacanna42](https://github.com/hacanna42), released under the [Apache License 2.0](LICENSE). Copies and forks keep the [NOTICE](NOTICE) file, as the license asks.

Some parts are adapted from [OpenMausBot](https://github.com/milind-soni/OpenMausBot), which is also Apache-2.0. [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) lists them, together with the fonts and the patched `speech_to_text` plugin.

OpenMausBot, MausBot and the MausBot mascot are trademarks of Supamaus Software Private Limited. They're named here only to say which server this app works with. The star mascot in MyMausApp is its own.
