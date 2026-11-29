# speech_to_text 7.4.0, patched for MyMaus

A copy of [speech_to_text 7.4.0](https://pub.dev/packages/speech_to_text/versions/7.4.0) (BSD 3-Clause, see `LICENSE`) with one change in `android/src/main/kotlin/com/csdcorp/speech_to_text/SpeechToTextPlugin.kt`:

- The upstream plugin leaves out `RecognizerIntent.EXTRA_LANGUAGE` when the requested language equals the phone's language, so the recognition service falls back to its own default, which is often English. The patched plugin always sends the language. An empty `localeId` sends none and leaves the choice to the service.

The example app, tests and the standalone Gradle files of the upstream package are left out.
