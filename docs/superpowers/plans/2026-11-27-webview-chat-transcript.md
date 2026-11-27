# WebView 聊天流渲染 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 用一个 `WKWebView` + React 渲染聊天流，替换 SwiftUI 原生消息列表；输入框、工具栏仍由 SwiftUI 负责。

**Architecture:** Swift 侧把 `ChatStore` 的状态映射成快照和命令，通过 `evaluateJavaScript` 推给 Web；Web 侧用 React 维护渲染状态并回传 `ready` / `openLink` / `copyCode` / `dismissFailure`。旧 SwiftUI 渲染文件保留在磁盘上，但通过 `project.yml` 排除出编译与测试。

**Tech Stack:** Swift 5 / SwiftUI / SwiftData / WKWebView；React + TypeScript + Vite + Vitest + Testing Library；marked、DOMPurify、highlight.js；`vite-plugin-singlefile`。

**Spec:** `docs/superpowers/specs/2026-11-27-webview-chat-transcript-design.md`

## Global Constraints

- 平台：iOS 17、iPhone 竖屏（`TARGETED_DEVICE_FAMILY: 1`）、SwiftUI + SwiftData。
- Swift 测试用 Swift Testing：`import Testing`、`#expect`、`@testable import Feral`；不要引入 XCTest 风格。
- Web 工程只在 `web/` 内，使用 Node 23 / npm 10；不要在 Swift 侧引入新依赖。
- 构建产物是单个 `Feral/Resources/ChatWeb/chat.html`，必须提交入库；`make web` 重建，`make web-check` 检查是否与源码一致。
- 运行时不联网：不加载 CDN、不请求远程图片；模型输出的 HTML 必须经 DOMPurify。
- 图片只通过 `feral-attachment://<id>` 加载；未知 id 返回失败，不暴露文件路径。
- 旧文件 `ChatTranscript.swift`、`ChatFailureBanner.swift`、`MarkdownText.swift`、`MarkdownParser.swift`、`FeralTests/MarkdownParserTests.swift` 内容不改、不删除，只从 `project.yml` 的编译/测试 sources 里排除。
- 提交信息用仓库现有的 conventional + 中文格式，例如 `feat(chat): ...`。

## Review Focus

1. **模型输出里的原始 HTML/脚本**：回复含 `<script>`、`onerror`、`javascript:` 链接或 `<img>` 时，必须全部清除且不执行。由 Task 3 的 sanitize 测试钉住。
2. **流式高频更新**：长回复连续到达时，不能让命令队列无限堆积，最后屏幕上的文本必须是最新值。由 Task 8 的命令泵测试钉住。
3. **用户已上滚时的新内容**：不能把用户拽回底部；用户停在底部时（包括键盘弹出导致视口变矮）必须继续贴底。由 Task 5 的 `isAtBottom` 测试与手动清单钉住。
4. **切会话 / 页面重载**：旧消息必须被清空，不能把新会话的消息追加到旧 DOM 后面。由 Task 2 的 `reset` 测试和 Task 7 的 diff 测试钉住。
5. **代码块复制**：iOS 上 `navigator.clipboard` 不可靠，复制必须走桥接并把**原始代码文本**交给 `UIPasteboard`。由 Task 4 的复制测试钉住。

---

### Task 1: Web 工程与构建管线

**Files:**
- Create: `web/package.json`、`web/package-lock.json`、`web/vite.config.ts`、`web/tsconfig.json`、`web/chat.html`、`web/src/main.tsx`、`web/src/App.tsx`、`web/src/styles.css`、`web/test/setup.ts`、`web/test/smoke.test.tsx`
- Create (built): `Feral/Resources/ChatWeb/chat.html`
- Modify: `.gitignore`、`Makefile`

**Interfaces:**
- Produces: `npm run build` 写出 `Feral/Resources/ChatWeb/chat.html`；`make web` / `make web-test` / `make web-dev` / `make web-check` 四个入口。

- [ ] **Step 1: 写失败的冒烟测试**

`web/test/setup.ts`：
```ts
import "@testing-library/jest-dom/vitest";
```

`web/test/smoke.test.tsx`：
```tsx
import { render, screen } from "@testing-library/react";
import { expect, it } from "vitest";
import App from "../src/App";

it("渲染应用根节点", () => {
  render(<App />);
  expect(screen.getByText("Feral")).toBeInTheDocument();
});
```

- [ ] **Step 2: 建 npm 工程并安装依赖**

在 `web/package.json` 写入 `name`、`private: true`、`type: "module"` 和脚本：`dev` = `vite --open /chat.html?fixtures=1`、`build` = `tsc --noEmit && vite build`、`test` = `vitest run`、`test:watch` = `vitest`、`typecheck` = `tsc --noEmit`。

```bash
cd web
npm install react react-dom marked dompurify highlight.js
npm install -D vite @vitejs/plugin-react typescript vitest jsdom \
  @testing-library/react @testing-library/user-event @testing-library/jest-dom \
  vite-plugin-singlefile @types/react @types/react-dom @types/node
```

- [ ] **Step 3: 写配置文件**

`web/vite.config.ts`（注意 `outDir` 指到 App 资源目录，且 `__dirname` 在 ESM 里不可用）：
```ts
import { defineConfig } from "vitest/config";
import react from "@vitejs/plugin-react";
import { viteSingleFile } from "vite-plugin-singlefile";
import { fileURLToPath } from "node:url";
import { resolve } from "node:path";

const root = fileURLToPath(new URL(".", import.meta.url));

export default defineConfig({
  plugins: [react(), viteSingleFile()],
  build: {
    outDir: resolve(root, "../Feral/Resources/ChatWeb"),
    emptyOutDir: true,
    cssCodeSplit: false,
    rollupOptions: {
      input: resolve(root, "chat.html"),
      output: { inlineDynamicImports: true },
    },
  },
  test: {
    environment: "jsdom",
    setupFiles: ["./test/setup.ts"],
  },
});
```

`web/tsconfig.json`：`target`/`lib` 用 `ES2022` + `DOM`，`jsx: "react-jsx"`，`strict: true`，`moduleResolution: "bundler"`，`types: ["vitest/globals"]`，`include: ["src", "test", "vite.config.ts"]`。

`web/chat.html`：
```html
<!doctype html>
<html lang="zh-CN">
  <head>
    <meta charset="UTF-8" />
    <meta name="viewport" content="width=device-width, initial-scale=1.0, viewport-fit=cover" />
    <title>Feral</title>
  </head>
  <body>
    <div id="root"></div>
    <script type="module" src="/src/main.tsx"></script>
  </body>
</html>
```

`web/src/App.tsx` 先返回占位内容（保持 default export，Task 6 再补 props）：
```tsx
export default function App() {
  return <div>Feral</div>;
}
```

`web/src/main.tsx`：`createRoot(document.getElementById("root")!).render(<App />)`，并 `import "./styles.css"`。

`web/src/styles.css`：先写 `html, body, #root { height: 100%; margin: 0; }` 与 `body { font-family: -apple-system, BlinkMacSystemFont, sans-serif; }`。

