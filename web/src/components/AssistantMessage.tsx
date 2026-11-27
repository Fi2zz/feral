import type { Message } from "../types";
import { MarkdownBody } from "./MarkdownBody";
import { ReasoningNote } from "./ReasoningNote";

interface AssistantMessageProps {
  message: Message;
  onOpenLink: (url: string) => void;
  onCopyCode: (text: string) => void;
}

/** 助手消息：全宽、无气泡；思考过程在正文上方。 */
export function AssistantMessage({
  message,
  onOpenLink,
  onCopyCode,
}: AssistantMessageProps) {
  return (
    <article
      className="message-row message-row-assistant"
      style={{ width: "100%" }}
    >
      <ReasoningNote text={message.reasoning} />
      {message.content !== "" && (
        <MarkdownBody
          text={message.content}
          onOpenLink={onOpenLink}
          onCopyCode={onCopyCode}
        />
      )}
    </article>
  );
}
