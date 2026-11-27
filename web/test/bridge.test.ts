import { describe, expect, it, vi } from "vitest";
import { createBridge } from "../src/bridge";
import type { Command } from "../src/types";

describe("createBridge", () => {
  it("没有订阅者时缓存命令，订阅后按顺序补发", () => {
    const post = vi.fn();
    const bridge = createBridge({ post });

    // 订阅之前收到的命令：缓存起来，避免 ready 之后 Swift 立刻推 reset 时丢命令。
    bridge.receive({ type: "status", searching: true, failure: "" });

    const seen: Command[] = [];
    const unsubscribe = bridge.subscribe((c) => seen.push(c));

    expect(seen).toEqual([{ type: "status", searching: true, failure: "" }]);
    unsubscribe();
  });

  it("post 直接转交 transport", () => {
    const post = vi.fn();
    const bridge = createBridge({ post });

    bridge.post({ type: "dismissFailure" });

    expect(post).toHaveBeenCalledWith({ type: "dismissFailure" });
  });

  it("退订后不再收到后续命令", () => {
    const post = vi.fn();
    const bridge = createBridge({ post });

    const seen: Command[] = [];
    const unsubscribe = bridge.subscribe((c) => seen.push(c));
    unsubscribe();

    bridge.receive({ type: "status", searching: false, failure: "" });

    expect(seen).toHaveLength(0);
  });

  it("订阅后收到后续命令直接转发给所有订阅者", () => {
    const post = vi.fn();
    const bridge = createBridge({ post });

    const seen: Command[] = [];
    bridge.subscribe((c) => seen.push(c));

    bridge.receive({ type: "status", searching: true, failure: "网络错误" });

    expect(seen).toEqual([
      { type: "status", searching: true, failure: "网络错误" },
    ]);
  });

  it("多个订阅者都收到命令", () => {
    const post = vi.fn();
    const bridge = createBridge({ post });

    const a: Command[] = [];
    const b: Command[] = [];
    bridge.subscribe((c) => a.push(c));
    bridge.subscribe((c) => b.push(c));

    bridge.receive({ type: "status", searching: false, failure: "" });

    expect(a).toHaveLength(1);
    expect(b).toHaveLength(1);
  });
});