- [ ] **Step 4: 跑测试，确认通过**

Run: `cd web && npm test -- --run`
Expected: `1 passed`。

- [ ] **Step 5: 构建并检查产物**

Run: `cd web && npm run build`
Expected: 生成 `Feral/Resources/ChatWeb/chat.html`，且该文件里没有外部 `src=`/`href=` 资源引用。

- [ ] **Step 6: 接 Makefile 与 gitignore**

`.gitignore` 追加：
```
# Web 依赖（构建产物 chat.html 入库）
web/node_modules/
```

`Makefile` 增加变量：
```make
WEB_DIR := web
WEB_DEPS := $(WEB_DIR)/node_modules/.package-lock.json
```
增加目标并把 `web` 加进 `.PHONY`：
```make
$(WEB_DEPS): $(WEB_DIR)/package.json $(WEB_DIR)/package-lock.json
	cd $(WEB_DIR) && npm ci

web: $(WEB_DEPS) ## 构建 Web 聊天页
	cd $(WEB_DIR) && npm run build

web-test: $(WEB_DEPS) ## 跑 Web 测试
	cd $(WEB_DIR) && npm test

web-dev: $(WEB_DEPS) ## 浏览器里用假数据调聊天页
	cd $(WEB_DIR) && npm run dev

web-check: web ## 检查构建产物是否已提交
	@git diff --exit-code -- Feral/Resources/ChatWeb/chat.html \
		|| { echo 'chat.html 与 web/ 源码不一致，提交重新构建的产物'; exit 1; }
```
把 `build`、`test`、`install` 的目标行改成依赖 `web`，例如 `build: generate web`、`test: generate web`、`install: generate web`。

- [ ] **Step 7: 验证 Makefile 入口**

Run: `make web-test && make web`
Expected: 测试通过，产物重新生成。

- [ ] **Step 8: 提交**

```bash
git add web .gitignore Makefile Feral/Resources/ChatWeb/chat.html
git commit -m "feat(web): 搭 React 聊天页与构建管线"
```

---

### Task 2: 协议类型与状态 reducer

**Files:**
- Create: `web/src/types.ts`、`web/src/store.ts`、`web/test/fixtures.ts`、`web/test/store.test.ts`

**Interfaces:**
- Produces:
```ts
// types.ts
export type Role = "user" | "assistant";
export type AttachmentKind = "image" | "textFile";
export type Theme = "light" | "dark";

export interface SearchHit { title: string; url: string; snippet: string; }
export interface Attachment { id: string; kind: AttachmentKind; fileName: string; url?: string; }
export interface Message {
  id: string; role: Role; content: string; reasoning: string;
  createdAt: number; searchHits: SearchHit[]; attachments: Attachment[];
}

export type Command =
  | { type: "reset"; messages: Message[]; theme: Theme; fontScale: number }
  | { type: "append"; messages: Message[] }
  | { type: "stream"; text: string; reasoning: string; active: boolean }
  | { type: "status"; searching: boolean; failure: string }
  | { type: "theme"; theme: Theme; fontScale: number };

export type NativeEvent =
  | { type: "ready" }
  | { type: "openLink"; url: string }
  | { type: "copyCode"; text: string }
  | { type: "dismissFailure" };

// store.ts
export interface StreamState { text: string; reasoning: string; active: boolean; }
export interface State {
  messages: Message[]; stream: StreamState;
  searching: boolean; failure: string;
  theme: Theme; fontScale: number;
}
export const initialState: State;
export function applyCommand(state: State, command: Command): State;
```

- [ ] **Step 1: 写失败的 reducer 测试**

`web/test/fixtures.ts`：
```ts
import type { Message } from "../src/types";

export function message(id: string, overrides: Partial<Message> = {}): Message {
  return {
    id, role: "assistant", content: "", reasoning: "",
    createdAt: 0, searchHits: [], attachments: [], ...overrides,
  };
}
```

`web/test/store.test.ts` 覆盖：
- `reset` 替换消息、清空 `stream`、设置 `theme`/`fontScale`，并把 `searching` 置 false、`failure` 置空。
- `append` 按顺序追加；重复 id 不会产生第二条。
- `stream` 覆盖正文、思考与 `active`。
- `status` 覆盖 `searching` 与 `failure`。
- `theme` 只改主题与缩放。

```ts
const next = applyCommand(
  { ...initialState, messages: [message("old")], stream: { text: "x", reasoning: "y", active: true } },
  { type: "reset", messages: [message("a", { content: "hi" })], theme: "dark", fontScale: 1.3 }
);
expect(next.messages.map((m) => m.id)).toEqual(["a"]);
expect(next.stream).toEqual({ text: "", reasoning: "", active: false });
expect(next.theme).toBe("dark");
expect(next.fontScale).toBe(1.3);
expect(next.searching).toBe(false);
expect(next.failure).toBe("");
```

- [ ] **Step 2: 跑测试确认失败**

Run: `cd web && npm test -- --run test/store.test.ts`
Expected: FAIL，`applyCommand` 未定义。

- [ ] **Step 3: 实现 `types.ts` 与 `store.ts`**

`applyCommand` 用 `switch (command.type)`；`append` 用 `state.messages.some(m => m.id === incoming.id)` 去重；其余分支返回新对象，不原地改。

- [ ] **Step 4: 跑测试确认通过**

Run: `cd web && npm test -- --run test/store.test.ts`
Expected: 全部通过。

- [ ] **Step 5: 提交**

```bash
git add web/src/types.ts web/src/store.ts web/test/fixtures.ts web/test/store.test.ts
git commit -m "feat(web): 加消息类型与状态 reducer"
```

---

### Task 3: Markdown 渲染、清洗与代码高亮

**Files:**
- Create: `web/src/markdown.ts`、`web/src/highlight.ts`、`web/test/markdown.test.ts`、`web/test/highlight.test.ts`

**Interfaces:**
- Produces:
```ts
export function renderMarkdown(text: string): string; // 已 sanitize
export function enhanceCodeBlocks(root: HTMLElement, onCopy: (text: string) => void): void;
export function bindLinks(root: HTMLElement, onOpen: (url: string) => void): () => void;
export function highlightCodeBlocks(root: HTMLElement): void;
```

- [ ] **Step 1: 写失败的 Markdown 测试**

`web/test/markdown.test.ts` 至少覆盖：
- GFM 表格输出 `<table>`。
- `> 引用` 输出 `<blockquote>`。
- 嵌套列表输出两层 `<ul>`。
- 单换行在段落里输出 `<br>`（`breaks: true`）。
- 任务列表输出带 `checked` 的 checkbox。
- `<script>alert(1)</script>` 不含 `<script`。
- `<img src=x onerror="alert(1)">` 不含 `<img` 与 `onerror`。
- `[x](javascript:alert(1))` 不含 `javascript:`。
- `[x](https://example.com)` 保留 `href="https://example.com"`。

