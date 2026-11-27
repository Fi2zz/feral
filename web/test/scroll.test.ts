import { describe, expect, it } from "vitest";
import { isAtBottom } from "../src/scroll";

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
