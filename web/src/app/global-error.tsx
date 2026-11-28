"use client";

export default function GlobalError({ error }: { error: Error & { digest?: string } }) {
  return (
    <html lang="en">
      <body style={{ fontFamily: "system-ui, sans-serif", padding: 32, maxWidth: 640 }}>
        <h1>The app could not start</h1>
        <p>Usually the database is unreachable or not set up. Open <a href="/api/health">/api/health</a> to see which check fails.</p>
        <p style={{ background: "#f3f5f9", padding: 12, borderRadius: 8 }}>{error.message || "Server error"}{error.digest ? ` (ref ${error.digest})` : ""}</p>
      </body>
    </html>
  );
}