```ts
expect(renderMarkdown("| a | b |\n| - | - |\n| 1 | 2 |")).toContain("<table>");
expect(renderMarkdown("第一行\n第二行")).toContain("<br");
expect(renderMarkdown("<script>alert(1)</script>")).not.toContain("<script");
expect(renderMarkdown("[x](javascript:alert(1))")).not.toContain("javascript:");
```

- [ ] **Step 2: 写失败的高亮测试**

`web/test/highlight.test.ts`：
```ts
const root = document.createElement("div");
root.innerHTML = renderMarkdown("```swift\nlet a = 1\n```");
highlightCodeBlocks(root);
expect(root.querySelector("code")?.className).toContain("hljs");
expect(root.querySelector("code")?.className).toContain("language-swift");
```

- [ ] **Step 3: 跑测试确认失败**

Run: `cd web && npm test -- --run test/markdown.test.ts test/highlight.test.ts`
Expected: FAIL，模块不存在。

- [ ] **Step 4: 实现 `markdown.ts`**

- `marked` 配置 `{ gfm: true, breaks: true }`。
- DOMPurify `ALLOWED_TAGS` 包含常规排版标签、`table`/`thead`/`tbody`/`tr`/`th`/`td`、`pre`/`code`/`a`/`blockquote`、`input`；`ALLOWED_ATTR` 白名单 `href`、`title`、`class`、`type`、`checked`、`disabled`。
- `FORBID_TAGS` 明确包含 `img`、`script`、`style`、`iframe`、`object`、`embed`。
- 链接只允许 `http:`/`https:`，用 `ALLOWED_URI_REGEXP` 或 `hook` 校验。
- `enhanceCodeBlocks`：给每个 `pre` 外面包一层 `div.code-block`，按钮 `button[data-copy]` 放在 wrapper 里（不要放进 `pre`，否则 `textContent` 会混入按钮文字），点击时把 `pre.textContent` 交给 `onCopy`；已有 `data-copy` 的 `pre` 跳过，避免 effect 重跑时重复加按钮。
- `bindLinks`：拦截 `a[href]` 点击，`preventDefault()`，只对 http(s) 调 `onOpen`；返回一个移除监听的 cleanup 函数。
- `highlightCodeBlocks`：跳过已经带 `data-highlighted` 的元素。

- [ ] **Step 5: 实现 `highlight.ts`**

遍历 `root.querySelectorAll("pre code")`，对未高亮的元素调 `hljs.highlightElement`；先 `import "highlight.js/styles/github-dark.css"` 或等价主题（构建时会被内联）。

- [ ] **Step 6: 跑测试确认通过**

Run: `cd web && npm test -- --run test/markdown.test.ts test/highlight.test.ts`
Expected: 全部通过。

- [ ] **Step 7: 提交**

```bash
git add web/src/markdown.ts web/src/highlight.ts web/test/markdown.test.ts web/test/highlight.test.ts
git commit -m "feat(web): 加 Markdown 清洗与代码高亮"
```

---

### Task 4: 消息呈现组件

**Files:**
- Create: `web/src/components/MarkdownBody.tsx`、`UserBubble.tsx`、`AssistantMessage.tsx`、`ReasoningNote.tsx`、`SearchNote.tsx`、`MessageRow.tsx`
- Create: `web/test/message.test.tsx`

**Interfaces:**
- Consumes: `renderMarkdown`、`enhanceCodeBlocks`、`bindLinks`、`highlightCodeBlocks`（Task 3）。
- Produces:
```tsx
export function MessageRow(props: {
  message: Message;
  onOpenLink: (url: string) => void;
  onCopyCode: (text: string) => void;
}): JSX.Element;
```

- [ ] **Step 1: 写失败的消息组件测试**

`web/test/message.test.tsx` 覆盖：
- 用户消息渲染 `[data-testid="user-bubble"]`；助手消息没有该节点。
- 助手消息的 `# 标题` 渲染成 `<h1>`；用户消息按纯文本渲染（内容里的 `#` 原样显示）。
- 有 `reasoning` 时出现 `<details>`，`<summary>` 文案是「思考过程」。
- `searchHits` 出现「搜索了 1 条结果」，展开后有标题与链接。
- 点击代码块复制按钮，`onCopyCode` 收到原始代码文本（无高亮标签）。
- 点击 `https://` 链接，`onOpenLink` 收到 URL；`javascript:` 链接不调用。

```tsx
const onCopy = vi.fn();
const { container } = render(
  <MessageRow
    message={message("a", { content: "```swift\nlet a = 1\n```" })}
    onOpenLink={vi.fn()}
    onCopyCode={onCopy}
  />
);
await user.click(container.querySelector("[data-copy]")!);
expect(onCopy).toHaveBeenCalledWith("let a = 1");
```

- [ ] **Step 2: 跑测试确认失败**

Run: `cd web && npm test -- --run test/message.test.tsx`
Expected: FAIL，组件不存在。

- [ ] **Step 3: 实现组件**

- `MarkdownBody`：`useEffect` 里对容器调 `highlightCodeBlocks`、`enhanceCodeBlocks`、`bindLinks`，effect 的 cleanup 调 `bindLinks` 返回的清理函数；正文用 `dangerouslySetInnerHTML={{ __html: renderMarkdown(text) }}`；容器加 `-webkit-user-select: text` 的 class。
- `UserBubble`：`data-testid="user-bubble"`，右对齐、`max-width: 78%`、强调色淡底、圆角；内容用 `{message.content}`，不跑 Markdown；附件在正文上方，图片 `<img src={attachment.url}>`，文本文件显示 `fileName` chip。
- `AssistantMessage`：无气泡、全宽；`ReasoningNote` 在上，正文用 `MarkdownBody`。
- `ReasoningNote`：`<details><summary>思考过程</summary>...`；流式时标题由调用方传入「思考中…」并加 `open`。
- `SearchNote`：`<details><summary>搜索了 N 条结果</summary>`，列出 `title`、`a[href]`、`snippet`；只在用户消息且 `searchHits.length > 0` 时渲染，位置在气泡下方。
- `MessageRow`：`role === "user"` 走 `UserBubble`（再跟 `SearchNote`），否则走 `AssistantMessage`。
- 复制按钮加 `aria-label="复制代码"`；正文容器加 `-webkit-user-select: text`。

- [ ] **Step 4: 跑测试确认通过**

Run: `cd web && npm test -- --run test/message.test.tsx`
Expected: 全部通过。

- [ ] **Step 5: 提交**

```bash
git add web/src/components web/test/message.test.tsx
git commit -m "feat(web): 加用户气泡与助手 Markdown 消息"
```

---

### Task 5: 聊天流、流式输出、状态条与滚动

**Files:**
- Create: `web/src/components/Transcript.tsx`、`StreamingMessage.tsx`、`StatusBar.tsx`、`EmptyHint.tsx`、`web/src/scroll.ts`
- Create: `web/test/transcript.test.tsx`、`web/test/scroll.test.ts`

