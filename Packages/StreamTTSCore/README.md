# StreamTTSCore (vendored)

Vendored copy of the `StreamTTSCore` library from
[joostmbakker/StreamTTS](https://github.com/joostmbakker/StreamTTS), pinned to
commit `da1c4bc78c11c606bc7caaf4b960a950582559dd`.

- License: MIT (see `LICENSE`). Copyright (c) 2026 Joost Bakker.
- Only the upstream core target and its tests are kept. The Google Cloud and
  ElevenLabs adapters, generated gRPC code and their dependencies are not
  vendored.
- Sources under `Sources/StreamTTSCore` and tests under
  `Tests/StreamTTSCoreTests` are upstream files, unmodified.
- `Package.swift` is our packaging adaptation: the upstream package declares
  external gRPC/protobuf dependencies for the adapters we do not vendor, so we
  expose just the `StreamTTSCore` library.
