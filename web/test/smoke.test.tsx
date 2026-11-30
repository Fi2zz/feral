import { render, screen } from "@testing-library/react";
import { expect, it, vi } from "vitest";
import App from "../src/App";
import { createBridge } from "../src/bridge";

it("渲染应用根节点", () => {
  render(<App bridge={createBridge({ post: vi.fn() })} />);
  expect(screen.getByText("尽管问")).toBeInTheDocument();
});