**Interfaces:**
- Consumes: `MessageRow`（Task 4）、`State` / `StreamState`（Task 2）。
- Produces:
```tsx
export function Transcript(props: {
  state: State;
  onOpenLink: (url: string) => void;
  onCopyCode: (text: string) => void;
  onDismissFailure: () => void;
}): JSX.Element;

export function isAtBottom(
  metrics: { scrollTop: number; scrollHeight: number; clientHeight: number },
  threshold?: number
): boolean; // 默认阈值 80
```

- [ ] **Step 1: 写失败的滚动测试，并补 jsdom 的 ResizeObserver stub**

`web/test/setup.ts` 追加：
```ts
class ResizeObserverStub {
  observe() {}
  unobserve() {}
  disconnect() {}
}
globalThis.ResizeObserver = ResizeObserverStub as unknown as typeof ResizeObserver;
```

`web/test/scroll.test.ts`：
```ts
expect(isAtBottom({ scrollTop: 0, scrollHeight: 100, clientHeight: 100 })).toBe(true);
expect(isAtBottom({ scrollTop: 19, scrollHeight: 100, clientHeight: 100 }, 20)).toBe(true);
expect(isAtBottom({ scrollTop: 10, scrollHeight: 200, clientHeight: 100 }, 20)).toBe(false);
```

- [ ] **Step 2: 写失败的 Transcript 测试**

`web/test/transcript.test.tsx` 覆盖：
- 空消息且未发送时显示「问点什么吧，比如「帮我写一段周报开头」。」。
- `state.searching === true` 时显示「正在联网搜索…」。
- `state.failure` 非空时显示文案与 `×`，点击整行调用 `onDismissFailure`。
- `stream.active && stream.text === ""` 显示「正在生成…」。
- `stream.active && stream.reasoning !== ""` 显示「思考中…」。
- 消息按顺序渲染。

- [ ] **Step 3: 跑测试确认失败**

Run: `cd web && npm test -- --run test/scroll.test.ts test/transcript.test.tsx`
Expected: FAIL。

- [ ] **Step 4: 实现 `scroll.ts` 与组件**

- 页面结构是 flex 列：`<div class="transcript-scroll">` 可滚动，`<StatusBar>` 固定在底部、无内容时不占高度。
- `Transcript` 用 `useRef` 指向滚动容器；`useEffect` 在消息/流式文本变化时，若 `isAtBottom` 为真就 `scrollTop = scrollHeight`。
- 记录首条消息 id：id 变化视为换会话，直接强制贴底。
- 用 `ResizeObserver` 观察容器，回调里若上一次记录为贴底就重新贴底；用户滚动时更新 `wasAtBottom`。
- 用户上滚且不在底部时显示「回到底部」按钮，点击贴底；按钮加 `aria-label="回到底部"`。
- `StreamingMessage`：`active` 时渲染思考折叠块（`open`）与正文；正文为空显示 `正在生成…`。
- `StatusBar`：搜索中一行 spinner + 文案；失败一行警告图标 + 文案 + `×`；`×` 加 `aria-label="关闭失败提示"`。
- `EmptyHint`：只有 `messages.length === 0 && !stream.active` 时显示。

- [ ] **Step 5: 跑测试确认通过**

Run: `cd web && npm test -- --run test/scroll.test.ts test/transcript.test.tsx`
Expected: 全部通过。

- [ ] **Step 6: 提交**

```bash
git add web/src/components/Transcript.tsx web/src/components/StreamingMessage.tsx \
  web/src/components/StatusBar.tsx web/src/components/EmptyHint.tsx \
  web/src/scroll.ts web/test/transcript.test.tsx web/test/scroll.test.ts
git commit -m "feat(web): 加聊天流、状态条与贴底滚动"
```

---

### Task 6: 桥接与 App 入口

**Files:**
- Create: `web/src/bridge.ts`、`web/src/demo.ts`、`web/test/bridge.test.ts`、`web/test/app.test.tsx`
- Modify: `web/src/types.ts`（补 `Window` 全局声明）、`web/src/App.tsx`、`web/src/main.tsx`、`web/src/styles.css`、`web/test/smoke.test.tsx`

**Interfaces:**
- Consumes: `applyCommand`、`initialState`（Task 2）、`Transcript`（Task 5）。
- Produces:
```ts
export interface Bridge {
  receive: (command: Command) => void;
  post: (event: NativeEvent) => void;
  subscribe: (listener: (command: Command) => void) => () => void;
}
export function createBridge(transport: { post: (event: NativeEvent) => void }): Bridge;

export function App(props: { bridge: Bridge }): JSX.Element;
export default App;
```

- [ ] **Step 1: 写失败的桥接测试**

`web/test/bridge.test.ts`：
```ts
const post = vi.fn();
const bridge = createBridge({ post });
// 没有订阅者时先缓存，订阅后补发；避免 ready 之后 Swift 立刻推 reset 时丢命令
bridge.receive({ type: "status", searching: true, failure: "" });
const seen: Command[] = [];
const unsubscribe = bridge.subscribe((c) => seen.push(c));
expect(seen).toEqual([{ type: "status", searching: true, failure: "" }]);
bridge.post({ type: "dismissFailure" });
expect(post).toHaveBeenCalledWith({ type: "dismissFailure" });
unsubscribe();
bridge.receive({ type: "status", searching: false, failure: "" });
expect(seen).toHaveLength(1);
```

- [ ] **Step 2: 写失败的 App 测试**

`web/test/app.test.tsx`：
```tsx
const bridge = createBridge({ post: vi.fn() });
render(<App bridge={bridge} />);
act(() => bridge.receive({
  type: "reset",
  messages: [message("a", { content: "你好" })],
  theme: "light",
  fontScale: 1,
}));
expect(screen.getByText("你好")).toBeInTheDocument();
```

再覆盖：
- `append` 后新消息出现。
- `stream` 后正文出现在流式区。
- `status` 后失败提示出现，点击 `×` 调 `bridge.post({ type: "dismissFailure" })`。
- 点击链接调 `bridge.post({ type: "openLink", url })`。
- 点击复制调 `bridge.post({ type: "copyCode", text })`。

- [ ] **Step 3: 跑测试确认失败**

Run: `cd web && npm test -- --run test/bridge.test.ts test/app.test.tsx`
Expected: FAIL。

- [ ] **Step 4: 实现 `bridge.ts`、`App`、`main` 与全局声明**

