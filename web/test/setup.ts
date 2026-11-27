import "@testing-library/jest-dom/vitest";
import { cleanup } from "@testing-library/react";
import { afterEach } from "vitest";

// Vitest globals 关闭时，RTL 不会自动清理，需手动挂接。
afterEach(cleanup);

// jsdom 无布局引擎，ResizeObserver 缺失；用空实现补齐，供组件调用。
class ResizeObserverStub {
  observe() {}
  unobserve() {}
  disconnect() {}
}

globalThis.ResizeObserver = ResizeObserverStub as unknown as typeof ResizeObserver;
