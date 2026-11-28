"use client";

export default function ErrorPage({ error, reset }: { error: Error & { digest?: string }; reset: () => void }) {
  return (
    <div className="panel mx-auto mt-10 max-w-xl p-6">
      <h1 className="text-xl">This page could not load</h1>
      <p className="mt-2 text-muted">
        The most common cause is the database connection or setup. Open <a className="underline" href="/api/health">/api/health</a> to see
        which check fails.
      </p>
      <p className="mt-3 rounded-md bg-surface px-3 py-2 text-sm">{error.message || "Server error"}{error.digest ? ` (ref ${error.digest})` : ""}</p>
      <button type="button" className="btn btn-primary mt-4" onClick={reset}>Try again</button>
    </div>
  );
}
