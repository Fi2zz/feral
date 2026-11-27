import type { Message } from "./types";

/** 浏览器联调用的固定假数据，`?fixtures=1` 时经 reset 注入。 */
export const demoMessages: Message[] = [
  {
    id: "demo-1",
    role: "user",
    content: "帮我写一段周报开头，再解释一下为什么 Swift 里的 struct 是值类型。",
    reasoning: "",
    createdAt: 0,
    searchHits: [
      {
        title: "Structures and Classes — Swift.org",
        url: "https://docs.swift.org/swift-book/documentation/the-swift-programming-language/classesandstructures/",
        snippet: "Structures and enumerations are value types…",
      },
    ],
    attachments: [],
  },
  {
    id: "demo-2",
    role: "assistant",
    content:
      "当然。周报开头可以这样写：\n\n> 本周主要推进了聊天页的 WebView 渲染，完成了 Markdown、代码高亮与滚动跟随。\n\n关于 **struct 是值类型**：赋值或传参时复制的是值本身，而不是引用。\n\n```swift\nstruct Point { var x: Int; var y: Int }\nvar a = Point(x: 0, y: 0)\nvar b = a\nb.x = 10\nprint(a.x) // 0，a 不受 b 影响\n```\n\n| 类型 | 语义 |\n| --- | --- |\n| struct | 值类型 |\n| class | 引用类型 |",
    reasoning: "先解释值类型，再给一个最小可运行示例。",
    createdAt: 0,
    searchHits: [],
    attachments: [],
  },
  {
    id: "demo-3",
    role: "assistant",
    content:
      "这是一个流式占位后落库的示例。如果你看到这段文字，说明假数据页面工作正常。",
    reasoning: "",
    createdAt: 0,
    searchHits: [],
    attachments: [],
  },
];
