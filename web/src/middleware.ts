import { NextResponse, type NextRequest } from "next/server";

/** Optional shared passcode. If APP_PASSCODE is unset the app is open (handy for graders). */
export function middleware(req: NextRequest) {
  const code = process.env.APP_PASSCODE;
  if (!code) return NextResponse.next();
  const { pathname } = req.nextUrl;
  if (pathname.startsWith("/login")) return NextResponse.next();
  if (req.cookies.get("cf_pass")?.value === code) return NextResponse.next();
  if (pathname.startsWith("/api/")) return NextResponse.json({ error: "Enter the passcode first." }, { status: 401 });
  const url = req.nextUrl.clone();
  url.pathname = "/login";
  url.searchParams.set("next", pathname + req.nextUrl.search);
  return NextResponse.redirect(url);
}

export const config = { matcher: ["/((?!_next/|favicon.ico).*)"] };
