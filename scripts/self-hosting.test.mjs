import assert from "node:assert/strict";
import test from "node:test";

import { clientAddress } from "../lib/client-address.ts";
import { getCookieOptions } from "../lib/reimbursements/supabase/cookie-options.ts";

function withEnvironment(values, run) {
  const before = { SELF_HOSTED: process.env.SELF_HOSTED, VERCEL_ENV: process.env.VERCEL_ENV };
  const apply = (entries) => Object.entries(entries).forEach(([name, value]) => {
    if (value === undefined) delete process.env[name];
    else process.env[name] = value;
  });
  apply({ SELF_HOSTED: undefined, VERCEL_ENV: undefined, ...values });
  try { return run(); } finally { apply(before); }
}

test("sign-in is shared across cal.taxi sites on minmus and on Vercel production", () => {
  for (const environment of [{ SELF_HOSTED: "true" }, { VERCEL_ENV: "production" }]) {
    const options = withEnvironment(environment, getCookieOptions);
    assert.equal(options.domain, ".cal.taxi");
    assert.equal(options.secure, true);
  }
});

test("local and preview sign-in cookies stay on their own host", () => {
  for (const environment of [{}, { SELF_HOSTED: "false" }, { VERCEL_ENV: "preview" }]) {
    const options = withEnvironment(environment, getCookieOptions);
    assert.equal("domain" in options, false);
    assert.equal(options.secure, false);
  }
});

test("behind the tunnel a forged forwarding header cannot change the visitor address", () => {
  const headers = new Headers({ "x-forwarded-for": "6.6.6.6, 203.0.113.7", "cf-connecting-ip": "203.0.113.7" });
  assert.equal(withEnvironment({ SELF_HOSTED: "true" }, () => clientAddress(headers)), "203.0.113.7");
});

test("without the tunnel Cloudflare's header is not trusted", () => {
  const headers = new Headers({ "x-forwarded-for": "203.0.113.7", "cf-connecting-ip": "6.6.6.6" });
  assert.equal(withEnvironment({}, () => clientAddress(headers)), "203.0.113.7");
  assert.equal(withEnvironment({}, () => clientAddress(new Headers())), "unknown");
});
