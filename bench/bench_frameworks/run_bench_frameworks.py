#!/usr/bin/env python3
"""
Comprehensive Web Framework Benchmark:
  Lumora (Luma Native ARM64: 1-core & 4-core) vs ElysiaJS (Bun), Hono (Bun & Deno),
  Bun.serve, Fastify (Node 22), Express (Node 22), Go Fiber, Go Gin, Go net/http, Rust Axum.

4 Identical Endpoints (HTTP/1.1 Keep-Alive, 64 concurrent clients, 4 kqueue C threads):
  1. GET  /              -> 200 "Hello, World!" (text/plain)
  2. GET  /json          -> 200 {"message":"Hello, World!"} (application/json)
  3. GET  /api/users/42  -> 200 {"id":42,"username":"user42","email":"user42@example.com"}
  4. POST /api/users     -> 201 {"id":3,"username":"alice","email":"alice@example.com"}
Plus: Startup Latency (ms), Steady-State RSS Memory (MB), p50/p99 latency (us), and Pipelined GET /json (depth=16).
"""

import json
import os
import signal
import socket
import statistics
import subprocess
import sys
import tempfile
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
LUMA = str(ROOT / "build/luma")
FW_DIR = Path("/tmp/fw_bench")
LOAD_BIN = str(FW_DIR / "load_http")
BUN = "/Users/popsuk/.bun/bin/bun"
NODE = "/opt/homebrew/opt/node@22/bin/node"
DENO = "/opt/homebrew/bin/deno"
GO = "/opt/homebrew/bin/go"

CONNS = 64
THREADS = 4
WARM_MS = 600
DUR_MS = 2000

ENDPOINTS = [
    ("plaintext", "GET / HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: keep-alive\r\n\r\n", "Hello, World!"),
    ("json",      "GET /json HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: keep-alive\r\n\r\n", '"Hello, World!"'),
    ("param",     "GET /api/users/42 HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: keep-alive\r\n\r\n", '"user42"'),
    ("post_json",
     'POST /api/users HTTP/1.1\r\nHost: 127.0.0.1\r\nContent-Type: application/json\r\nContent-Length: 48\r\nConnection: keep-alive\r\n\r\n{"username":"alice","email":"alice@example.com"}',
     '"alice"'),
]

# Verify Content-Length of POST body matches exact byte length!
_post_body = '{"username":"alice","email":"alice@example.com"}'
assert len(_post_body) == 48

LUMORA_SRC = r"""import * as os from "os";
import { lumora, json, jsonObj, envInt } from "lumora";

function main() {
    let app = lumora();
    const port = envInt("PORT", 3000);
    const workers = envInt("WORKERS", 1);
    app.workers(workers);
    app.http3(false);
    app.use(json());

    app.get("/", (req, res) => {
        res.text("Hello, World!");
    });
    app.get("/json", (req, res) => {
        res.json(`{"message":"Hello, World!"}`);
    });
    app.get("/api/users/:id", (req, res) => {
        const id = req.params.int("id") ?? 0;
        res.json(jsonObj()
            .int("id", id)
            .str("username", `user${id}`)
            .str("email", `user${id}@example.com`)
            .build());
    });
    app.post("/api/users", (req, res) => {
        const u = req.body.str("username") ?? "";
        const e = req.body.str("email") ?? "";
        res.status(201).json(jsonObj()
            .int("id", 3)
            .str("username", u)
            .str("email", e)
            .build());
    });

    app.listen(port, () => {});
}
"""

ELYSIA_SRC = r"""import { Elysia } from 'elysia';
const port = Number(process.argv[2]);
new Elysia()
    .get('/', () => 'Hello, World!')
    .get('/json', () => ({ message: 'Hello, World!' }))
    .get('/api/users/:id', ({ params }) => {
        const id = Number(params.id);
        return { id, username: `user${id}`, email: `user${id}@example.com` };
    })
    .post('/api/users', ({ body, set }: any) => {
        set.status = 201;
        return { id: 3, username: body.username, email: body.email };
    })
    .listen({ hostname: '127.0.0.1', port });
"""

