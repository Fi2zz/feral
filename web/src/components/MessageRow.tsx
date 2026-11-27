import type { Message } from "../types";
import { AssistantMessage } from "./AssistantMessage";
import { SearchNote } from "./SearchNote";
import { UserBubble } from "./UserBubble";

interface MessageRowProps {
  message: Message;
  onOpenLink: (url: string) => void;
  onCopyCode: (text: string) => void;
}

/** 按角色分派：用户走气泡 + 搜索命中，其他走 Markdown 正文。 */
export function MessageRow({
  message,
  onOpenLink,
  onCopyCode,
}: MessageRowProps) {
  if (message.role === "user") {
    return (
      <article
        className="message-row message-row-user"
        style={{
          width: "100%",
          display: "flex",
          flexDirection: "column",
          alignItems: "flex-end",
        }}
      >
        <UserBubble
          content={message.content}
          attachments={message.attachments}
        />
        {message.searchHits.length > 0 && (
          <SearchNote hits={message.searchHits} onOpenLink={onOpenLink} />
        )}
      </article>
    );
  }

  return (
    <AssistantMessage
      message={message}
      onOpenLink={onOpenLink}
      onCopyCode={onCopyCode}
    />
  );
}
