import type { StreamState } from "../store";
import { MarkdownBody } from "./MarkdownBody";
import { ReasoningNote } from "./ReasoningNote";

interface StreamingMessageProps {
  stream: StreamState;
  onOpenLink: (url: string) => void;
  onCopyCode: (text: string) => void;
}

/** 流式输出中的助手消息：思考折叠块默认展开，正文为空时显示占位。 */
export function StreamingMessage({
  stream,
  onOpenLink,
  onCopyCode,
}: StreamingMessageProps) {
  if (!stream.active) return null;

  return (
    <article className="message-row message-row-assistant" style={{ width: "100%" }}>
      <ReasoningNote text={stream.reasoning} title="思考中…" open />
      {stream.text === "" ? (
        <div className="streaming-placeholder" style={{ opacity: 0.6 }}>
          正在生成…
        </div>
      ) : (
        <MarkdownBody
          text={stream.text}
          onOpenLink={onOpenLink}
          onCopyCode={onCopyCode}
        />
      )}
    </article>
  );
}