- `types.ts` 补：
```ts
declare global {
  interface Window {
    feral?: { receive: (command: Command) => void };
    webkit?: { messageHandlers: { feral?: { postMessage: (event: NativeEvent) => void } } };
  }
}
```
- `bridge.ts`：`createBridge` 内部维护 `Set` 订阅者；没有订阅者时把 `receive` 到的命令放进 `pending`，第一个订阅者注册时按顺序补发；之后 `receive` 直接遍历通知；`post` 调 transport。
- `App`：`useState(initialState)` + `useEffect(() => bridge.subscribe((c) => setState((s) => applyCommand(s, c))), [bridge])`；渲染 `Transcript`，把三个回调接到 `bridge.post`。
- `App` 再加一个 effect 把主题与字号写到根节点：`document.documentElement.dataset.theme = state.theme`，`document.documentElement.style.setProperty("--font-scale", String(state.fontScale))`。
- `main.tsx`：创建 bridge（`post` 走 `window.webkit?.messageHandlers?.feral?.postMessage`），挂 `window.feral = { receive: bridge.receive }`，渲染 `<App bridge={bridge} />`，然后在挂载后调 `bridge.post({ type: "ready" })`。
- `web/src/demo.ts`：导出 `demoMessages: Message[]`（两三条固定消息，供浏览器调试）。`main.tsx` 里若 `?fixtures=1`，用 `demoMessages` 发一次 `reset`；测试直接挂 `App`，不会触发。
- `web/test/smoke.test.tsx` 改成 `render(<App bridge={createBridge({ post: vi.fn() })} />)`，与新的必填 props 保持一致。
- `styles.css`：补明暗主题 CSS 变量、气泡、状态条、代码块、`prefers-reduced-motion`。

- [ ] **Step 5: 跑测试确认通过**

Run: `cd web && npm test -- --run`
Expected: 全部通过。

- [ ] **Step 6: 构建并确认单文件产物**

Run: `cd web && npm run build`
Expected: `Feral/Resources/ChatWeb/chat.html` 内含内联脚本与样式，无外部资源引用。

- [ ] **Step 7: 提交**

```bash
git add web Feral/Resources/ChatWeb/chat.html
git commit -m "feat(web): 接桥接协议与聊天页入口"
```

---

### Task 7: Swift 快照与 diff

**Files:**
- Create: `Feral/Features/Chat/TranscriptSnapshot.swift`、`FeralTests/TranscriptSnapshotTests.swift`

**Interfaces:**
- Produces:
```swift
struct TranscriptSnapshot: Codable, Equatable, Sendable {
    struct MessagePayload: Codable, Equatable, Sendable {
        let id: UUID
        let role: String
        let content: String
        let reasoning: String
        let createdAt: Int64          // epoch 毫秒
        let searchHits: [SearchHitPayload]
        let attachments: [AttachmentPayload]
    }
    struct SearchHitPayload: Codable, Equatable, Sendable {
        let title: String
        let url: String
        let snippet: String
    }
    struct AttachmentPayload: Codable, Equatable, Sendable {
        let id: UUID
        let kind: String              // "image" / "textFile"
        let fileName: String
        let url: String?              // 仅图片：feral-attachment://<uuid>
    }
    let messages: [MessagePayload]
    let theme: String
    let fontScale: Double
}

enum TranscriptSnapshotBuilder {
    static func payload(
        id: UUID,
        role: ChatRole,
        content: String,
        reasoning: String,
        createdAt: Date,
        searchHits: [SearchHit],
        attachments: [(id: UUID, kind: AttachmentKind, fileName: String)]
    ) -> TranscriptSnapshot.MessagePayload

    static func message(from message: KimiChatMessage) -> TranscriptSnapshot.MessagePayload
    static func snapshot(
        messages: [KimiChatMessage],
        theme: String,
        fontScale: Double
    ) -> TranscriptSnapshot
}

enum TranscriptDiff: Equatable {
    case none
    case append([TranscriptSnapshot.MessagePayload])
    case reset([TranscriptSnapshot.MessagePayload])
}

enum TranscriptDiffing {
    static func diff(
        sentIDs: [UUID],
        payloads: [TranscriptSnapshot.MessagePayload]
    ) -> TranscriptDiff
}
```

- [ ] **Step 1: 写失败的快照测试**

`FeralTests/TranscriptSnapshotTests.swift`（Swift Testing）覆盖：
- `role: .user` → `"user"`，`.assistant` → `"assistant"`。
- `createdAt` 为 `Date(timeIntervalSince1970: 1_700_000_000.123)` → `1_700_000_000_123`。
- 图片附件 → `url == "feral-attachment://\(id.uuidString)"`；文本附件 → `url == nil`。
- 搜索结果只保留 `title`/`url`/`snippet`，不带 `id`。
- `message(from:)` 对没有附件的 `KimiChatMessage` 映射正确。

```swift
let payload = TranscriptSnapshotBuilder.payload(
    id: UUID(),
    role: .user,
    content: "你好",
    reasoning: "",
    createdAt: Date(timeIntervalSince1970: 1_700_000_000.123),
    searchHits: [SearchHit(title: "标题", url: "https://example.com", snippet: "摘要")],
    attachments: []
)
#expect(payload.role == "user")
#expect(payload.createdAt == 1_700_000_000_123)
```

- [ ] **Step 2: 写失败的 diff 测试**

测试文件里写一个便捷构造 `payload(id:content:)`，内部调 `TranscriptSnapshotBuilder.payload`：

```swift
let a = payload(id: UUID(), content: "a")
let b = payload(id: UUID(), content: "b")
#expect(TranscriptDiffing.diff(sentIDs: [], payloads: [a]) == .reset([a]))
#expect(TranscriptDiffing.diff(sentIDs: [a.id], payloads: [a]) == .none)
#expect(TranscriptDiffing.diff(sentIDs: [a.id], payloads: [a, b]) == .append([b]))
#expect(TranscriptDiffing.diff(sentIDs: [a.id], payloads: [b]) == .reset([b]))
```

- [ ] **Step 3: 跑测试确认失败**

先跑 `make generate` 生成 `Feral.xcodeproj`（它被 gitignore），然后：
```bash
xcodebuild test -project Feral.xcodeproj -scheme Feral \
  -destination 'platform=iOS Simulator,name=iPhone 17' \
  -only-testing:FeralTests/TranscriptSnapshotTests
```
Expected: 编译失败/测试失败，`TranscriptSnapshotBuilder` 不存在。

- [ ] **Step 4: 实现 `TranscriptSnapshot.swift`**

- `payload` 是纯函数，不碰 SwiftData，方便测试。
- `message(from:)` 只负责取字段，图片附件拼 `feral-attachment://`，文本附件 `url = nil`。
- `createdAt` 用 `Int64((date.timeIntervalSince1970 * 1000).rounded())`。
- `diff` 先比较 id 数组：相同 → `.none`；旧数组是新数组前缀 → `.append(后缀)`；否则 `.reset(全部)`。

- [ ] **Step 5: 跑测试确认通过**

Run: 同 Step 3 命令。
Expected: 全部通过。

- [ ] **Step 6: 提交**

```bash
git add Feral/Features/Chat/TranscriptSnapshot.swift FeralTests/TranscriptSnapshotTests.swift
git commit -m "feat(chat): 加对话快照与增量 diff"
```

---

### Task 8: Swift 命令泵

**Files:**
- Create: `Feral/Features/Chat/TranscriptCommandPump.swift`、`FeralTests/TranscriptCommandPumpTests.swift`

