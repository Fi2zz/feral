import { describe, expect, it, vi } from "vitest";
import { bindLinks, enhanceCodeBlocks, renderMarkdown } from "../src/markdown";

function renderInto(markdown: string): HTMLElement {
  const root = document.createElement("div");
  root.innerHTML = renderMarkdown(markdown);
  return root;
}

describe("renderMarkdown", () => {
  it("渲染 GFM 表格", () => {
    const html = renderMarkdown("| a | b |\n| - | - |\n| 1 | 2 |");
    expect(html).toContain("<table>");
    expect(html).toContain("<th>a</th>");
    expect(html).toContain("<td>1</td>");
  });

  it("渲染引用块", () => {
    expect(renderMarkdown("> 引用")).toContain("<blockquote>");
  });

  it("渲染嵌套列表为两层 ul", () => {
    const root = renderInto("- 外层\n  - 内层");
    expect(root.querySelectorAll("ul")).toHaveLength(2);
  });

  it("单换行输出 br", () => {
    expect(renderMarkdown("第一行\n第二行")).toContain("<br");
  });

  it("渲染任务列表并保留勾选状态", () => {
    const root = renderInto("- [x] 完成\n- [ ] 未完成");
    const boxes = root.querySelectorAll('input[type="checkbox"]');
    expect(boxes).toHaveLength(2);
    expect(boxes[0]).toHaveAttribute("checked");
    expect(boxes[1]).not.toHaveAttribute("checked");
  });

  it("剥除 script 标签", () => {
    const html = renderMarkdown("<script>alert(1)</script>");
    expect(html).not.toContain("<script");
  });

  it("剥除 img 与事件属性", () => {
    const html = renderMarkdown('<img src=x onerror="alert(1)">');
    expect(html).not.toContain("<img");
    expect(html).not.toContain("onerror");
  });

  it("剥除 javascript: 链接", () => {
    const html = renderMarkdown("[x](javascript:alert(1))");
    expect(html).not.toContain("javascript:");
  });

  it("保留 http(s) 链接", () => {
    expect(renderMarkdown("[x](https://example.com)")).toContain(
      'href="https://example.com"',
    );
  });

  it("只保留 http(s) 链接协议", () => {
    const html = renderMarkdown(
      "[m](mailto:a@example.com) [p](//example.com) [d](data:text/html,x) [r](/local)",
    );
    expect(html).not.toContain("mailto:");
    expect(html).not.toContain("//example.com");
    expect(html).not.toContain("data:");
    expect(html).not.toContain('href="/local"');
  });

  it("剥除 style 与 iframe", () => {
    const html = renderMarkdown(
      "<style>body{display:none}</style><iframe src=\"https://evil.test\"></iframe>",
    );
    expect(html).not.toContain("<style");
    expect(html).not.toContain("<iframe");
  });
});

