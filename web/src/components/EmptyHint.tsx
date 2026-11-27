interface EmptyHintProps {
  visible: boolean;
}

/** 空会话提示：仅在无消息且未流式时由上层传入 visible=true。 */
export function EmptyHint({ visible }: EmptyHintProps) {
  if (!visible) return null;

  return (
    <div className="empty-hint" style={{ opacity: 0.6, padding: "24px 16px" }}>
      问点什么吧，比如「帮我写一段周报开头」。
    </div>
  );
}