**Interfaces:**
- Consumes: `TranscriptSnapshot.MessagePayload`（Task 7）。
- Produces:
```swift
struct TranscriptCommand: Encodable, Equatable {
    let type: String
    let messages: [TranscriptSnapshot.MessagePayload]?
    let theme: String?
    let fontScale: Double?
    let text: String?
    let reasoning: String?
    let active: Bool?
    let searching: Bool?
    let failure: String?

    static func reset(_ snapshot: TranscriptSnapshot) -> Self
    static func append(_ messages: [TranscriptSnapshot.MessagePayload]) -> Self
    static func stream(text: String, reasoning: String, active: Bool) -> Self
    static func status(searching: Bool, failure: String) -> Self
    static func themeUpdate(_ theme: String, fontScale: Double) -> Self
}

@MainActor
final class TranscriptCommandPump {
    typealias Sender = (TranscriptCommand, @escaping (Error?) -> Void) -> Void
    init(send: @escaping Sender)
    var onSendFailure: (() -> Void)?
    func enqueue(_ command: TranscriptCommand)
}

extension TranscriptCommand {
    static let encoder: JSONEncoder   // .sortedKeys + .withoutEscapingSlashes
    func jsonString() throws -> String
}
```

- [ ] **Step 1: 写失败的命令泵测试**

`FeralTests/TranscriptCommandPumpTests.swift`（`@MainActor` suite）用假 sender 记录命令与 completion；测试文件里定义：
```swift
final class Recorder<T> {
    var values: [T] = []
    func append(_ value: T) { values.append(value) }
}
```
- 连续 `enqueue` 两条，第一条的 completion 未调用前，只发出第一条。
- 在第一条未完成时 `enqueue` 两条 `stream`，只保留后一条。
- completion 传 error 时 `onSendFailure` 被调用，后续命令仍继续发送。
- 队列清空后 `enqueue` 能重新启动发送。

```swift
let sent = Recorder<TranscriptCommand>()
let completions = Recorder<(Error?) -> Void>()
let pump = TranscriptCommandPump { command, done in
    sent.append(command)
    completions.append(done)
}
pump.enqueue(.status(searching: true, failure: ""))
pump.enqueue(.status(searching: false, failure: ""))
#expect(sent.values.count == 1)
completions.values[0](nil)
#expect(sent.values.count == 2)
```

- [ ] **Step 2: 跑测试确认失败**

Run:
```bash
xcodebuild test -project Feral.xcodeproj -scheme Feral \
  -destination 'platform=iOS Simulator,name=iPhone 17' \
  -only-testing:FeralTests/TranscriptCommandPumpTests
```
Expected: 编译失败。

- [ ] **Step 3: 实现 `TranscriptCommandPump.swift`**

- `enqueue` 时，若新命令是 `stream` 且队列里最后一条也是 `stream`，替换而不是追加。
- `pump()` 用 `isSending` 串行化：一次只调一个 sender，completion 后再取下一条。
- error 只通知 `onSendFailure`，不丢后续命令。
- `TranscriptCommand` 的编码用合成 `Codable`；`status` 的 `failure` 传空字符串而不是 nil，避免被 `encodeIfPresent` 省略。
- `TranscriptCommand.encoder` 用 `.sortedKeys` + `.withoutEscapingSlashes`；`jsonString()` 返回 UTF-8 字符串。

- [ ] **Step 4: 跑测试确认通过**

Run: 同 Step 2 命令。
Expected: 全部通过。

- [ ] **Step 5: 提交**

```bash
git add Feral/Features/Chat/TranscriptCommandPump.swift FeralTests/TranscriptCommandPumpTests.swift
git commit -m "feat(chat): 加串行命令泵与流式合并"
```

---

### Task 9: 附件 scheme handler

**Files:**
- Create: `Feral/Features/Chat/AttachmentSchemeHandler.swift`、`FeralTests/AttachmentSchemeHandlerTests.swift`

**Interfaces:**
- Produces:
```swift
final class AttachmentSchemeHandler: NSObject, WKURLSchemeHandler {
    static let scheme = "feral-attachment"
    static let maxDimension: CGFloat   // 720
    static let jpegQuality: CGFloat    // 0.7

    func update(images: [UUID: Data])
    static func attachmentID(from url: URL) -> UUID?
    static func thumbnailData(from data: Data) -> Data?
}
```

- [ ] **Step 1: 写失败的 URL 与缩略图测试**

`FeralTests/AttachmentSchemeHandlerTests.swift`：
- `feral-attachment://<uuid>` 解析出同一个 UUID。
- `https://example.com` 解析为 nil。
- 2000×1000 的 PNG 经 `thumbnailData` 后长边 ≤ 720，且能重新解码为 `UIImage`。
- 非图片字节返回 nil。

```swift
let id = UUID()
#expect(AttachmentSchemeHandler.attachmentID(
    from: URL(string: "feral-attachment://\(id.uuidString)")!
) == id)
```

- [ ] **Step 2: 跑测试确认失败**

Run:
```bash
xcodebuild test -project Feral.xcodeproj -scheme Feral \
  -destination 'platform=iOS Simulator,name=iPhone 17' \
  -only-testing:FeralTests/AttachmentSchemeHandlerTests
```
Expected: 编译失败。

- [ ] **Step 3: 实现 `AttachmentSchemeHandler.swift`**

- `update(images:)` 保存 `[UUID: Data]`，清掉 `NSCache` 中已不存在的 id。
- `webView(_:start:)` 从 `url` 取 id，查字典；命中则在后台队列用 `thumbnailData` 生成/取缓存，再回主线程 `didReceive` 一个 `URLResponse(mimeType: "image/jpeg", ...)` + data + `didFinish`。
- 未命中调 `didFailWithError`，不泄露路径。
- `stop(_:)` 无需额外处理。

- [ ] **Step 4: 跑测试确认通过**

Run: 同 Step 2 命令。
Expected: 全部通过。

- [ ] **Step 5: 提交**

```bash
git add Feral/Features/Chat/AttachmentSchemeHandler.swift FeralTests/AttachmentSchemeHandlerTests.swift
git commit -m "feat(chat): 用自定义 scheme 提供附件图片"
```

---

### Task 10: ChatWebTranscript 容器与桥接

**Files:**
- Create: `Feral/Features/Chat/ChatWebTranscript.swift`
- Create: `FeralTests/TranscriptCommandEncodingTests.swift`

**Interfaces:**
- Consumes: `TranscriptSnapshot` / `TranscriptDiffing`（Task 7）、`TranscriptCommand` / `TranscriptCommandPump`（Task 8）、`AttachmentSchemeHandler`（Task 9）。
- Produces:
```swift
struct ChatWebTranscript: View {
    let messages: [KimiChatMessage]
    let streamingText: String
    let streamingReasoning: String
    let isSending: Bool
    let isSearching: Bool
    let failure: String?
    let onDismissFailure: () -> Void
}
```

- [ ] **Step 1: 写失败的命令编码测试**

