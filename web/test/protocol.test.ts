import { readFileSync } from "node:fs";
import { dirname, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import { describe, expect, it } from "vitest";
import { applyCommand, initialState } from "../src/store";

// 与 FeralTests/TranscriptProtocolFixtureTests.swift 读同一份 fixture。
// 任何字段改名（附件名、searchHit 的 URL 等）都会在 Swift 或 TS 侧失败。
//
// 这里不写 `new URL("...", import.meta.url)`：Vite 会把该形态当作静态资源引用，
// 重写成 dev-server 的 http://localhost/@fs/... 地址；加上 jsdom 又会把全局 URL
// 换成它自己的实现，最终 readFileSync 收到非 file 协议而报
// 「The URL must be of scheme file」。改用 fileURLToPath 拿到文件绝对路径再读。
const fixturePath = resolve(
  dirname(fileURLToPath(import.meta.url)),
  "../../FeralTests/Fixtures/transcript-protocol.json",
);

describe("共享协议 fixture", () => {
  it("reset 命令经 applyCommand 后还原两条消息与附件/searchHit", () => {
    const raw = readFileSync(fixturePath, "utf8");
    const command = JSON.parse(raw);
    const state = applyCommand(initialState, command);

    expect(state.messages).toHaveLength(2);
    expect(state.messages[0].attachments[0].fileName).toBe("note.txt");
    expect(state.messages[0].searchHits[0].url).toBe("https://example.com");
  });
});
