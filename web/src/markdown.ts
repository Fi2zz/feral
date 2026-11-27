import DOMPurify from "dompurify";
import { marked } from "marked";

const ALLOWED_TAGS = [
  "p",
  "br",
  "span",
  "div",
  "strong",
  "em",
  "del",
  "s",
  "code",
  "pre",
  "blockquote",
  "ul",
  "ol",
  "li",
  "a",
  "h1",
  "h2",
  "h3",
  "h4",
  "h5",
  "h6",
  "hr",
  "table",
  "thead",
  "tbody",
  "tr",
  "th",
  "td",
  "input",
];

const ALLOWED_ATTR = ["href", "title", "class", "type", "checked", "disabled"];

const FORBID_TAGS = ["img", "script", "style", "iframe", "object", "embed"];

const SANITIZE_CONFIG = {
  ALLOWED_TAGS,
  ALLOWED_ATTR,
  FORBID_TAGS,
  // 任务列表的 input 需要 type="checkbox"；不加白名单里的 URI 检查豁免，
  // 收紧后的 URI 正则会把非 URL 的 type 值一并丢掉。
  ADD_URI_SAFE_ATTR: ["type"],
  ALLOWED_URI_REGEXP: /^https?:\/\//i,
};

const MARKED_OPTIONS = { gfm: true, breaks: true, async: false } as const;

export function renderMarkdown(text: string): string {
  const html = marked.parse(text, MARKED_OPTIONS);
  return DOMPurify.sanitize(html, SANITIZE_CONFIG);
}

export function enhanceCodeBlocks(
  root: HTMLElement,
  onCopy: (text: string) => void,
): void {
  root.querySelectorAll<HTMLPreElement>("pre").forEach((pre) => {
    if (pre.dataset.copy === "1") return;

    const wrapper = document.createElement("div");
    wrapper.className = "code-block";
    pre.replaceWith(wrapper);
    wrapper.appendChild(pre);

    const language = pre
      .querySelector("code")
      ?.className.match(/(?:^|\s)language-([^\s]+)/)?.[1];
    if (language) {
      wrapper.classList.add("has-language");
      const label = document.createElement("span");
      label.className = "code-language";
      label.textContent = language;
      wrapper.appendChild(label);
    }

    const button = document.createElement("button");
    button.type = "button";
    button.className = "copy-code";
    button.dataset.copy = "";
    button.textContent = "复制";
    button.addEventListener("click", () => {
      onCopy(pre.textContent ?? "");
    });
    wrapper.appendChild(button);

    pre.dataset.copy = "1";
  });
}

export function bindLinks(
  root: HTMLElement,
  onOpen: (url: string) => void,
): () => void {
  const handler = (event: MouseEvent) => {
    const target = event.target;
    if (!(target instanceof Element)) return;

    const anchor = target.closest("a");
    if (!anchor || !root.contains(anchor)) return;

    const href = anchor.getAttribute("href")?.trim();
    if (!href) return;

    event.preventDefault();
    if (/^https?:\/\//i.test(href)) onOpen(href);
  };

  root.addEventListener("click", handler);
  return () => root.removeEventListener("click", handler);
}
