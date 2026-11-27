import type { Message } from "../src/types";

export function message(id: string, overrides: Partial<Message> = {}): Message {
  return {
    id, role: "assistant", content: "", reasoning: "",
    createdAt: 0, searchHits: [], attachments: [], ...overrides,
  };
}
