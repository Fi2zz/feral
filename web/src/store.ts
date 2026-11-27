import type { Command, Message, Theme } from "./types";

export interface StreamState { text: string; reasoning: string; active: boolean; }

export interface State {
  messages: Message[]; stream: StreamState;
  searching: boolean; failure: string;
  theme: Theme; fontScale: number;
}

export const initialState: State = {
  messages: [],
  stream: { text: "", reasoning: "", active: false },
  searching: false,
  failure: "",
  theme: "light",
  fontScale: 1,
};

export function applyCommand(state: State, command: Command): State {
  switch (command.type) {
    case "reset":
      return {
        messages: [...command.messages],
        stream: { text: "", reasoning: "", active: false },
        searching: false,
        failure: "",
        theme: command.theme,
        fontScale: command.fontScale,
      };

    case "append": {
      const seen = new Set(state.messages.map((m) => m.id));
      const added: Message[] = [];
      for (const incoming of command.messages) {
        if (seen.has(incoming.id)) continue;
        seen.add(incoming.id);
        added.push(incoming);
      }
      return { ...state, messages: [...state.messages, ...added] };
    }

    case "stream":
      return {
        ...state,
        stream: {
          text: command.text,
          reasoning: command.reasoning,
          active: command.active,
        },
      };

    case "status":
      return { ...state, searching: command.searching, failure: command.failure };

    case "theme":
      return { ...state, theme: command.theme, fontScale: command.fontScale };
  }
}