`FeralTests/TranscriptCommandEncodingTests.swift` 用 `JSONSerialization` 把编码结果转成字典断言：
- `reset`：`type == "reset"`，含 `messages`、`theme`、`fontScale`。
- `append`：含 `messages`。
- `stream`：含 `text`、`reasoning`、`active`。
- `status`：`failure` 为空字符串时也必须出现 `failure` 键（不能被省略）。
- `theme`：含 `theme`、`fontScale`。

```swift
let data = try JSONEncoder().encode(TranscriptCommand.status(searching: false, failure: ""))
let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
#expect(object["type"] as? String == "status")
#expect(object["searching"] as? Bool == false)
#expect(object["failure"] as? String == "")
```

- [ ] **Step 2: 跑测试确认失败**

Run:
```bash
xcodebuild test -project Feral.xcodeproj -scheme Feral \
  -destination 'platform=iOS Simulator,name=iPhone 17' \
  -only-testing:FeralTests/TranscriptCommandEncodingTests
```
Expected: 编译失败。

- [ ] **Step 3: 实现 `ChatWebTranscript.swift`**

包含四部分：

1. **容器 View**：`@State private var loadFailed = false`、`@State private var retryToken = 0`；`ZStack` 里放 `TranscriptWebView`，失败时盖一个「聊天页加载失败」+「重试」按钮；重试递增 `retryToken` 并清 `loadFailed`。
2. **`TranscriptWebView: UIViewRepresentable`**：`makeUIView` 创建 `WKWebViewConfiguration`，注册 `AttachmentSchemeHandler`（`setURLSchemeHandler(_:forURLScheme:)`）与 `feral` message handler；用 `Bundle.main.url(forResource: "chat", withExtension: "html")` 找到页面（XcodeGen 默认把资源平铺到 bundle 根；若发现资源保留了 `ChatWeb/` 子目录，再加一次 `subdirectory: "ChatWeb"` 的兜底查找），再 `loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())`；`isOpaque = false`、`backgroundColor = .clear`、`scrollView.contentInsetAdjustmentBehavior = .never`；Debug 下 `isInspectable = true`。
3. **Coordinator**：持有 pump、`isReady`、`lastSentIDs`、`lastStream`、`lastStatus`、`lastTheme`、`needsFullReset`、`pendingStream`；把 `onOpenLink` / `onCopyCode` / `onDismissFailure` 接到容器传入的闭包。
   - `ready` → 重置 `lastSentIDs`，发 `reset` + `stream` + `status` + `theme`。
   - 每次 update 先检查 `needsFullReset`：为真就清空 `lastSentIDs`、强制走一次 `.reset`，成功后复位。
   - 消息 id 列表变化 → `TranscriptDiffing.diff`；`.reset` 时重建 `TranscriptSnapshot` 并 `enqueue(.reset)`，`.append` 时 `enqueue(.append(...))`；同时用 `messages.flatMap(\.attachments)` 里的 `imageData` 调 `schemeHandler.update(images:)`。
   - `stream` 变化 → 存 `pendingStream`，用 `Task { try? await Task.sleep(for: .milliseconds(50)); flushStream() }` 合并；`isSending == false` 时立即发 `stream(active: false)`。
   - `failure` / `isSearching` 变化 → `enqueue(.status(searching:, failure: failure ?? ""))`。
   - `colorScheme` / 动态字体变化 → `enqueue(.themeUpdate(...))`。
   - `pump.onSendFailure = { needsFullReset = true }`。
   - `webViewWebContentProcessDidTerminate` → 重新加载页面；下一次 `ready` 触发重同步。
   - 对 `webView` 用 `weak` 引用，避免 `WKUserContentController` 持有 coordinator 造成循环；`dismantleUIView` 里 `removeScriptMessageHandler(forName: "feral")`。
4. **发送**：`pump` 的 sender 用 `try command.jsonString()` 编码，执行 `webView.evaluateJavaScript("window.feral.receive(\(json))")`，completion 回传 error；导航代理取消任何非本地页面导航，`didFailProvisionalNavigation` 把 `loadFailed` 置 true。`updateUIView` 发现 `retryToken` 变化时重新 `loadFileURL`。

主题名用 `colorScheme == .dark ? "dark" : "light"`；`fontScale` 用 `UIFontMetrics(forTextStyle: .body).scaledValue(for: 17) / 17`。

- [ ] **Step 4: 跑命令编码测试**

Run: 同 Step 2 命令。
Expected: 全部通过。

- [ ] **Step 5: 编译并跑全量测试**

Run: `make test`
Expected: 编译通过，全部测试通过。

- [ ] **Step 6: 提交**

```bash
git add Feral/Features/Chat/ChatWebTranscript.swift FeralTests/TranscriptCommandEncodingTests.swift
git commit -m "feat(chat): 加 WKWebView 容器与命令桥接"
```

---

### Task 11: 切换 ChatView、排除旧实现

**Files:**
- Modify: `Feral/Features/Chat/ChatView.swift:24-60`、`project.yml:30-46`、`project.yml:72-82`
- Modify: `README.md`（架构段）

**Interfaces:**
- Consumes: `ChatWebTranscript`（Task 10）。
- Produces: `ChatView` 只引用 `ChatWebTranscript` + `ChatComposer` + 工具栏与 sheet。

- [ ] **Step 1: 修改 `ChatView` 的 body**

把 `ChatTranscript(...)` 换成：
```swift
ChatWebTranscript(
    messages: store?.messages ?? [],
    streamingText: store?.streamingText ?? "",
    streamingReasoning: store?.streamingReasoning ?? "",
    isSending: store?.isSending ?? false,
    isSearching: store?.isSearching ?? false,
    failure: store?.failure,
    onDismissFailure: { store?.dismissFailure() }
)
```
删掉 `ChatFailureBanner(...)` 与「正在联网搜索…」的 `HStack`。其余导航、工具栏、sheet、`prepare()` 不动。

- [ ] **Step 2: 编译并提交切换**

Run: `make build`
Expected: 编译通过（旧文件仍在编译目标里，但已无人引用）。

```bash
git add Feral/Features/Chat/ChatView.swift
git commit -m "feat(chat): 聊天流改由 WebView 渲染"
```

- [ ] **Step 3: 在 `project.yml` 排除旧文件**

`Feral` target 的 sources 改成：
```yaml
    sources:
      - path: Feral
        excludes:
          - Features/Chat/ChatTranscript.swift
          - Features/Chat/ChatFailureBanner.swift
          - Features/Chat/MarkdownText.swift
          - Core/Markdown/MarkdownParser.swift
```
`FeralTests` target 的 sources 改成：
```yaml
    sources:
      - path: FeralTests
        excludes:
          - MarkdownParserTests.swift
```

- [ ] **Step 4: 重新生成工程并确认旧文件不在编译目标里**

Run:
```bash
make generate
! grep -q 'ChatTranscript.swift' Feral.xcodeproj/project.pbxproj
! grep -q 'MarkdownParserTests.swift' Feral.xcodeproj/project.pbxproj
```
Expected: 两条 `grep` 都返回 1（未找到），命令整体成功。

