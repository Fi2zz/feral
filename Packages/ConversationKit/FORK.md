# ConversationKit (Feral fork)

Vendored from [peterfriese/ConversationKit](https://github.com/peterfriese/ConversationKit)
at commit `006433dba2f206377b21256d1422523e02cdc04d` (2026-07-01).

License: Apache-2.0 (see `LICENSE`). Upstream copyright and license headers are
kept in every source file.

## Why this fork exists

Feral uses ConversationKit's **"Push and Pin" scroll behavior**:

- on send, scroll the new user message to the top;
- keep pinning that message while the answer streams;
- stop pinning as soon as the user drags.

The original logic lives inside `ConversationView` and is not reusable on its own,
so this fork adds `ConversationScrollPin` under `Sources/ConversationKit/Scroll/`.
Feral's `ChatScrollSurface` consumes that primitive and combines it with the
bottom-follow / keyboard / conversation-switch behavior it already needs.

## Local changes

- Added `ConversationScrollPin`.
- Vendored only the package sources, tests, manifest, README and license
  (upstream examples are not included).
