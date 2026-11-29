# Contributing to MyMausApp

Thanks for wanting to help. MyMausApp is small on purpose, so the most useful contributions make the app calmer and clearer, not bigger.

Everyone taking part follows the [Code of Conduct](CODE_OF_CONDUCT.md).

## Before you start

- **Bugs:** open an issue with your phone and OS version, your OpenMausBot version, what you did, what you expected and what happened. Screenshots or a short recording help a lot. Remove pairing codes, addresses and anything private first.
- **Features and visible UX changes:** open an issue first and describe the moment it helps: who is holding the phone, what the agent is doing, and why it can't wait until they're back at the computer. We'll agree on the shape before you write code.
- **Small fixes** (typos, crashes, layout glitches, tests) can go straight to a pull request.

## The No.1 UX checklist

Every change that shows up on screen should pass these:

- [ ] **It shows what needs the user and hides the rest.** Internal progress, tool calls and diagnostics stay out of the chat unless the user has to act on them.
- [ ] **It doesn't add a remote control.** Settings and switches that belong on the computer stay on the computer. If a choice can have a good default, use the default.
- [ ] **Gestures over menus.** Prefer a gesture people already know from messengers to a new button or long-press menu.
- [ ] **Secrets never pass through the chat.** Passwords stay in the agent's browser, keys are sealed for the computer, and nothing secret goes into logs or screenshots.
- [ ] **It works folded and unfolded.** Check a phone, the cover screen of a foldable and the split layout on a large screen.
- [ ] **It reads in both languages.** Every new string goes through `tr('한국어', 'English')` in [`lib/app_language.dart`](lib/app_language.dart). If you can't write Korean, put the English in both places and say so in the pull request, and we'll fill it in.
- [ ] **Light and dark, and the skins.** Use the colours from the current skin instead of fixed values.

## Development

You need Flutter 3.41 or newer, the Android SDK and/or Xcode, CMake, and [OpenMausBot](https://github.com/milind-soni/OpenMausBot) to connect to. The encryption library builds native code, so CMake has to be on your `PATH` for builds and for `flutter test`:

```sh
export PATH="$HOME/Library/Android/sdk/cmake/<version>/bin:$PATH"
flutter pub get
flutter analyze
flutter test
```

To try a change against a real server without touching your own data, start the isolated QA server:

```sh
tools/qa-server.sh start           # or: start --demo for the README's demo agents
tools/qa-server.sh stop <datadir>
```

Changes to pairing, the encrypted relay, events or cards should also be checked against a real server as described in [docs/qa/protocol.md](docs/qa/protocol.md).

## Pull requests

- Keep each pull request to one change. Split refactors from behaviour changes.
- Add or update tests for what you change. Widget tests live next to the feature's other tests in `test/`.
- `flutter analyze` must be clean and `flutter test` must pass.
- For anything you can see, attach before and after screenshots, or a short recording for motion and gestures. Include a foldable or tablet shot when the layout changes.
- Explain the user moment the change is for, not just what the code does.
- Write commit messages as one clear line that says what changes for the user. Korean or English are both fine.

## Scope

- MyMausApp talks to the OpenMausBot server you run yourself. Integration with the paid MausBot Cloud (My Cloud) is out of scope.
- Follow the server's public protocol. If the server doesn't send something yet, open an issue upstream instead of working around it in the app.

## Code you contribute

- Only contribute code you wrote yourself or code under a license compatible with Apache-2.0, and say where it came from.
- If you adapt code from [OpenMausBot](https://github.com/milind-soni/OpenMausBot), note the source file and commit in a comment and add it to [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
- Never copy code, text, images or other assets from closed-source apps, including the official OpenMausBot mobile apps.
- Don't use the OpenMausBot or MausBot names or mascot as MyMausApp's own branding.

By opening a pull request you agree that your contribution is licensed under the [Apache License 2.0](LICENSE), the same as the rest of the project.
