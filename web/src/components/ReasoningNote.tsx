interface ReasoningNoteProps {
  text: string;
  /** 流式时由调用方传入「思考中…」。 */
  title?: string;
  /** 流式时默认展开。 */
  open?: boolean;
}

/** 助手思考过程折叠块；无内容时不渲染。 */
export function ReasoningNote({
  text,
  title = "思考过程",
  open = false,
}: ReasoningNoteProps) {
  if (text === "") return null;

  return (
    <details className="reasoning-note" open={open} style={{ marginBottom: 8 }}>
      <summary>{title}</summary>
      <div
        className="reasoning-text selectable"
        style={{
          whiteSpace: "pre-wrap",
          opacity: 0.75,
          marginTop: 6,
          WebkitUserSelect: "text",
          userSelect: "text",
        }}
      >
        {text}
      </div>
    </details>
  );
}
