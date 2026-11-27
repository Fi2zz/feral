export type Role = "user" | "assistant";
export type AttachmentKind = "image" | "textFile";
export type Theme = "light" | "dark";

export interface SearchHit { title: string; url: string; snippet: string; }
export interface Attachment { id: string; kind: AttachmentKind; fileName: string; url?: string; }
export interface Message {
  id: string; role: Role; content: string; reasoning: string;
  createdAt: number; searchHits: SearchHit[]; attachments: Attachment[];
}

export type Command =
  | { type: "reset"; messages: Message[]; theme: Theme; fontScale: number }
  | { type: "append"; messages: Message[] }
  | { type: "stream"; text: string; reasoning: string; active: boolean }
  | { type: "status"; searching: boolean; failure: string }
  | { type: "theme"; theme: Theme; fontScale: number };

export type NativeEvent =
  | { type: "ready" }
  | { type: "openLink"; url: string }
  | { type: "copyCode"; text: string }
  | { type: "dismissFailure" };

declare global {
  interface Window {
    feral?: { receive: (command: Command) => void };
    webkit?: {
      messageHandlers: { feral?: { postMessage: (event: NativeEvent) => void } };
    };
  }
}
