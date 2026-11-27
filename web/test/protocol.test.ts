import { readFileSync } from "node:fs";
import { dirname, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import { act, render, screen } from "@testing-library/react";
import { createElement } from "react";
import { describe, expect, it, vi } from "vitest";
import { App } from "../src/App";
import { createBridge } from "../src/bridge";
import { applyCommand } from "../src/store";
import type { State } from "../src/store";
import type { Command, Message } from "../src/types";

// 与 FeralTests/TranscriptProtocolFixtureTests.swift 读同一份 fixture。
// 完整的 Command/Message 字面量让 TS 字段改名无法通过编译，运行时 equality
// 又能锁住 Swift fixture 的字段增删。这里用 fileURLToPath，避免 Vite 改写静态 URL。
const fixturePath = resolve(
  dirname(fileURLToPath(import.meta.url)),
  "../../FeralTests/Fixtures/transcript-protocol.json",
);

const expectedMessages: Message[] = [
  {
    id: "AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA",
    role: "user",
    content: "看看这个",
    reasoning: "",
    createdAt: 1700000000000,
    searchHits: [
      { title: "标题", url: "https://example.com", snippet: "摘要" },
    ],
    attachments: [
      {
        id: "11111111-1111-1111-1111-111111111111",
        kind: "textFile",
        fileName: "note.txt",
      },
    ],
  },
  {
    id: "BBBBBBBB-BBBB-BBBB-BBBB-BBBBBBBBBBBB",
    role: "assistant",
    content: "结论如下。",
    reasoning: "先想一下。",
    createdAt: 1700000001000,
    searchHits: [],
    attachments: [],
  },
];

const expectedCommand: Command = {
  type: "reset",
  messages: expectedMessages,
  theme: "light",
  fontScale: 1,
};

function readFixtureCommand(): Command {
  const parsed: unknown = JSON.parse(readFileSync(fixturePath, "utf8"));
  expect(parsed).toEqual(expectedCommand);
  return parsed as Command;
}

describe("共享协议 fixture", () => {
  it("完整还原 reset State，并清掉旧 stream/searching/failure", () => {
    const command = readFixtureCommand();
    const dirtyState: State = {
      messages: [],
      stream: { text: "旧正文", reasoning: "旧思考", active: true },
      searching: true,
      failure: "旧错误",
      theme: "dark",
      fontScale: 1.8,
    };
    const expectedState: State = {
      messages: expectedMessages,
      stream: { text: "", reasoning: "", active: false },
      searching: false,
      failure: "",
      theme: "light",
      fontScale: 1,
    };

    expect(applyCommand(dirtyState, command)).toEqual(expectedState);
  });

  it("经 App/Transcript 渲染正文、附件、思考与搜索命中", () => {
    const bridge = createBridge({ post: vi.fn() });
    render(createElement(App, { bridge }));

    act(() => {
      bridge.receive(readFixtureCommand());
    });

    expect(screen.getByText("看看这个")).toBeInTheDocument();
    expect(screen.getByText("note.txt")).toBeInTheDocument();
    expect(screen.getByText("结论如下。")).toBeInTheDocument();
    expect(screen.getByText("先想一下。")).toBeInTheDocument();
    expect(screen.getByText("搜索了 1 条结果")).toBeInTheDocument();
    expect(screen.getByText("摘要")).toBeInTheDocument();
    expect(screen.getByRole("link", { name: "标题" })).toHaveAttribute(
      "href",
      "https://example.com",
    );
  });
});