HONO_BUN_SRC = r"""import { Hono } from 'hono';
const port = Number(process.argv[2]);
const app = new Hono();
app.get('/', (c) => c.text('Hello, World!'));
app.get('/json', (c) => c.json({ message: 'Hello, World!' }));
app.get('/api/users/:id', (c) => {
    const id = Number(c.req.param('id'));
    return c.json({ id, username: `user${id}`, email: `user${id}@example.com` });
});
app.post('/api/users', async (c) => {
    const body = await c.req.json();
    return c.json({ id: 3, username: body.username, email: body.email }, 201);
});
Bun.serve({ hostname: '127.0.0.1', port, fetch: app.fetch });
"""

BUN_RAW_SRC = r"""const port = Number(process.argv[2]);
Bun.serve({
    hostname: '127.0.0.1',
    port,
    routes: {
        '/': new Response('Hello, World!'),
        '/json': Response.json({ message: 'Hello, World!' }),
        '/api/users/:id': (req) => {
            const id = Number(req.params.id);
            return Response.json({ id, username: `user${id}`, email: `user${id}@example.com` });
        },
        '/api/users': {
            POST: async (req) => {
                const body: any = await req.json();
                return Response.json({ id: 3, username: body.username, email: body.email }, { status: 201 });
            },
        },
    },
});
"""

HONO_DENO_SRC = r"""import { Hono } from 'file:///tmp/fw_bench/js/node_modules/hono/dist/index.js';
const port = Number(Deno.args[0]);
const app = new Hono();
app.get('/', (c: any) => c.text('Hello, World!'));
app.get('/json', (c: any) => c.json({ message: 'Hello, World!' }));
app.get('/api/users/:id', (c: any) => {
    const id = Number(c.req.param('id'));
    return c.json({ id, username: `user${id}`, email: `user${id}@example.com` });
});
app.post('/api/users', async (c: any) => {
    const body = await c.req.json();
    return c.json({ id: 3, username: body.username, email: body.email }, 201);
});
Deno.serve({ hostname: '127.0.0.1', port, onListen: () => {} }, app.fetch);
"""

FASTIFY_SRC = r"""const Fastify = require('fastify');
const port = Number(process.argv[2]);
const app = Fastify({ logger: false });
app.get('/', async () => 'Hello, World!');
app.get('/json', async () => ({ message: 'Hello, World!' }));
app.get('/api/users/:id', async (req) => {
    const id = Number(req.params.id);
    return { id, username: `user${id}`, email: `user${id}@example.com` };
});
app.post('/api/users', async (req, reply) => {
    const { username, email } = req.body;
    reply.code(201);
    return { id: 3, username, email };
});
app.listen({ host: '127.0.0.1', port });
"""

EXPRESS_SRC = r"""const express = require('express');
const port = Number(process.argv[2]);
const app = express();
app.disable('x-powered-by');
app.disable('etag');
app.use(express.json());
app.get('/', (req, res) => res.type('text/plain').send('Hello, World!'));
app.get('/json', (req, res) => res.json({ message: 'Hello, World!' }));
app.get('/api/users/:id', (req, res) => {
    const id = Number(req.params.id);
    res.json({ id, username: `user${id}`, email: `user${id}@example.com` });
});
app.post('/api/users', (req, res) => {
    const { username, email } = req.body;
    res.status(201).json({ id: 3, username, email });
});
app.listen(port, '127.0.0.1');
"""

