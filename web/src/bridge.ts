import type { Command, NativeEvent } from "./types";

export interface Bridge {
  receive: (command: Command) => void;
  post: (event: NativeEvent) => void;
  subscribe: (listener: (command: Command) => void) => () => void;
}

/**
 * 进出桥接：Swift 经 `receive` 推命令，Web 经 `post` 回传事件。
 * 没有订阅者时先缓存命令，第一个订阅者注册后按顺序补发，避免
 * `ready` 之后 Swift 立刻推 `reset` 时丢命令。
 */
export function createBridge(transport: {
  post: (event: NativeEvent) => void;
}): Bridge {
  const listeners = new Set<(command: Command) => void>();
  let pending: Command[] = [];

  function receive(command: Command): void {
    if (listeners.size === 0) {
      pending.push(command);
      return;
    }
    for (const listener of listeners) listener(command);
  }

  function subscribe(listener: (command: Command) => void): () => void {
    listeners.add(listener);
    if (pending.length > 0) {
      const queued = pending;
      pending = [];
      for (const command of queued) listener(command);
    }
    return () => {
      listeners.delete(listener);
    };
  }

  return {
    receive,
    post: transport.post,
    subscribe,
  };
}
