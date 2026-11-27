import { fireEvent, render, screen } from "@testing-library/react";
import userEvent from "@testing-library/user-event";
import { describe, expect, it, vi } from "vitest";
import { Transcript } from "../src/components/Transcript";
import type { State } from "../src/store";
import { message } from "./fixtures";

function makeState(overrides: Partial<State> = {}): State {
  return {
    messages: [],
    stream: { text: "", reasoning: "", active: false },
    searching: false,
    failure: "",
    theme: "light",
    fontScale: 1,
    ...overrides,
  };
}

function renderTranscript(state: State) {
  const onOpenLink = vi.fn();
  const onCopyCode = vi.fn();
  const onDismissFailure = vi.fn();
  const utils = render(
    <Transcript
      state={state}
      onOpenLink={onOpenLink}
      onCopyCode={onCopyCode}
      onDismissFailure={onDismissFailure}
    />,
  );
  return { ...utils, onOpenLink, onCopyCode, onDismissFailure };
}

describe("Transcript", () => {
  it("空消息且未流式时显示空提示", () => {
    renderTranscript(makeState());
    expect(
      screen.getByText("问点什么吧，比如「帮我写一段周报开头」。"),
    ).toBeInTheDocument();
  });

  it("搜索中显示「正在联网搜索…」", () => {
    renderTranscript(makeState({ searching: true }));
    expect(screen.getByText("正在联网搜索…")).toBeInTheDocument();
  });

  it("失败时显示文案与关闭按钮，点击调用 onDismissFailure", async () => {
    const user = userEvent.setup();
    const { onDismissFailure } = renderTranscript(
      makeState({ failure: "网络出错" }),
    );

    expect(screen.getByText("网络出错")).toBeInTheDocument();
    await user.click(screen.getByRole("button", { name: "关闭失败提示" }));
    expect(onDismissFailure).toHaveBeenCalledTimes(1);
  });

  it("流式激活且正文为空时显示「正在生成…」", () => {
    renderTranscript(
      makeState({ stream: { text: "", reasoning: "", active: true } }),
    );
    expect(screen.getByText("正在生成…")).toBeInTheDocument();
  });

  it("流式激活且 reasoning 非空时显示「思考中…」", () => {
    renderTranscript(
      makeState({ stream: { text: "", reasoning: "让我想想", active: true } }),
    );
    expect(screen.getByText("思考中…")).toBeInTheDocument();
    expect(screen.getByText("让我想想")).toBeInTheDocument();
  });

  it("按顺序渲染消息", () => {
    const { container } = renderTranscript(
      makeState({
        messages: [
          message("m-1", { role: "assistant", content: "第一条" }),
          message("m-2", { role: "assistant", content: "第二条" }),
        ],
      }),
    );

    const rows = container.querySelectorAll(".message-row");
    expect(rows).toHaveLength(2);
    expect(rows[0]).toHaveTextContent("第一条");
    expect(rows[1]).toHaveTextContent("第二条");
  });

  it("上滚时贴底按钮出现在滚动容器内且带 sticky 定位", () => {
    const { container } = renderTranscript(
      makeState({
        messages: [message("m-1", { role: "assistant", content: "内容" })],
      }),
    );

    const scrollEl = container.querySelector<HTMLDivElement>(".transcript-scroll");
    expect(scrollEl).not.toBeNull();

    // jsdom 无布局：伪造滚动指标模拟上滚（远离底部）。
    Object.defineProperty(scrollEl!, "scrollHeight", {
      configurable: true,
      value: 1000,
    });
    Object.defineProperty(scrollEl!, "clientHeight", {
      configurable: true,
      value: 100,
    });
    scrollEl!.scrollTop = 0;

    fireEvent.scroll(scrollEl!);

    const button = screen.getByRole("button", { name: "回到底部" });
    expect(button).toBeInTheDocument();
    expect(scrollEl).toContainElement(button);
    expect(button).toHaveStyle({ position: "sticky" });
  });
});
