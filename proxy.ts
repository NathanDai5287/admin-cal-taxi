import { NextResponse } from "next/server";
import type { NextRequest } from "next/server";

import { publicOrigin } from "@/lib/public-origin";
import { publicSitePath } from "@/lib/public-site-routing";
import { updateSession } from "@/lib/reimbursements/supabase/proxy";

// Google sign-in is used on every host. This proxy only refreshes the
// Supabase session cookie and maps the member submission host onto the
// submit app. It also opens each path only for the people that the route
// registry allows.
// Compared by hostname only, so any local dev port works.
const SUBMIT_HOSTNAMES = new Set([
  "reimbursements.cal.taxi",
  "reimbursements.localhost",
]);

const PUBLIC_HOSTNAMES = new Set([
  "cal.taxi",
  "www.cal.taxi",
  "cal.localhost",
]);

export default async function proxy(request: NextRequest) {
  const hostname = (request.headers.get("host") ?? "").toLowerCase().split(":")[0];
  const { pathname } = request.nextUrl;
  // Vercel did this at its edge. Cloudflare passes plain HTTP through.
  if (process.env.SELF_HOSTED === "true" && request.headers.get("x-forwarded-proto") === "http") {
    return NextResponse.redirect(new URL(pathname + request.nextUrl.search, publicOrigin(request)), 308);
  }
  if (pathname.startsWith("/api/email-tracking/")) return NextResponse.next();
  // Connect authenticates with its own short-lived, server-checked session.
  // Keep the same public route on both the chapter and admin host.
  if (pathname === "/connect" || pathname.startsWith("/connect/")) return NextResponse.next();

  if (PUBLIC_HOSTNAMES.has(hostname)) {
    const publicPath = publicSitePath(pathname);
    if (publicPath) {
      const url = request.nextUrl.clone();
      url.pathname = publicPath;
      return NextResponse.rewrite(url);
    }
    if (
      pathname.startsWith("/_next/") ||
      pathname.startsWith("/site/") ||
      pathname === "/icon.png" ||
      pathname === "/favicon.ico"
    ) {
      return NextResponse.next();
    }
    const url = request.nextUrl.clone();
    url.pathname = `/public-site${pathname}`;
    return NextResponse.rewrite(url);
  }

  if (SUBMIT_HOSTNAMES.has(hostname) && !(pathname === "/policy" || pathname.startsWith("/policy/") || pathname.startsWith("/api/policy/"))) {
    if (
      pathname.startsWith("/_next") ||
      pathname === "/icon.png" ||
      pathname === "/favicon.ico" ||
      pathname === "/taxi-icon.png"
    ) {
      return NextResponse.next();
    }
    // Mount the submit app at the host root: / → /submit, /login →
    // /submit/login, /auth/callback → /submit/auth/callback, and so on.
    // Unknown paths land on the app's catch-all, which bounces back to /.
    const url = request.nextUrl.clone();
    url.pathname = `/submit${pathname === "/" ? "" : pathname}`;
    return updateSession(request, url.pathname, "/login", (req) =>
      NextResponse.rewrite(url, { request: req }),
    );
  }

  // Machine-to-machine endpoint performs its own constant-time secret check.
  if (pathname === "/api/accreditation/ingestion" || pathname === "/api/webhooks/reimbursements" || pathname.startsWith("/api/mcp")) {
    return NextResponse.next();
  }

  return updateSession(request, pathname, "/reimbursements/login");
}

export const config = {
  matcher: "/((?!_next/static|_next/image).*)",
};