- [ ] **Step 5: 编译并跑全量测试**

Run: `make build && make test`
Expected: 编译通过，全部测试通过；`MarkdownParserTests` 不再执行。

- [ ] **Step 6: 更新 README 架构段**

把「markdown：`MarkdownParser` ...」那段改为：聊天流由 `ChatWebTranscript` + `web/` 的 React 页面渲染；旧的 `MarkdownParser`/`MarkdownText`/`ChatTranscript` 保留但不在编译目标内。补一句回滚方式：revert 切换 `ChatView` 与 `project.yml` 两个提交。

- [ ] **Step 7: 提交排除配置**

```bash
git add project.yml README.md
git commit -m "chore(chat): 旧渲染实现退出编译与测试"
```

---

### Task 12: 共享协议 fixture

**Files:**
- Create: `FeralTests/Fixtures/transcript-protocol.json`、`FeralTests/TranscriptProtocolFixtureTests.swift`、`web/test/protocol.test.ts`

**Interfaces:**
- Consumes: `TranscriptCommand.reset` 的编码器（Task 8）、`applyCommand`（Task 2）。
- Produces: 一份 Swift 与 TS 都读取的 fixture，任何字段改名都会在至少一侧失败。

- [ ] **Step 1: 写 fixture**

`FeralTests/Fixtures/transcript-protocol.json` 使用一份 `reset` 命令，包含：
- 两条消息：一条 user（带 textFile 附件与一条 searchHit）、一条 assistant（带 reasoning）。
- 使用固定 UUID、固定 epoch 毫秒、`https://example.com`。
- 键按字母序，URL 不转义斜杠。

形如：
```json
{"fontScale":1.0,"messages":[{"attachments":[{"fileName":"note.txt","id":"11111111-1111-1111-1111-111111111111","kind":"textFile"}],"content":"看看这个","createdAt":1700000000000,"id":"AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA","reasoning":"","role":"user","searchHits":[{"snippet":"摘要","title":"标题","url":"https://example.com"}]},{"attachments":[],"content":"结论如下。","createdAt":1700000001000,"id":"BBBBBBBB-BBBB-BBBB-BBBB-BBBBBBBBBBBB","reasoning":"先想一下。","role":"assistant","searchHits":[]}],"theme":"light","type":"reset"}
```
注意：实际 UUID 用大写；`url` 为 nil 的附件键直接省略。若编码器输出与此不一致，以编码器为准更新 fixture，再确认 TS 测试仍通过。

- [ ] **Step 2: 写失败的 Swift fixture 测试**

`FeralTests/TranscriptProtocolFixtureTests.swift`：
- 用与 fixture 相同的输入构造 `TranscriptSnapshot`，经 `TranscriptCommand.reset` + `TranscriptCommand.encoder` 编码成字符串（生产发送同一编码器）。
- 从 `#filePath` 的同级 `Fixtures/transcript-protocol.json` 读取，去掉首尾空白后逐字符比较。

```swift
let actual = try TranscriptCommand.reset(snapshot).jsonString()
let url = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()
    .appending(path: "Fixtures/transcript-protocol.json")
let expected = try String(contentsOf: url, encoding: .utf8)
    .trimmingCharacters(in: .whitespacesAndNewlines)
#expect(actual == expected)
```

- [ ] **Step 3: 写失败的 TS fixture 测试**

`web/test/protocol.test.ts`：
```ts
import { readFileSync } from "node:fs";
import { applyCommand, initialState } from "../src/store";

const raw = readFileSync(
  new URL("../../FeralTests/Fixtures/transcript-protocol.json", import.meta.url),
  "utf8"
);
const command = JSON.parse(raw);
const state = applyCommand(initialState, command);
expect(state.messages).toHaveLength(2);
expect(state.messages[0].attachments[0].fileName).toBe("note.txt");
expect(state.messages[0].searchHits[0].url).toBe("https://example.com");
```

- [ ] **Step 4: 跑两侧测试**

Run:
```bash
xcodebuild test -project Feral.xcodeproj -scheme Feral \
  -destination 'platform=iOS Simulator,name=iPhone 17' \
  -only-testing:FeralTests/TranscriptProtocolFixtureTests
cd web && npm test -- --run test/protocol.test.ts
```
Expected: 两侧都通过。若 Swift 侧失败，把失败信息里的实际 JSON 按原样写入 fixture，直到一致。

- [ ] **Step 5: 提交**

```bash
git add FeralTests/Fixtures FeralTests/TranscriptProtocolFixtureTests.swift web/test/protocol.test.ts
git commit -m "test(chat): 用共享 fixture 锁住桥接协议"
```

---

### Task 13: 手动验收与收尾

**Files:**
- Modify: `README.md`（Web 开发/构建/测试命令、回滚说明）
- No code changes expected.

- [ ] **Step 1: 跑全部自动化检查**

Run:
```bash
make web-test
make web-check
make test
```
Expected: 全部通过；`web-check` 无 diff。

- [ ] **Step 2: 起假服务与模拟器**

终端 A：`make mock`
终端 B：`make run-mock`

- [ ] **Step 3: 按 spec 的手动清单验收**

逐项确认并记录：
- 浅色/深色、动态字体最大档。
- 表格、引用、嵌套列表、任务列表、删除线。
- 代码块高亮、横向滚动、复制到剪贴板的是原始代码。
- 长回复流式不闪不卡、贴底；上滚后不被拽回；键盘弹出时仍在底部。
- 思考过程折叠；搜索命中折叠。
- 失败提示出现、点掉后消失；搜索中提示出现与消失。
- 用户气泡与助手全宽样式；图片经 `feral-attachment://` 加载；文本附件 chip。
- 切会话、开新会话、删会话、杀进程重启。
- 链接在外部打开；`javascript:` 链接无效。
- VoiceOver 阅读顺序；长按选择复制。
- 空会话提示正常显示。

- [ ] **Step 4: 补 README**

写清楚：
- `web/` 的 `npm run dev` / `npm test`，以及 `make web` / `make web-check`。
- 产物 `Feral/Resources/ChatWeb/chat.html` 必须与 `web/` 一起提交。
- 旧实现是 legacy：不编译、不测试；回滚要 revert 两个提交。

- [ ] **Step 5: 提交**

```bash
git add README.md
git commit -m "docs: 补 Web 聊天页的开发与回滚说明"
```

---

## Execution Notes

- Task 1–6 可以完全不碰 Swift，在浏览器里用 fixture 跑通；Task 7–10 可以完全不碰 Web，用 Swift 测试跑通；Task 11 才把两边接起来。
- 每个 Task 结束都必须提交，保证 Task 11 出问题时可以单独回滚切换提交。
- Swift 测试命令里的 `iPhone 17` 与 Makefile 的默认 `SIM_NAME` 一致；换机器时改成 `make test` 里的目标。
- `TranscriptCommand.encoder` 统一用 `.sortedKeys` + `.withoutEscapingSlashes`；生产发送与 Task 12 的 fixture 都走它，保证两边稳定。
