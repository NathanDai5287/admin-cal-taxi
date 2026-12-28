const PUBLIC_HOSTNAMES = new Set([
  "cal.taxi",
  "www.cal.taxi",
  "admin.cal.taxi",
  "reimbursements.cal.taxi",
]);

// Behind the Cloudflare tunnel, Next.js reports request.url as localhost, so
// links and same-origin checks need the address the visitor actually used. Only
// our own hostnames count: a forged Host header must not become a redirect.
export function publicOrigin(request: Pick<Request, "headers" | "url">) {
  const host = (request.headers.get("host") ?? "").toLowerCase();
  return PUBLIC_HOSTNAMES.has(host) ? `https://${host}` : new URL(request.url).origin;
}
