VoxAtl
======

Drag VoxAtl.app into Applications, then open it. It serves the panel on
127.0.0.1 and opens it in your browser — that is how the audio modules load
(a file:// page cannot). Quit VoxAtl to stop the server.

Microphone: the panel runs on loopback, which browsers treat as a secure
context, so the prompt appears the first time you press ENGAGE (or Space).

If a page says VoxAtl is already running, close the old browser tab and the
old copy of the app first.

The panel is served with `Cache-Control: no-store`, so a reload always fetches
the stylesheet that came with the copy you are running, never one the browser
kept from an earlier build.

What this build met before it was packaged — which checks ran and what each one
found — is in the app itself: `VoxAtl.app/Contents/MacOS/VoxAtl --record` prints
it, and `--about` opens it as a page.
