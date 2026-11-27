import { render, screen } from "@testing-library/react";
import { expect, it, vi } from "vitest";
import App from "../src/App";
import { createBridge } from "../src/bridge";

it("渲染应用根节点", () => {
  render(<App bridge={createBridge({ post: vi.fn() })} />);
  expect(
    screen.getByText("问点什么吧，比如「帮我写一段周报开头」。"),
  ).toBeInTheDocument();
});
