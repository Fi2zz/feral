import { createRoot } from "react-dom/client";
import App from "./App";
import { createBridge } from "./bridge";
import { demoMessages } from "./demo";
import "./styles.css";

const bridge = createBridge({
  post: (event) => window.webkit?.messageHandlers?.feral?.postMessage(event),
});

// Swift 统一入口：window.feral.receive(command)。
window.feral = { receive: bridge.receive };

createRoot(document.getElementById("root")!).render(<App bridge={bridge} />);

// 页面就绪后告知 Swift 开始推送；在此之前命令由 bridge 排队。
bridge.post({ type: "ready" });

// 浏览器联调：?fixtures=1 用固定假数据发一次 reset。
if (new URLSearchParams(window.location.search).get("fixtures") === "1") {
  bridge.receive({
    type: "reset",
    messages: demoMessages,
    theme: "light",
    fontScale: 1,
  });
}
