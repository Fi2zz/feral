import { useCallback, useEffect, useRef, useState } from "react";
import type { JSX } from "react";
import { isAtBottom } from "../scroll";
import type { State } from "../store";
import { EmptyHint } from "./EmptyHint";
import { MessageRow } from "./MessageRow";
import { StatusBar } from "./StatusBar";
import { StreamingMessage } from "./StreamingMessage";

interface TranscriptProps {
  state: State;
  onOpenLink: (url: string) => void;
  onCopyCode: (text: string) => void;
  onDismissFailure: () => void;
}

/** 聊天流容器：上方可滚动消息区，下方固定状态条；自动贴底滚动。 */
export function Transcript({
  state,
  onOpenLink,
  onCopyCode,
  onDismissFailure,
}: TranscriptProps): JSX.Element {
  const scrollRef = useRef<HTMLDivElement>(null);
  const wasAtBottomRef = useRef(true);
  const firstMessageIdRef = useRef<string | undefined>(undefined);
  const [showJump, setShowJump] = useState(false);

  const pinToBottom = useCallback(() => {
    const el = scrollRef.current;
    if (!el) return;
    el.scrollTop = el.scrollHeight;
    wasAtBottomRef.current = true;
    setShowJump(false);
  }, []);

  const handleScroll = useCallback(() => {
    const el = scrollRef.current;
    if (!el) return;
    const atBottom = isAtBottom({
      scrollTop: el.scrollTop,
      scrollHeight: el.scrollHeight,
      clientHeight: el.clientHeight,
    });
    wasAtBottomRef.current = atBottom;
    setShowJump(!atBottom);
  }, []);

  // 消息或流式文本变化时：换会话强制贴底，否则仅在贴底时跟随滚动。
  useEffect(() => {
    const el = scrollRef.current;
    if (!el) return;

    const firstId = state.messages[0]?.id;
    const switched =
      firstId !== undefined && firstId !== firstMessageIdRef.current;
    firstMessageIdRef.current = firstId;

    if (switched) {
      wasAtBottomRef.current = true;
      el.scrollTop = el.scrollHeight;
      setShowJump(false);
      return;
    }

    if (wasAtBottomRef.current) {
      el.scrollTop = el.scrollHeight;
    }
  }, [state.messages, state.stream.text, state.stream.reasoning]);

  // 容器尺寸变化时，若此前贴底则重新贴底（例如流式内容撑高）。
  useEffect(() => {
    const el = scrollRef.current;
    if (!el) return;

    const observer = new ResizeObserver(() => {
      if (wasAtBottomRef.current) {
        el.scrollTop = el.scrollHeight;
      }
    });
    observer.observe(el);
    return () => observer.disconnect();
  }, []);

  const empty = state.messages.length === 0 && !state.stream.active;

  return (
    <div
      className="transcript"
      style={{ display: "flex", flexDirection: "column", height: "100%" }}
    >
      <div
        ref={scrollRef}
        className="transcript-scroll"
        onScroll={handleScroll}
        style={{
          flex: "1 1 auto",
          overflowY: "auto",
          position: "relative",
        }}
      >
        <EmptyHint visible={empty} />
        {state.messages.map((m) => (
          <MessageRow
            key={m.id}
            message={m}
            onOpenLink={onOpenLink}
            onCopyCode={onCopyCode}
          />
        ))}
        <StreamingMessage
          stream={state.stream}
          onOpenLink={onOpenLink}
          onCopyCode={onCopyCode}
        />
        {showJump && (
          <button
            type="button"
            className="jump-to-bottom"
            aria-label="回到底部"
            onClick={pinToBottom}
            style={{
              position: "sticky",
              bottom: 12,
              display: "block",
              width: "fit-content",
              margin: "12px auto 0",
            }}
          >
            回到底部
          </button>
        )}
      </div>
      <StatusBar
        searching={state.searching}
        failure={state.failure}
        onDismissFailure={onDismissFailure}
      />
    </div>
  );
}
