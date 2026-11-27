import "@testing-library/jest-dom/vitest";
import { cleanup } from "@testing-library/react";
import { afterEach } from "vitest";
import { ResizeObserverStub } from "./resizeObserver";

// Vitest globals 关闭时，RTL 不会自动清理，需手动挂接。
afterEach(() => {
  cleanup();
  ResizeObserverStub.instances.length = 0;
});

// jsdom 无布局引擎，ResizeObserver 缺失；记录观察目标并允许测试主动触发。
globalThis.ResizeObserver = ResizeObserverStub as unknown as typeof ResizeObserver;
