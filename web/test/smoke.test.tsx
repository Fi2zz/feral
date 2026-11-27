import { render, screen } from "@testing-library/react";
import { expect, it } from "vitest";
import App from "../src/App";

it("渲染应用根节点", () => {
  render(<App />);
  expect(screen.getByText("Feral")).toBeInTheDocument();
});
