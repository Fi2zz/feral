import { cleanup, render, screen } from "@testing-library/react";
import userEvent from "@testing-library/user-event";
import { afterEach, describe, expect, it, vi } from "vitest";
import { MessageRow } from "../src/components/MessageRow";
import { message } from "./fixtures";

afterEach(cleanup);

type Overrides = Parameters<typeof message>[1];

function renderRow(
  overrides: Overrides = {},
  callbacks: {
    onOpenLink?: (url: string) => void;
    onCopyCode?: (text: string) => void;
  } = {},
) {
  const onOpenLink = callbacks.onOpenLink ?? vi.fn();
  const onCopyCode = callbacks.onCopyCode ?? vi.fn();
  const utils = render(
    <MessageRow
      message={message("m-1", overrides)}
      onOpenLink={onOpenLink}
      onCopyCode={onCopyCode}
    />,
  );
  return { ...utils, onOpenLink, onCopyCode };
}

describe("MessageRow", () => {
  it("用户消息渲染气泡，助手消息没有气泡", () => {
    const userRow = renderRow({ role: "user", content: "你好" });
    expect(
      userRow.container.querySelector('[data-testid="user-bubble"]'),
    ).not.toBeNull();
    userRow.unmount();

    const assistantRow = renderRow({ role: "assistant", content: "你好" });
    expect(
      assistantRow.container.querySelector('[data-testid="user-bubble"]'),
    ).toBeNull();
  });

  it("助手消息的 Markdown 标题渲染成 h1", () => {
    const { container } = renderRow({ role: "assistant", content: "# 标题" });
    const heading = container.querySelector("h1");
    expect(heading).not.toBeNull();
    expect(heading).toHaveTextContent("标题");
  });

  it("用户消息按纯文本渲染，不跑 Markdown", () => {
    const { container } = renderRow({ role: "user", content: "# 标题" });
    expect(container.querySelector("h1")).toBeNull();
    expect(screen.getByText("# 标题")).toBeInTheDocument();
  });

  it("有 reasoning 时渲染「思考过程」折叠块", () => {
    const { container } = renderRow({
      role: "assistant",
      content: "正文",
      reasoning: "先查资料再回答",
    });

    const details = container.querySelector("details");
    expect(details).not.toBeNull();
    expect(details!.querySelector("summary")).toHaveTextContent("思考过程");
    expect(screen.getByText("先查资料再回答")).toBeInTheDocument();
  });

  it("没有 reasoning 时不渲染思考折叠块", () => {
    const { container } = renderRow({ role: "assistant", content: "正文" });
    expect(container.querySelector("details")).toBeNull();
  });

  it("用户消息的 searchHits 渲染「搜索了 N 条结果」与标题、链接、摘要", () => {
    const { container } = renderRow({
      role: "user",
      content: "查一下",
      searchHits: [
        {
          title: "结果一",
          url: "https://example.com/one",
          snippet: "摘要一",
        },
      ],
    });

    const details = container.querySelector("details");
    expect(details).not.toBeNull();
    expect(details!.querySelector("summary")).toHaveTextContent(
      "搜索了 1 条结果",
    );
    expect(screen.getByText("结果一")).toBeInTheDocument();
    expect(screen.getByText("摘要一")).toBeInTheDocument();
    expect(
      screen.getByRole("link", { name: "结果一" }),
    ).toHaveAttribute("href", "https://example.com/one");
  });

  it("助手消息即使带 searchHits 也不渲染搜索折叠块", () => {
    renderRow({
      role: "assistant",
      content: "正文",
      searchHits: [
        { title: "结果一", url: "https://example.com/one", snippet: "摘要" },
      ],
    });
    expect(screen.queryByText(/搜索了 \d+ 条结果/)).toBeNull();
  });

  it("用户消息图片附件渲染 img，文本附件渲染文件名 chip", () => {
    const { container } = renderRow({
      role: "user",
      content: "看附件",
      attachments: [
        {
          id: "img-1",
          kind: "image",
          fileName: "photo.png",
          url: "feral-attachment://img-1",
        },
        { id: "file-1", kind: "textFile", fileName: "note.txt" },
      ],
    });

    const image = container.querySelector("img");
    expect(image).not.toBeNull();
    expect(image).toHaveAttribute("src", "feral-attachment://img-1");
    expect(screen.getByText("note.txt")).toBeInTheDocument();
  });

  it("点击代码复制按钮回传原始代码文本，不含高亮标签", async () => {
    const user = userEvent.setup();
    const onCopyCode = vi.fn();
    const { container } = renderRow(
      { role: "assistant", content: "```swift\nlet a = 1\n```" },
      { onCopyCode },
    );

    const button = container.querySelector<HTMLButtonElement>(
      '[aria-label="复制代码"]',
    );
    expect(button).not.toBeNull();

    await user.click(button!);

    expect(onCopyCode).toHaveBeenCalledTimes(1);
    expect(onCopyCode).toHaveBeenCalledWith("let a = 1\n");
    expect(onCopyCode.mock.calls[0][0]).not.toContain("<span");
  });

  it("点击 http(s) 链接把 URL 交给 onOpenLink", async () => {
    const user = userEvent.setup();
    const onOpenLink = vi.fn();
    renderRow(
      { role: "assistant", content: "见[链接](https://example.com/a)" },
      { onOpenLink },
    );

    await user.click(screen.getByText("链接"));

    expect(onOpenLink).toHaveBeenCalledWith("https://example.com/a");
  });

  it("javascript: 链接不调用 onOpenLink", async () => {
    const user = userEvent.setup();
    const onOpenLink = vi.fn();
    renderRow(
      { role: "assistant", content: "[坏链接](javascript:alert(1))" },
      { onOpenLink },
    );

    await user.click(screen.getByText("坏链接"));

    expect(onOpenLink).not.toHaveBeenCalled();
  });

  it("搜索结果里的 javascript: 链接不调用 onOpenLink", async () => {
    const user = userEvent.setup();
    const onOpenLink = vi.fn();
    renderRow(
      {
        role: "user",
        content: "查一下",
        searchHits: [
          { title: "危险结果", url: "javascript:alert(1)", snippet: "摘要" },
        ],
      },
      { onOpenLink },
    );

    await user.click(screen.getByText("危险结果"));

    expect(onOpenLink).not.toHaveBeenCalled();
  });
});
