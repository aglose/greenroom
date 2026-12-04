# viewsapp: a View-based screen for the inspector

The engine's test app is all Compose: its Views are one `AndroidComposeView`. This one is plain Views (no AndroidX)
so the inspector's Views layer, the join of the two trees and a large tree can be tried:

- a bar of buttons: **Menu** opens a popup menu (a second window), **Dialog** an alert dialog (another),
  **Scroll** keeps the list scrolling a few pixels a frame until **Stop**;
- a check box, a **Hold me** button that says "Held" only after a long press (and "Tapped, not held" after a tap), a field with a hint, a text view turned, moved and half see-through, and a small red target with no
  label (an accessibility problem);
- a list of 150 rows, a text and a button each: about 470 accessibility nodes and as many views.

```bash
testapps/viewsapp/build.sh /tmp/viewsapp        # prints /tmp/viewsapp/views-app.apk
GREENROOM_STATE=$(mktemp -d) GREENROOM_ENGINE=... .build/debug/Greenroom --background --agent-check \
  --inspector-perf-check "$(mktemp -d)" /tmp/viewsapp/views-app.apk Scroll
.build/debug/Greenroom --background --inspect-check "$(mktemp -d)" /tmp/viewsapp/views-app.apk Menu
```

It needs the Android SDK (build-tools and the android-36 platform) and a JDK; nothing is downloaded.
