# Pele

`pele.global.js` is [Pele](https://github.com/obsidianmd/pele) 1.7.0 (build from
OpenCode Mobile's `Vendor/Mermaid/`), MIT licensed. It renders Mermaid 12.1.0
diagrams to SVG synchronously with no runtime dependencies.

Feral bundles it as a resource and runs it in one shared offscreen
`WKWebView` (`Feral/Core/Mermaid/MermaidWebViewRenderer.swift`). To refresh:

```sh
curl -L https://cdn.jsdelivr.net/npm/pele@1/dist/pele.global.js -o third_party/Pele/pele.global.js
```

Keep `LICENSE-pele.txt` next to it and confirm the version in the file header.
