import { after, before, describe, it } from "node:test";
import assert from "node:assert/strict";
import http from "node:http";
import express from "express";
import app from "../src/app";
import { requireRole } from "../src/middleware/auth";
import { errorHandler } from "../src/middleware/errorHandler";

describe("Express App & RBAC Middleware Security", () => {
  let server: http.Server;
  let baseUrl: string;

  before(async () => {
    await new Promise<void>((resolve) => {
      server = app.listen(0, "127.0.0.1", () => {
        const addr = server.address();
        if (addr && typeof addr === "object") {
          baseUrl = `http://127.0.0.1:${addr.port}`;
        }
        resolve();
      });
    });
  });

  after(async () => {
    await new Promise<void>((resolve, reject) => {
      server.close((err) => (err ? reject(err) : resolve()));
    });
  });

  it("GET / returns service status without leaking sensitive env metadata", async () => {
    const res = await fetch(`${baseUrl}/`);
    assert.equal(res.status, 200);
    const body = (await res.json()) as Record<string, unknown>;
    assert.equal(body.serverStatus, "healthy");
    assert.equal("SUPABASE_SERVICE_ROLE_KEY" in body, false);
  });

  it("blocks unauthenticated requests on protected routes", async () => {
    for (const path of ["/db-test", "/internships", "/itr", "/notifications", "/approvals"]) {
      const res = await fetch(`${baseUrl}${path}`);
      assert.equal(res.status, 401, `Expected 401 for ${path}, got ${res.status}`);
    }
  });

  it("returns 404 JSON for unknown routes", async () => {
    const res = await fetch(`${baseUrl}/non-existent-endpoint-check`);
    assert.equal(res.status, 404);
    const body = (await res.json()) as Record<string, unknown>;
    assert.equal(body.success, false);
  });

  it("enforces requireRole RBAC guard on privileged handlers", async () => {
    const roleApp = express();
    roleApp.get(
      "/faculty-only",
      (req, _res, next) => {
        req.user = {
          id: "u1",
          role: "student",
          isActive: true,
          profileId: "u1",
        };
        next();
      },
      requireRole(["faculty_mentor", "tp_officer", "admin"]),
      (_req, res) => res.json({ ok: true })
    );
    roleApp.use(errorHandler);

    const roleServer = await new Promise<http.Server>((resolve) => {
      const s = roleApp.listen(0, "127.0.0.1", () => resolve(s));
    });

    try {
      const addr = roleServer.address() as { port: number };
      const res = await fetch(`http://127.0.0.1:${addr.port}/faculty-only`);
      assert.equal(res.status, 403);
      const body = (await res.json()) as Record<string, unknown>;
      assert.match(String(body.message ?? body.error ?? ""), /forbidden/i);
    } finally {
      await new Promise<void>((resolve, reject) => {
        roleServer.close((err) => (err ? reject(err) : resolve()));
      });
    }
  });
});