GO_FIBER_SRC = r"""package main
import (
	"fmt"
	"os"
	"strconv"
	"github.com/gofiber/fiber/v2"
)
type CreateReq struct {
	Username string `json:"username"`
	Email    string `json:"email"`
}
type UserResp struct {
	ID       int    `json:"id"`
	Username string `json:"username"`
	Email    string `json:"email"`
}
func main() {
	port := os.Args[1]
	app := fiber.New(fiber.Config{DisableStartupMessage: true})
	app.Get("/", func(c *fiber.Ctx) error { return c.SendString("Hello, World!") })
	app.Get("/json", func(c *fiber.Ctx) error { return c.JSON(fiber.Map{"message": "Hello, World!"}) })
	app.Get("/api/users/:id", func(c *fiber.Ctx) error {
		id, _ := strconv.Atoi(c.Params("id"))
		return c.JSON(UserResp{ID: id, Username: fmt.Sprintf("user%d", id), Email: fmt.Sprintf("user%d@example.com", id)})
	})
	app.Post("/api/users", func(c *fiber.Ctx) error {
		var req CreateReq
		if err := c.BodyParser(&req); err != nil { return c.SendStatus(400) }
		return c.Status(201).JSON(UserResp{ID: 3, Username: req.Username, Email: req.Email})
	})
	_ = app.Listen("127.0.0.1:" + port)
}
"""

GO_GIN_SRC = r"""package main
import (
	"fmt"
	"net/http"
	"os"
	"strconv"
	"github.com/gin-gonic/gin"
)
type CreateReq struct {
	Username string `json:"username"`
	Email    string `json:"email"`
}
type UserResp struct {
	ID       int    `json:"id"`
	Username string `json:"username"`
	Email    string `json:"email"`
}
func main() {
	gin.SetMode(gin.ReleaseMode)
	r := gin.New()
	r.GET("/", func(c *gin.Context) { c.String(http.StatusOK, "Hello, World!") })
	r.GET("/json", func(c *gin.Context) { c.JSON(http.StatusOK, gin.H{"message": "Hello, World!"}) })
	r.GET("/api/users/:id", func(c *gin.Context) {
		id, _ := strconv.Atoi(c.Param("id"))
		c.JSON(http.StatusOK, UserResp{ID: id, Username: fmt.Sprintf("user%d", id), Email: fmt.Sprintf("user%d@example.com", id)})
	})
	r.POST("/api/users", func(c *gin.Context) {
		var req CreateReq
		if err := c.ShouldBindJSON(&req); err != nil { c.Status(400); return }
		c.JSON(http.StatusCreated, UserResp{ID: 3, Username: req.Username, Email: req.Email})
	})
	_ = r.Run("127.0.0.1:" + os.Args[1])
}
"""

GO_STD_SRC = r"""package main
import (
	"encoding/json"
	"fmt"
	"net/http"
	"os"
	"strconv"
)
type CreateReq struct {
	Username string `json:"username"`
	Email    string `json:"email"`
}
type UserResp struct {
	ID       int    `json:"id"`
	Username string `json:"username"`
	Email    string `json:"email"`
}
func main() {
	mux := http.NewServeMux()
	mux.HandleFunc("GET /{$}", func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "text/plain")
		_, _ = w.Write([]byte("Hello, World!"))
	})
	mux.HandleFunc("GET /json", func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		_, _ = w.Write([]byte(`{"message":"Hello, World!"}`))
	})
	mux.HandleFunc("GET /api/users/{id}", func(w http.ResponseWriter, r *http.Request) {
		id, _ := strconv.Atoi(r.PathValue("id"))
		w.Header().Set("Content-Type", "application/json")
		_ = json.NewEncoder(w).Encode(UserResp{ID: id, Username: fmt.Sprintf("user%d", id), Email: fmt.Sprintf("user%d@example.com", id)})
	})
	mux.HandleFunc("POST /api/users", func(w http.ResponseWriter, r *http.Request) {
		var req CreateReq
		if err := json.NewDecoder(r.Body).Decode(&req); err != nil { w.WriteHeader(400); return }
		w.Header().Set("Content-Type", "application/json")
		w.WriteHeader(201)
		_ = json.NewEncoder(w).Encode(UserResp{ID: 3, Username: req.Username, Email: req.Email})
	})
	_ = http.ListenAndServe("127.0.0.1:"+os.Args[1], mux)
}
"""


def pick_port():
    with socket.socket() as s:
        s.bind(("127.0.0.1", 0))
        return s.getsockname()[1]


