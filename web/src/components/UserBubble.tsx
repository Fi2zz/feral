import type { Attachment } from "../types";

interface UserBubbleProps {
  content: string;
  attachments: Attachment[];
}

/**
 * 用户消息气泡：右对齐、限宽、强调色淡底，正文按纯文本保留换行。
 * 附件排在正文上方，图片走附件 URL，文本附件只显示文件名。
 */
export function UserBubble({ content, attachments }: UserBubbleProps) {
  return (
    <div
      data-testid="user-bubble"
      className="user-bubble selectable"
      style={{
        maxWidth: "78%",
        padding: "10px 14px",
        borderRadius: 16,
        background: "var(--user-bubble-background, rgba(10, 132, 255, 0.12))",
        overflowWrap: "anywhere",
        WebkitUserSelect: "text",
        userSelect: "text",
      }}
    >
      {attachments.length > 0 && (
        <div
          className="message-attachments"
          style={{
            display: "flex",
            flexDirection: "column",
            gap: 6,
            marginBottom: content === "" ? 0 : 8,
          }}
        >
          {attachments.map((attachment) =>
            attachment.kind === "image" && attachment.url ? (
              <img
                key={attachment.id}
                className="attachment-image"
                src={attachment.url}
                alt={attachment.fileName}
                style={{ maxWidth: "100%", borderRadius: 10, display: "block" }}
              />
            ) : (
              <span
                key={attachment.id}
                className="attachment-chip"
                style={{
                  alignSelf: "flex-start",
                  padding: "2px 8px",
                  borderRadius: 999,
                  background: "var(--attachment-chip-background, rgba(0, 0, 0, 0.06))",
                  fontSize: "0.85em",
                }}
              >
                {attachment.fileName}
              </span>
            ),
          )}
        </div>
      )}
      {content !== "" && (
        <div className="bubble-text" style={{ whiteSpace: "pre-wrap" }}>
          {content}
        </div>
      )}
    </div>
  );
}
