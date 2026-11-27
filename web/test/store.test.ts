import { describe, expect, it } from "vitest";
import { applyCommand, initialState } from "../src/store";
import { message } from "./fixtures";

describe("applyCommand", () => {
  it("reset 替换消息、清空 stream 与状态并设置主题", () => {
    const next = applyCommand(
      {
        ...initialState,
        messages: [message("old")],
        stream: { text: "x", reasoning: "y", active: true },
        searching: true,
        failure: "boom",
      },
      { type: "reset", messages: [message("a", { content: "hi" })], theme: "dark", fontScale: 1.3 },
    );

    expect(next.messages.map((m) => m.id)).toEqual(["a"]);
    expect(next.stream).toEqual({ text: "", reasoning: "", active: false });
    expect(next.theme).toBe("dark");
    expect(next.fontScale).toBe(1.3);
    expect(next.searching).toBe(false);
    expect(next.failure).toBe("");
  });

  it("append 按顺序追加消息", () => {
    const next = applyCommand(
      { ...initialState, messages: [message("a")] },
      { type: "append", messages: [message("b"), message("c")] },
    );

    expect(next.messages.map((m) => m.id)).toEqual(["a", "b", "c"]);
  });

  it("append 忽略重复 id", () => {
    const next = applyCommand(
      { ...initialState, messages: [message("a"), message("b")] },
      { type: "append", messages: [message("b", { content: "dup" }), message("c")] },
    );

    expect(next.messages.map((m) => m.id)).toEqual(["a", "b", "c"]);
    expect(next.messages[1].content).toBe("");
  });

  it("stream 覆盖正文、思考与 active", () => {
    const next = applyCommand(
      { ...initialState, stream: { text: "old", reasoning: "old", active: false } },
      { type: "stream", text: "hi", reasoning: "think", active: true },
    );

    expect(next.stream).toEqual({ text: "hi", reasoning: "think", active: true });
    expect(next.messages).toBe(initialState.messages);
  });

  it("status 覆盖 searching 与 failure", () => {
    const next = applyCommand(
      { ...initialState, searching: false, failure: "" },
      { type: "status", searching: true, failure: "网络错误" },
    );

    expect(next.searching).toBe(true);
    expect(next.failure).toBe("网络错误");
  });

  it("theme 只改主题与缩放", () => {
    const next = applyCommand(
      { ...initialState, searching: true, failure: "boom" },
      { type: "theme", theme: "light", fontScale: 0.9 },
    );

    expect(next.theme).toBe("light");
    expect(next.fontScale).toBe(0.9);
    expect(next.searching).toBe(true);
    expect(next.failure).toBe("boom");
    expect(next.messages).toBe(initialState.messages);
    expect(next.stream).toBe(initialState.stream);
  });

  it("不修改传入的 state", () => {
    const state = {
      ...initialState,
      messages: [message("a")],
      stream: { text: "x", reasoning: "y", active: true },
      theme: "dark" as const,
      fontScale: 1.2,
    };
    const snapshot = structuredClone(state);

    applyCommand(state, { type: "append", messages: [message("b")] });
    applyCommand(state, { type: "stream", text: "z", reasoning: "", active: false });
    applyCommand(state, { type: "status", searching: true, failure: "err" });
    applyCommand(state, { type: "theme", theme: "light", fontScale: 1 });
    applyCommand(state, { type: "reset", messages: [], theme: "light", fontScale: 1 });

    expect(state).toEqual(snapshot);
  });
});
