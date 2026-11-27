/** 首条消息 id 的任何变化都代表会话切换，包括从非空会话变为空会话。 */
export function hasConversationSwitched(
  previousFirstID: string | undefined,
  nextFirstID: string | undefined,
): boolean {
  return previousFirstID !== nextFirstID;
}

/** 是否贴底：滚动到底部剩余距离不超过阈值（默认 80px）。 */
export function isAtBottom(
  metrics: { scrollTop: number; scrollHeight: number; clientHeight: number },
  threshold = 80,
): boolean {
  return metrics.scrollHeight - metrics.scrollTop - metrics.clientHeight <= threshold;
}