def pgid_rss_mb(pid):
    try:
        out = subprocess.check_output(["ps", "-o", "rss=", "-g", str(os.getpgid(pid))], text=True)
        kb = sum(int(x) for x in out.split() if x.isdigit())
        return round(kb / 1024.0, 2)
    except Exception:
        return 0.0


def kill_proc(proc):
    try:
        os.killpg(os.getpgid(proc.pid), signal.SIGTERM)
    except Exception:
        pass
    try:
        proc.wait(timeout=2)
    except Exception:
        try:
            os.killpg(os.getpgid(proc.pid), signal.SIGKILL)
        except Exception:
            pass
        try:
            proc.wait(timeout=1)
        except Exception:
            pass


def wait_ready(port, proc, timeout=10.0):
    t0 = time.perf_counter()
    deadline = t0 + timeout
    while time.perf_counter() < deadline:
        if proc.poll() is not None:
            raise RuntimeError(f"Server exited early with rc={proc.returncode}")
        try:
            with socket.create_connection(("127.0.0.1", port), timeout=0.2) as s:
                s.sendall(b"GET / HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: close\r\n\r\n")
                data = s.recv(512)
                if b"Hello, World!" in data:
                    return (time.perf_counter() - t0) * 1000.0
        except OSError:
            time.sleep(0.002)
    raise RuntimeError(f"Timeout waiting for server on port {port}")


def build_all():
    # 1. Lumora native ARM64
    luma_dir = FW_DIR / "lumora_app"
    (luma_dir / "src").mkdir(parents=True, exist_ok=True)
    (luma_dir / "luma.toml").write_text(
        '[package]\nname = "lumora_bench"\nversion = "0.1.0"\nedition = "2026"\nluma_version = "0.10.12"\n\n'
        '[dependencies]\nlumora = { version = "0.0.1" }\n'
    )
    (luma_dir / "src/main.lm").write_text(LUMORA_SRC)
    (FW_DIR / "lumora_bin").unlink(missing_ok=True)
    subprocess.run([LUMA, "build", "--release", "--single-core", "-o", str(FW_DIR / "lumora_bin")],
                   cwd=luma_dir, check=True, stdout=subprocess.DEVNULL)

    # 2. JS/TS servers
    js = FW_DIR / "js"
    (js / "elysia.ts").write_text(ELYSIA_SRC)
    (js / "hono_bun.ts").write_text(HONO_BUN_SRC)
    (js / "bun_raw.ts").write_text(BUN_RAW_SRC)
    (js / "hono_deno.ts").write_text(HONO_DENO_SRC)
    (js / "fastify.cjs").write_text(FASTIFY_SRC)
    (js / "express.cjs").write_text(EXPRESS_SRC)

    # 3. Go Fiber, Go Gin, Go net/http
    (FW_DIR / "go_fiber/main.go").write_text(GO_FIBER_SRC)
    subprocess.run([GO, "build", "-ldflags=-s -w", "-o", str(FW_DIR / "go_fiber_bin"), "."],
                   cwd=FW_DIR / "go_fiber", check=True)
    (FW_DIR / "go_gin/main.go").write_text(GO_GIN_SRC)
    subprocess.run([GO, "build", "-ldflags=-s -w", "-o", str(FW_DIR / "go_gin_bin"), "."],
                   cwd=FW_DIR / "go_gin", check=True)
    (FW_DIR / "go_std").mkdir(exist_ok=True)
    (FW_DIR / "go_std/main.go").write_text(GO_STD_SRC)
    subprocess.run([GO, "build", "-ldflags=-s -w", "-o", str(FW_DIR / "go_std_bin"), "main.go"],
                   cwd=FW_DIR / "go_std", check=True)


