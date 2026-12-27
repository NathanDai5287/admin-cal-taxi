import path from "node:path";
import type { NextConfig } from "next";

// Behind the Cloudflare tunnel, build request URLs from the public Host header
// (as https) instead of localhost. Next.js turns this on by itself on Vercel, and
// its config types omit it. Safe only because the server listens on loopback and
// the tunnel forwards just our hostnames.
const selfHostedOptions = { trustHostHeader: process.env.SELF_HOSTED === "true" };

const nextConfig: NextConfig = {
  async headers() {
    return [{ source: "/connect/:path*", headers: [
      { key: "Cache-Control", value: "private, no-store" },
      { key: "Referrer-Policy", value: "no-referrer" },
      { key: "X-Robots-Tag", value: "noindex, nofollow" },
    ] }];
  },
  async redirects() {
    return [
      { source: "/dues", destination: "/finance/accounts/receivable", permanent: false },
      { source: "/reimbursements", destination: "/finance/accounts/payable", permanent: false },
      { source: "/reimbursements/budgets", destination: "/finance/planning", permanent: false },
      { source: "/reimbursements/reports", destination: "/finance/reports", permanent: false },
      { source: "/reimbursements/reports/:path+", destination: "/finance/reports/:path+", permanent: false },
      { source: "/reimbursements/:id([0-9a-f-]{36})", destination: "/finance/accounts/payable/:id", permanent: false },
    ];
  },
  experimental: {
    ...selfHostedOptions,
    // Accreditation evidence/templates are validated at 25 MB in their
    // authenticated server actions. Leave a small multipart overhead margin.
    serverActions: { bodySizeLimit: "30mb" },
    // Prefetched authenticated route payloads remain usable in the browser for
    // ten minutes. Mutations still invalidate the affected routes explicitly.
    staleTimes: { dynamic: 600, static: 600 },
  },
  turbopack: { root: path.resolve(__dirname) },
  // PDF.js loads its worker relative to its installed module. Keep that module
  // outside the server bundle so the sibling worker URL remains valid.
  serverExternalPackages: ["@myriaddreamin/typst-ts-node-compiler", "pdfjs-dist"],
  outputFileTracingIncludes: { "/*": ["./lib/host-pdf/**/*", "./lib/nu-news/**/*", "./lib/accreditation/pdf/**/*", "./node_modules/pdfjs-dist/legacy/build/pdf.worker.mjs"] },
  // /api/host/generate/* is proxied by app/api/host/generate/[...path]/route.ts
  // (a route handler, not a rewrite) so it can enforce the admin role first.
};

export default nextConfig;
