import { act, render } from "@testing-library/react";
import { beforeEach, describe, expect, it, vi } from "vitest";
import { App } from "../src/App";
import { createBridge } from "../src/bridge";
import { enhanceCodeBlocks } from "../src/markdown";
import { message } from "./fixtures";

vi.mock("../src/markdown", async (importOriginal) => {
  const actual = await importOriginal<typeof import("../src/markdown")>();
  return {
    ...actual,
    enhanceCodeBlocks: vi.fn(actual.enhanceCodeBlocks),
  };
});

const enhanceCodeBlocksSpy = vi.mocked(enhanceCodeBlocks);

beforeEach(() => {
  enhanceCodeBlocksSpy.mockClear();
});

describe("流式渲染边界", () => {
  it("流式正文更新不会重跑已保存消息的 Markdown effects", () => {
    const bridge = createBridge({ post: vi.fn() });
    render(<App bridge={bridge} />);

    act(() => {
      bridge.receive({
        type: "reset",
        messages: [message("stored", { content: "已保存的正文" })],
        theme: "light",
        fontScale: 1,
      });
    });
    expect(enhanceCodeBlocksSpy).toHaveBeenCalledTimes(1);

    act(() => {
      bridge.receive({
        type: "stream",
        text: "流式第一段",
        reasoning: "",
        active: true,
      });
    });
    expect(enhanceCodeBlocksSpy).toHaveBeenCalledTimes(2);

    act(() => {
      bridge.receive({
        type: "stream",
        text: "流式第一段，第二段",
        reasoning: "",
        active: true,
      });
    });
    expect(enhanceCodeBlocksSpy).toHaveBeenCalledTimes(3);
  });
});
