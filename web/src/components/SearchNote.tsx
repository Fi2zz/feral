import type { MouseEvent } from "react";
import type { SearchHit } from "../types";

interface SearchNoteProps {
  hits: SearchHit[];
  onOpenLink: (url: string) => void;
}

const HTTP_URL = /^https?:\/\//i;

/** 用户消息下方的搜索命中折叠块。 */
export function SearchNote({ hits, onOpenLink }: SearchNoteProps) {
  if (hits.length === 0) return null;

  const handleOpen = (event: MouseEvent<HTMLAnchorElement>, url: string) => {
    event.preventDefault();
    if (HTTP_URL.test(url)) onOpenLink(url);
  };

  return (
    <details
      className="search-note"
      style={{ maxWidth: "78%", marginTop: 8, fontSize: "0.9em" }}
    >
      <summary>搜索了 {hits.length} 条结果</summary>
      <ul className="search-hits" style={{ margin: "6px 0 0", paddingLeft: 18 }}>
        {hits.map((hit, index) => (
          <li key={`${hit.url}-${index}`}>
            <a
              href={HTTP_URL.test(hit.url) ? hit.url : undefined}
              onClick={(event) => handleOpen(event, hit.url)}
            >
              {hit.title}
            </a>
            {hit.snippet !== "" && (
              <p style={{ margin: "2px 0 0", opacity: 0.75 }}>{hit.snippet}</p>
            )}
          </li>
        ))}
      </ul>
    </details>
  );
}
