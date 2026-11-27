import { memo, useEffect, useMemo, useRef } from "react";
import { highlightCodeBlocks } from "../highlight";
import {
  bindLinks,
  enhanceCodeBlocks,
  renderMarkdown,
} from "../markdown";

interface MarkdownBodyProps {
  text: string;
  onOpenLink: (url: string) => void;
  onCopyCode: (text: string) => void;
}

/**
 * 渲染助手 Markdown。HTML 先经 `renderMarkdown` 清洗，再挂载高亮、
 * 复制按钮与链接拦截；正文保持可选中。
 */
function MarkdownBodyComponent({
  text,
  onOpenLink,
  onCopyCode,
}: MarkdownBodyProps) {
  const rootRef = useRef<HTMLDivElement>(null);
  const html = useMemo(() => renderMarkdown(text), [text]);

  useEffect(() => {
    const root = rootRef.current;
    if (!root) return;

    highlightCodeBlocks(root);
    enhanceCodeBlocks(root, onCopyCode);
    root
      .querySelectorAll<HTMLButtonElement>("button[data-copy]")
      .forEach((button) => button.setAttribute("aria-label", "复制代码"));

    return bindLinks(root, onOpenLink);
  }, [html, onCopyCode, onOpenLink]);

  return (
    <div
      ref={rootRef}
      className="markdown-body selectable"
      style={{ WebkitUserSelect: "text", userSelect: "text" }}
      dangerouslySetInnerHTML={{ __html: html }}
    />
  );
}

export const MarkdownBody = memo(MarkdownBodyComponent);
