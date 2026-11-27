import { useCallback, useEffect, useRef, useState } from "react";
import type { JSX } from "react";
import { hasConversationSwitched, isAtBottom } from "../scroll";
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
  const contentRef = useRef<HTMLDivElement>(null);
  const wasAtBottomRef = useRef(true);
  const firstMessageIdRef = useRef<string | undefined>(undefined);
  const resizeFrameRef = useRef<number | null>(null);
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
    const switched = hasConversationSwitched(firstMessageIdRef.current, firstId);
    firstMessageIdRef.current = firstId;

    if (switched) {
      pinToBottom();
      return;
    }

    if (wasAtBottomRef.current) {
      el.scrollTop = el.scrollHeight;
    }
  }, [
    state.messages,
    state.stream.text,
    state.stream.reasoning,
    state.stream.active,
    pinToBottom,
  ]);

  // viewport 或内容尺寸变化时，若此前贴底则在下一帧重新贴底。
  useEffect(() => {
    const el = scrollRef.current;
    const content = contentRef.current;
    if (!el || !content) return;

    const observer = new ResizeObserver(() => {
      if (!wasAtBottomRef.current) return;
      if (resizeFrameRef.current !== null) {
        cancelAnimationFrame(resizeFrameRef.current);
      }
      resizeFrameRef.current = requestAnimationFrame(() => {
        resizeFrameRef.current = null;
        if (wasAtBottomRef.current) pinToBottom();
      });
    });
    observer.observe(el);
    observer.observe(content);
    return () => {
      observer.disconnect();
      if (resizeFrameRef.current !== null) {
        cancelAnimationFrame(resizeFrameRef.current);
        resizeFrameRef.current = null;
      }
    };
  }, [pinToBottom]);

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
        <div ref={contentRef} className="transcript-content">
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
        </div>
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
