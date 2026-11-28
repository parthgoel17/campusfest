import { Fragment } from "react";

/** Minimal, safe markdown: paragraphs, bullet/numbered lists, **bold**, `code`, tables, ### headings. No HTML injection. */
function inline(s: string, key: string) {
  const parts = s.split(/(\*\*[^*]+\*\*|`[^`]+`)/g);
  return parts.map((p, i) =>
    p.startsWith("**") && p.endsWith("**") ? <strong key={`${key}-${i}`}>{p.slice(2, -2)}</strong>
      : p.startsWith("`") && p.endsWith("`") ? <code key={`${key}-${i}`} className="rounded bg-surface px-1">{p.slice(1, -1)}</code>
        : <Fragment key={`${key}-${i}`}>{p}</Fragment>);
}

export function Markdown({ text }: { text: string }) {
  const lines = text.replace(/\r/g, "").split("\n");
  const out: React.ReactNode[] = [];
  let i = 0;
  while (i < lines.length) {
    const l = lines[i];
    if (/^\s*\|.*\|\s*$/.test(l)) {
      const rows: string[][] = [];
      while (i < lines.length && /^\s*\|.*\|\s*$/.test(lines[i])) {
        if (!/^\s*\|[\s:-|]+\|\s*$/.test(lines[i])) rows.push(lines[i].trim().slice(1, -1).split("|").map((c) => c.trim()));
        i++;
      }
      out.push(
        <div key={`t${i}`} className="my-2 overflow-x-auto">
          <table className="data text-xs">
            <thead><tr>{rows[0]?.map((c, j) => <th key={j}>{inline(c, `h${i}${j}`)}</th>)}</tr></thead>
            <tbody>{rows.slice(1).map((r, k) => <tr key={k}>{r.map((c, j) => <td key={j}>{inline(c, `c${i}${k}${j}`)}</td>)}</tr>)}</tbody>
          </table>
        </div>);
      continue;
    }
    if (/^\s*([-*]|\d+\.)\s+/.test(l)) {
      const ordered = /^\s*\d+\./.test(l);
      const items: string[] = [];
      while (i < lines.length && /^\s*([-*]|\d+\.)\s+/.test(lines[i])) { items.push(lines[i].replace(/^\s*([-*]|\d+\.)\s+/, "")); i++; }
      const Tag = ordered ? "ol" : "ul";
      out.push(<Tag key={`l${i}`} className={`my-1.5 pl-5 ${ordered ? "list-decimal" : "list-disc"}`}>{items.map((t, j) => <li key={j} className="my-0.5">{inline(t, `li${i}${j}`)}</li>)}</Tag>);
      continue;
    }
    if (/^#{1,4}\s/.test(l)) { out.push(<h3 key={`h${i}`} className="mb-1 mt-2">{inline(l.replace(/^#+\s/, ""), `hd${i}`)}</h3>); i++; continue; }
    if (l.trim() === "") { i++; continue; }
    const para: string[] = [];
    while (i < lines.length && lines[i].trim() !== "" && !/^\s*([-*]|\d+\.)\s+|^\s*\||^#{1,4}\s/.test(lines[i])) { para.push(lines[i]); i++; }
    out.push(<p key={`p${i}`} className="my-1.5">{inline(para.join(" "), `p${i}`)}</p>);
  }
  return <div>{out}</div>;
}
