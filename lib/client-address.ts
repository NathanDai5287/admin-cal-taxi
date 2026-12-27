// Cloudflare appends to X-Forwarded-For, so its first entry can be forged by
// the visitor. CF-Connecting-IP is set by Cloudflare itself, but is trustworthy
// only when every request arrives through the tunnel.
export function clientAddress(headers: Pick<Headers, "get">) {
  const cloudflareAddress = process.env.SELF_HOSTED === "true" ? headers.get("cf-connecting-ip") : null;
  const address = cloudflareAddress ?? headers.get("x-forwarded-for") ?? headers.get("x-real-ip") ?? "unknown";
  return address.split(",", 1)[0].trim();
}