describe("enhanceCodeBlocks", () => {
  it("在 pre 外包一层带复制按钮的 wrapper", () => {
    const root = renderInto("```swift\nlet a = 1\n```");
    enhanceCodeBlocks(root, () => {});

    const wrapper = root.querySelector("div.code-block");
    expect(wrapper).not.toBeNull();
    const button = wrapper!.querySelector("button[data-copy]");
    expect(button).not.toBeNull();
    expect(root.querySelector("pre")!.querySelector("button")).toBeNull();
  });

  it("点击复制 pre 的纯文本内容，按钮文字不混入", () => {
    const root = renderInto("```swift\nlet a = 1\n```");
    const onCopy = vi.fn();
    enhanceCodeBlocks(root, onCopy);

    const button = root.querySelector("button[data-copy]") as HTMLButtonElement;
    button.click();

    expect(onCopy).toHaveBeenCalledTimes(1);
    expect(onCopy).toHaveBeenCalledWith("let a = 1\n");
  });

  it("swift 围栏代码在 pre 外显示语言标签且不改变复制文本", () => {
    const root = renderInto("```swift\nlet a = 1\n```");
    const onCopy = vi.fn();
    enhanceCodeBlocks(root, onCopy);

    const wrapper = root.querySelector("div.code-block")!;
    const pre = wrapper.querySelector("pre")!;
    const label = wrapper.querySelector(".code-language");
    expect(label).toHaveTextContent("swift");
    expect(pre.contains(label)).toBe(false);
    expect(pre).toHaveTextContent("let a = 1");

    (wrapper.querySelector("button[data-copy]") as HTMLButtonElement).click();
    expect(onCopy).toHaveBeenCalledWith("let a = 1\n");
  });

  it("重复调用不会重复加按钮", () => {
    const root = renderInto("```swift\nlet a = 1\n```");
    enhanceCodeBlocks(root, () => {});
    enhanceCodeBlocks(root, () => {});
    expect(root.querySelectorAll("button[data-copy]")).toHaveLength(1);
    expect(root.querySelectorAll("div.code-block")).toHaveLength(1);
  });

  it("跳过已增强的代码块", () => {
    const root = renderInto("```swift\nlet a = 1\n```");
    const pre = root.querySelector("pre")!;
    pre.setAttribute("data-copy", "1");
    enhanceCodeBlocks(root, () => {});
    expect(root.querySelector("button[data-copy]")).toBeNull();
  });
});

describe("bindLinks", () => {
  it("拦截 http(s) 链接并交给 onOpen", () => {
    const root = document.createElement("div");
    root.innerHTML = '<a href="https://example.com/a">链接</a>';
    const onOpen = vi.fn();
    const cleanup = bindLinks(root, onOpen);

    const link = root.querySelector("a")!;
    const event = new MouseEvent("click", { bubbles: true, cancelable: true });
    link.dispatchEvent(event);

    expect(event.defaultPrevented).toBe(true);
    expect(onOpen).toHaveBeenCalledWith("https://example.com/a");
    cleanup();
  });

  it("不回传非 http(s) 链接", () => {
    const root = document.createElement("div");
    root.innerHTML = '<a href="mailto:a@example.com">邮件</a>';
    const onOpen = vi.fn();
    const cleanup = bindLinks(root, onOpen);

    const event = new MouseEvent("click", { bubbles: true, cancelable: true });
    root.querySelector("a")!.dispatchEvent(event);

    expect(event.defaultPrevented).toBe(true);
    expect(onOpen).not.toHaveBeenCalled();
    cleanup();
  });

  it("点击链接内的子元素也能打开", () => {
    const root = document.createElement("div");
    root.innerHTML = '<a href="https://example.com/x"><strong>文本</strong></a>';
    const onOpen = vi.fn();
    const cleanup = bindLinks(root, onOpen);

    const event = new MouseEvent("click", { bubbles: true, cancelable: true });
    root.querySelector("strong")!.dispatchEvent(event);

    expect(event.defaultPrevented).toBe(true);
    expect(onOpen).toHaveBeenCalledWith("https://example.com/x");
    cleanup();
  });

  it("cleanup 移除监听", () => {
    const root = document.createElement("div");
    root.innerHTML = '<a href="https://example.com">链接</a>';
    const onOpen = vi.fn();
    const cleanup = bindLinks(root, onOpen);
    cleanup();

    // cleanup 后点击不再被拦截，jsdom 会尝试导航；在 root 上兜底
    // preventDefault，避免 jsdom 打出导航未实现的告警。
    let preventedBeforeGuard = false;
    const guard = (event: Event) => {
      preventedBeforeGuard = event.defaultPrevented;
      event.preventDefault();
    };
    root.addEventListener("click", guard);
    try {
      root.querySelector("a")!.dispatchEvent(
        new MouseEvent("click", { bubbles: true, cancelable: true }),
      );
    } finally {
      root.removeEventListener("click", guard);
    }

    expect(preventedBeforeGuard).toBe(false);
    expect(onOpen).not.toHaveBeenCalled();
  });
});
