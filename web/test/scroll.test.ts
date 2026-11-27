import { describe, expect, it } from "vitest";
import { hasConversationSwitched, isAtBottom } from "../src/scroll";

describe("hasConversationSwitched", () => {
  it("首条消息 id 的任何变化都算切换，包括非空变空", () => {
    expect(hasConversationSwitched(undefined, "a")).toBe(true);
    expect(hasConversationSwitched("a", "b")).toBe(true);
    expect(hasConversationSwitched("a", undefined)).toBe(true);
  });

  it("首条消息 id 不变或都为空时不算切换", () => {
    expect(hasConversationSwitched("a", "a")).toBe(false);
    expect(hasConversationSwitched(undefined, undefined)).toBe(false);
  });
});

describe("isAtBottom", () => {
  it("贴底时返回 true", () => {
    expect(
      isAtBottom({ scrollTop: 0, scrollHeight: 100, clientHeight: 100 }),
    ).toBe(true);
  });

  it("距离底部在阈值内返回 true", () => {
    expect(
      isAtBottom(
        { scrollTop: 19, scrollHeight: 100, clientHeight: 100 },
        20,
      ),
    ).toBe(true);
  });

  it("距离底部超过阈值返回 false", () => {
    expect(
      isAtBottom(
        { scrollTop: 10, scrollHeight: 200, clientHeight: 100 },
        20,
      ),
    ).toBe(false);
  });
});
