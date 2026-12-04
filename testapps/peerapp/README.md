# peerapp: a second app for a device several apps share

The engine's test app has a screen for another app (`apksim://crossapp`): it asks the package `dev.apksim.peer` a
question with `startActivityForResult`, tries an activity of it that is not exported, opens its launcher activity,
binds its service and calls it through AIDL, uses its content provider and pings its receiver. This is that package,
here so `--shared-check` has it (docs/CHECKS.md): the engine's own fixture (apksim's `testapks/composeapp/peer`, as
of the release `engine.lock` names), which no release has as an APK. Plain framework views, no libraries. When the
engine's test app asks more of it, copy the fixture again: the two must agree, the AIDL files above all.

- **MainActivity**, exported, the launcher's: says whether it sees the test app (it must not: it has no `<queries>`).
- **AnswerActivity**, exported, action `dev.apksim.peer.ANSWER`: shows the question it was asked; **Answer** finishes
  with `RESULT_OK` and the extras `answer` = `42` and `from` = its package, **Decline** with `RESULT_CANCELED`.
- **SecretActivity**, not exported: another app's intent for it is refused.
- **PeerService**, exported, action `dev.apksim.peer.BIND` (`IPeerService`, `IPeerCallback`); **PrivateService**, not
  exported: a bind is refused.
- **PeerProvider**, exported, authority `dev.apksim.peer.notes`; **SecretProvider**, neither exported nor granting.
- **PingReceiver**, exported: answers `dev.apksim.peer.PING` with `dev.apksim.peer.PONG`.

`build.sh` also makes `quiet-app.apk` beside it: the package `dev.apksim.quiet`, whose manifest
(`AndroidManifest-quiet.xml`) has **PeerService**, **MainActivity** for the action `dev.apksim.quiet.SHOW` alone, and
a launcher alias it disables, as an app that hides its icon has: so no launcher activity, to Greenroom and to the
engine. `--shared-check` takes it from the peer's folder: what `apps` says of an app with no screen, started in the
background for a bind or `apps open`, left there when it is chosen or resumed, and in front only with the screen
another app opens.

And `host-app.apk`: the package `dev.apksim.host` (`AndroidManifest-host.xml`, `src-host`), which targets 28, names
no app in `<queries>`, and in its first activity's `onCreate` looks for `dev.apksim.quiet` and binds its service, as
an app that depends on a companion app does. Its screen says what that first line saw (`at start: installed yes,
bind true`) and whether the service connected; **Open the companion** opens the quiet app's one screen.
`--shared-check` launches it with the quiet app, alone and then made a device of, and the other way round (issue
219).

```bash
testapps/peerapp/build.sh /tmp/peerapp          # prints /tmp/peerapp/peer-app.apk
.build/debug/Greenroom --background --shared-check "$(mktemp -d)" "$GREENROOM_APK" /tmp/peerapp/peer-app.apk
```

It needs the Android SDK (build-tools and the android-36 platform) and a JDK; nothing is downloaded.
