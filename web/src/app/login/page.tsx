import { cookies } from "next/headers";
import { redirect } from "next/navigation";

async function enter(fd: FormData) {
  "use server";
  const code = String(fd.get("code") ?? "");
  const next = String(fd.get("next") ?? "/");
  if (code && code === process.env.APP_PASSCODE) {
    (await cookies()).set("cf_pass", code, { httpOnly: true, sameSite: "lax", secure: process.env.NODE_ENV === "production", maxAge: 60 * 60 * 24 * 30, path: "/" });
    redirect(next.startsWith("/") ? next : "/");
  }
  redirect(`/login?error=1&next=${encodeURIComponent(next)}`);
}

export default async function Login({ searchParams }: { searchParams: Promise<Record<string, string | undefined>> }) {
  const sp = await searchParams;
  return (
    <div className="mx-auto mt-24 max-w-sm">
      <form action={enter} className="panel flex flex-col gap-3 p-6">
        <h1 className="text-xl">Enter the passcode</h1>
        <p className="text-sm text-muted">This workspace is shared with the sponsorship team and reviewers.</p>
        <input type="hidden" name="next" value={sp.next ?? "/"} />
        <input name="code" type="password" required autoFocus className="input" aria-label="Passcode" />
        {sp.error && <p role="alert" className="text-sm text-brick">That passcode is not correct.</p>}
        <button type="submit" className="btn btn-primary justify-center">Continue</button>
      </form>
    </div>
  );
}
