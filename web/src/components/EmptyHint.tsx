interface EmptyHintProps {
  visible: boolean;
}

/** 空会话提示：仅在无消息且未流式时由上层传入 visible=true。 */
export function EmptyHint({ visible }: EmptyHintProps) {
  if (!visible) return null;
  return (
    <div
      className="empty-hint"
      style={{
        position: "absolute",
        inset: 0,
        display: "flex",
        alignItems: "center",
        justifyContent: "center",
        opacity: 0.6,
        padding: "24px 16px",
        pointerEvents: "none",
      }}
    >
      尽管问
    </div>
  );
}
