import { describe, expect, it } from "vitest";
import { highlightCodeBlocks } from "../src/highlight";
import { renderMarkdown } from "../src/markdown";

function renderInto(markdown: string): HTMLElement {
  const root = document.createElement("div");
  root.innerHTML = renderMarkdown(markdown);
  return root;
}

describe("highlightCodeBlocks", () => {
  it("给 swift 代码块加 hljs 与 language 类", () => {
    const root = renderInto("```swift\nlet a = 1\n```");
    highlightCodeBlocks(root);

    const code = root.querySelector("code")!;
    expect(code.className).toContain("hljs");
    expect(code.className).toContain("language-swift");
  });

  it("高亮后保留代码文本", () => {
    const root = renderInto("```swift\nlet a = 1\n```");
    highlightCodeBlocks(root);

    expect(root.querySelector("code")!.textContent).toContain("let a = 1");
  });

  it("跳过已带 data-highlighted 的元素", () => {
    const root = document.createElement("div");
    root.innerHTML =
      '<pre><code class="language-swift" data-highlighted="yes">let a = 1</code></pre>';
    highlightCodeBlocks(root);

    const code = root.querySelector("code")!;
    expect(code.className).not.toContain("hljs");
    expect(code.getAttribute("data-highlighted")).toBe("yes");
  });

  it("处理多个代码块", () => {
    const root = renderInto("```swift\nlet a = 1\n```\n\n```js\nconst b = 2\n```");
    highlightCodeBlocks(root);

    const codes = root.querySelectorAll("pre code");
    expect(codes).toHaveLength(2);
    codes.forEach((code) => expect(code.className).toContain("hljs"));
  });
});
