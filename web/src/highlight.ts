import hljs from "highlight.js";
import "highlight.js/styles/github-dark.css";

export function highlightCodeBlocks(root: HTMLElement): void {
  root.querySelectorAll<HTMLElement>("pre code").forEach((element) => {
    if (element.dataset.highlighted) return;
    hljs.highlightElement(element);
  });
}
