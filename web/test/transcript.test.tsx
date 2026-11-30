import { act, fireEvent, render, screen } from "@testing-library/react";
import userEvent from "@testing-library/user-event";
import { afterEach, describe, expect, it, vi } from "vitest";
import { Transcript } from "../src/components/Transcript";
import type { State } from "../src/store";
import { message } from "./fixtures";
import { ResizeObserverStub } from "./resizeObserver";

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
  const rerenderState = (nextState: State) => {
    utils.rerender(
      <Transcript
        state={nextState}
        onOpenLink={onOpenLink}
        onCopyCode={onCopyCode}
        onDismissFailure={onDismissFailure}
      />,
    );
  };
  return { ...utils, rerenderState, onOpenLink, onCopyCode, onDismissFailure };
}

function setScrollMetrics(
  element: HTMLDivElement,
  metrics: { scrollTop: number; scrollHeight: number; clientHeight: number },
) {
  Object.defineProperty(element, "scrollHeight", {
    configurable: true,
    value: metrics.scrollHeight,
  });
  Object.defineProperty(element, "clientHeight", {
    configurable: true,
    value: metrics.clientHeight,
  });
  element.scrollTop = metrics.scrollTop;
}

function stubAnimationFrames() {
  let nextID = 0;
  const callbacks = new Map<number, FrameRequestCallback>();
  vi.stubGlobal("requestAnimationFrame", (callback: FrameRequestCallback) => {
    nextID += 1;
    callbacks.set(nextID, callback);
    return nextID;
  });
  vi.stubGlobal("cancelAnimationFrame", (id: number) => {
    callbacks.delete(id);
  });
  return {
    get pending() {
      return callbacks.size;
    },
    flush() {
      const pending = [...callbacks.values()];
      callbacks.clear();
      pending.forEach((callback) => callback(0));
    },
  };
}

afterEach(() => {
  vi.unstubAllGlobals();
});

describe("Transcript", () => {
  it("空消息且未流式时显示空提示", () => {
    renderTranscript(makeState());
    const hint = screen.getByText("尽管问");
    expect(hint).toBeInTheDocument();
    expect(hint).toHaveStyle(
      "position: absolute; inset: 0; display: flex; align-items: center; justify-content: center;",
    );
  });

  it("搜索中显示「正在联网搜索…」", () => {
    renderTranscript(makeState({ searching: true }));
    expect(screen.getByText("正在联网搜索…")).toBeInTheDocument();
  });

  it("点击失败文案所在整行只调用一次 onDismissFailure", async () => {
    const user = userEvent.setup();
    const { onDismissFailure } = renderTranscript(
      makeState({ failure: "网络出错" }),
    );

    await user.click(screen.getByText("网络出错"));
    expect(onDismissFailure).toHaveBeenCalledTimes(1);
  });

  it("失败提示只有一个 accessible action，点击 × 只调用一次 dismiss", async () => {
    const user = userEvent.setup();
    const { onDismissFailure } = renderTranscript(
      makeState({ failure: "网络出错" }),
    );

    expect(
      screen.getAllByRole("button", { name: "关闭失败提示" }),
    ).toHaveLength(1);
    await user.click(screen.getByText("×"));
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

    const scrollEl =
      container.querySelector<HTMLDivElement>(".transcript-scroll");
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

  it("ResizeObserver 同时观察滚动 viewport 与内容 wrapper", () => {
    const { container } = renderTranscript(
      makeState({ messages: [message("m-1", { content: "内容" })] }),
    );

    const observer = ResizeObserverStub.instances.at(-1)!;
    expect(observer.observedElements).toEqual([
      container.querySelector(".transcript-scroll"),
      container.querySelector(".transcript-content"),
    ]);
  });

  it("贴底时内容增高会在下一帧重新贴底", () => {
    const frames = stubAnimationFrames();
    const { container } = renderTranscript(
      makeState({ messages: [message("m-1", { content: "内容" })] }),
    );
    const scrollEl =
      container.querySelector<HTMLDivElement>(".transcript-scroll")!;
    setScrollMetrics(scrollEl, {
      scrollTop: 300,
      scrollHeight: 400,
      clientHeight: 100,
    });
    fireEvent.scroll(scrollEl);

    Object.defineProperty(scrollEl, "scrollHeight", {
      configurable: true,
      value: 600,
    });
    const observer = ResizeObserverStub.instances.at(-1)!;
    act(() => observer.trigger());

    expect(frames.pending).toBe(1);
    expect(scrollEl.scrollTop).toBe(300);
    act(() => frames.flush());
    expect(scrollEl.scrollTop).toBe(600);
  });

  it("首条消息从非空变为空时强制贴底", () => {
    const initial = makeState({
      messages: [message("m-1", { content: "旧会话" })],
    });
    const { container, rerenderState } = renderTranscript(initial);
    const scrollEl =
      container.querySelector<HTMLDivElement>(".transcript-scroll")!;
    setScrollMetrics(scrollEl, {
      scrollTop: 0,
      scrollHeight: 800,
      clientHeight: 100,
    });
    fireEvent.scroll(scrollEl);

    rerenderState(makeState());

    expect(scrollEl.scrollTop).toBe(800);
    expect(screen.queryByRole("button", { name: "回到底部" })).toBeNull();
  });

  it("stream.active 变化时即使文本不变也继续贴底", () => {
    const initial = makeState({
      messages: [message("m-1", { content: "内容" })],
      stream: { text: "", reasoning: "", active: false },
    });
    const { container, rerenderState } = renderTranscript(initial);
    const scrollEl =
      container.querySelector<HTMLDivElement>(".transcript-scroll")!;
    setScrollMetrics(scrollEl, {
      scrollTop: 400,
      scrollHeight: 500,
      clientHeight: 100,
    });
    fireEvent.scroll(scrollEl);
    scrollEl.scrollTop = 0;

    rerenderState({
      ...initial,
      stream: { text: "", reasoning: "", active: true },
    });

    expect(scrollEl.scrollTop).toBe(500);
  });
});
