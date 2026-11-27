import { useEffect, useState } from "react";
import type { JSX } from "react";
import type { Bridge } from "./bridge";
import { Transcript } from "./components/Transcript";
import { applyCommand, initialState } from "./store";

export function App({ bridge }: { bridge: Bridge }): JSX.Element {
  const [state, setState] = useState(initialState);

  useEffect(() => {
    return bridge.subscribe((command) => {
      setState((prev) => applyCommand(prev, command));
    });
  }, [bridge]);

  useEffect(() => {
    document.documentElement.dataset.theme = state.theme;
    document.documentElement.style.setProperty(
      "--font-scale",
      String(state.fontScale),
    );
  }, [state.theme, state.fontScale]);

  return (
    <Transcript
      state={state}
      onOpenLink={(url) => bridge.post({ type: "openLink", url })}
      onCopyCode={(text) => bridge.post({ type: "copyCode", text })}
      onDismissFailure={() => bridge.post({ type: "dismissFailure" })}
    />
  );
}

export default App;