def run_suite():
    build_all()

    # Prepare request payload files
    req_files = {}
    for name, payload, exp in ENDPOINTS:
        p = FW_DIR / f"req_{name}.txt"
        p.write_bytes(payload.encode())
        req_files[name] = (str(p), exp)

    frameworks = [
        ("Lumora (Luma 1c)",   lambda port: ([str(FW_DIR / "lumora_bin")], {"PORT": str(port), "WORKERS": "1"})),
        ("Lumora (Luma 4c)",   lambda port: ([str(FW_DIR / "lumora_bin")], {"PORT": str(port), "WORKERS": "4"})),
        ("ElysiaJS (Bun)",     lambda port: ([BUN, str(FW_DIR / "js/elysia.ts"), str(port)], {})),
        ("Hono (Bun)",         lambda port: ([BUN, str(FW_DIR / "js/hono_bun.ts"), str(port)], {})),
        ("Bun.serve (Raw)",    lambda port: ([BUN, str(FW_DIR / "js/bun_raw.ts"), str(port)], {})),
        ("Hono (Deno)",        lambda port: ([DENO, "run", "--allow-net", "--allow-read", str(FW_DIR / "js/hono_deno.ts"), str(port)], {})),
        ("Fastify (Node 22)",  lambda port: ([NODE, str(FW_DIR / "js/fastify.cjs"), str(port)], {})),
        ("Express (Node 22)",  lambda port: ([NODE, str(FW_DIR / "js/express.cjs"), str(port)], {})),
        ("Go Fiber (v2)",      lambda port: ([str(FW_DIR / "go_fiber_bin"), str(port)], {})),
        ("Go Gin",             lambda port: ([str(FW_DIR / "go_gin_bin"), str(port)], {})),
        ("Go net/http",        lambda port: ([str(FW_DIR / "go_std_bin"), str(port)], {})),
    ]
    axum_bin = FW_DIR / "rust_axum/target/release/bench_axum"
    if axum_bin.is_file():
        frameworks.append(("Rust Axum (Tokio)", lambda port: ([str(axum_bin), str(port)], {})))

    print(f"=== Web Framework Benchmark ({len(frameworks)} frameworks, {CONNS} conns, {THREADS} kqueue threads, {DUR_MS}ms/endpoint) ===", flush=True)
    results = []

    for fw_name, make_cmd in frameworks:
        port = pick_port()
        cmd, extra_env = make_cmd(port)
        env = os.environ.copy()
        env.update(extra_env)
        proc = subprocess.Popen(cmd, env=env, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, start_new_session=True)
        try:
            startup_ms = wait_ready(port, proc)
            ep_res = {}
            for ep_name, _, _ in ENDPOINTS:
                rf, exp = req_files[ep_name]
                out = subprocess.check_output(
                    [LOAD_BIN, str(port), str(THREADS), str(CONNS), "1", str(WARM_MS), str(DUR_MS), rf, exp],
                    text=True, timeout=15
                ).strip()
                ep_res[ep_name] = json.loads(out)

            # Pipelined depth=16 GET /json ceiling test
            rf, exp = req_files["json"]
            out_p16 = subprocess.check_output(
                [LOAD_BIN, str(port), str(THREADS), str(CONNS), "16", str(WARM_MS), str(DUR_MS), rf, exp],
                text=True, timeout=15
            ).strip()
            ep_res["json_p16"] = json.loads(out_p16)

            rss_mb = pgid_rss_mb(proc.pid)
            rec = {
                "name": fw_name,
                "startup_ms": round(startup_ms, 2),
                "rss_mb": rss_mb,
                "endpoints": ep_res,
            }
            results.append(rec)
            print(
                f"  {fw_name:20s} | start={startup_ms:6.1f}ms | rss={rss_mb:5.1f}MB | "
                f"txt={ep_res['plaintext']['rps']:8.0f} | json={ep_res['json']['rps']:8.0f} | "
                f"param={ep_res['param']['rps']:8.0f} | post={ep_res['post_json']['rps']:8.0f} | "
                f"p16={ep_res['json_p16']['rps']:9.0f} (err={sum(v['err'] for v in ep_res.values())})",
                flush=True
            )
        finally:
            kill_proc(proc)
            time.sleep(0.1)

    out_path = ROOT / "bench/bench_frameworks/results_frameworks.json"
    out_path.write_text(json.dumps(results, indent=2) + "\n")
    print(f"\nSaved results to {out_path}")


if __name__ == "__main__":
    run_suite()
