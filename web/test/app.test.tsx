import { act, render, screen } from "@testing-library/react";
import userEvent from "@testing-library/user-event";
import { afterEach, describe, expect, it, vi } from "vitest";
import { App } from "../src/App";
import { createBridge } from "../src/bridge";
import { message } from "./fixtures";

function setup() {
  const post = vi.fn();
  const bridge = createBridge({ post });
  const utils = render(<App bridge={bridge} />);
  return { post, bridge, ...utils };
}

afterEach(() => {
  // App 把主题与字号写到根节点；测试间重置，避免相互污染。
  delete document.documentElement.dataset.theme;
  document.documentElement.style.removeProperty("--font-scale");
});

describe("App", () => {
  it("reset 后渲染消息正文", () => {
    const { bridge } = setup();

    act(() =>
      bridge.receive({
        type: "reset",
        messages: [message("a", { content: "你好" })],
        theme: "light",
        fontScale: 1,
      }),
    );

    expect(screen.getByText("你好")).toBeInTheDocument();
  });

  it("append 后新消息出现", () => {
    const { bridge } = setup();

    act(() =>
      bridge.receive({
        type: "reset",
        messages: [message("a", { content: "第一条" })],
        theme: "light",
        fontScale: 1,
      }),
    );
    act(() =>
      bridge.receive({ type: "append", messages: [message("b", { content: "追加内容" })] }),
    );

    expect(screen.getByText("追加内容")).toBeInTheDocument();
  });

  it("stream 后正文出现在流式区", () => {
    const { bridge } = setup();

    act(() =>
      bridge.receive({
        type: "stream",
        text: "流式正文",
        reasoning: "",
        active: true,
      }),
    );

    expect(screen.getByText("流式正文")).toBeInTheDocument();
  });

  it("status 失败提示出现，点击 × 调 dismissFailure", async () => {
    const user = userEvent.setup();
    const { post, bridge } = setup();

    act(() =>
      bridge.receive({ type: "status", searching: false, failure: "网络出错" }),
    );

    expect(screen.getByText("网络出错")).toBeInTheDocument();
    await user.click(screen.getByRole("button", { name: "关闭失败提示" }));
    expect(post).toHaveBeenCalledWith({ type: "dismissFailure" });
  });

  it("点击链接调 openLink", async () => {
    const user = userEvent.setup();
    const { post, bridge } = setup();

    act(() =>
      bridge.receive({
        type: "reset",
        messages: [message("a", { content: "见[链接](https://example.com/a)" })],
        theme: "light",
        fontScale: 1,
      }),
    );

    await user.click(screen.getByText("链接"));
    expect(post).toHaveBeenCalledWith({ type: "openLink", url: "https://example.com/a" });
  });

  it("点击复制调 copyCode", async () => {
    const user = userEvent.setup();
    const { post, bridge } = setup();

    act(() =>
      bridge.receive({
        type: "reset",
        messages: [message("a", { content: "```swift\nlet a = 1\n```" })],
        theme: "light",
        fontScale: 1,
      }),
    );

    await user.click(screen.getByRole("button", { name: "复制代码" }));
    expect(post).toHaveBeenCalledWith({ type: "copyCode", text: "let a = 1\n" });
  });

  it("把主题与字号写到根节点", () => {
    const { bridge } = setup();

    act(() =>
      bridge.receive({
        type: "reset",
        messages: [],
        theme: "dark",
        fontScale: 1.3,
      }),
    );

    expect(document.documentElement.dataset.theme).toBe("dark");
    expect(
      document.documentElement.style.getPropertyValue("--font-scale"),
    ).toBe("1.3");
  });
});
