interface StatusBarProps {
  searching: boolean;
  failure: string;
  onDismissFailure: () => void;
}

/** 底部状态区：搜索中或失败提示；都无时不渲染、不占高度。 */
export function StatusBar({
  searching,
  failure,
  onDismissFailure,
}: StatusBarProps) {
  if (!searching && failure === "") return null;

  return (
    <div className="status-bar" role="status" aria-live="polite">
      {searching && (
        <div
          className="status-row status-searching"
          style={{ display: "flex", alignItems: "center", gap: 8, padding: "8px 12px" }}
        >
          <span className="status-spinner" aria-hidden="true" />
          <span>正在联网搜索…</span>
        </div>
      )}
      {failure !== "" && (
        <button
          type="button"
          className="status-row status-failure"
          aria-label="关闭失败提示"
          onClick={onDismissFailure}
          style={{
            display: "flex",
            alignItems: "center",
            gap: 8,
            padding: "8px 12px",
            width: "100%",
            border: 0,
            textAlign: "left",
            font: "inherit",
            cursor: "pointer",
          }}
        >
          <span className="status-warning" aria-hidden="true">
            ⚠
          </span>
          <span className="status-failure-text" style={{ flex: "1 1 auto" }}>
            {failure}
          </span>
          <span className="status-dismiss" aria-hidden="true">
            ×
          </span>
        </button>
      )}
    </div>
  );
}
