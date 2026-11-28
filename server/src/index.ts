import { generateCode, normalizeCode } from "./code";
import { joinPage } from "./join_page";

export { Room } from "./room";

// 31^6 ≈ 887 million codes, so drawing one that a live room already holds is
// rare; a few redraws make the 503 practically unreachable.
const CREATE_ATTEMPTS = 5;

/** Both limiters count over 60 s windows (wrangler.jsonc). */
const RATE_LIMIT_PERIOD_S = 60;

const JOIN_PATH = /^\/j\/([^/]+)\/?$/;
const WS_PATH = /^\/rooms\/([^/]+)\/ws$/;

export default {
	async fetch(request, env): Promise<Response> {
		const url = new URL(request.url);

		if (url.pathname === "/rooms") {
			if (request.method !== "POST") return methodNotAllowed("POST");
			if (!(await withinLimit(env.CREATE_LIMITER, request))) return rateLimited("room creation");
			return createRoom(env, url.origin);
		}

		const join = JOIN_PATH.exec(url.pathname);
		if (join) {
			if (request.method !== "GET" && request.method !== "HEAD") return methodNotAllowed("GET, HEAD");
			const code = normalizeCode(join[1] ?? "");
			if (!code) return new Response("unknown code\n", { status: 404 });
			return new Response(joinPage(code), {
				headers: { "Content-Type": "text/html; charset=utf-8", "Cache-Control": "no-store" },
			});
		}

		const ws = WS_PATH.exec(url.pathname);
		if (ws) {
			if (request.method !== "GET") return methodNotAllowed("GET");
			if (request.headers.get("Upgrade")?.toLowerCase() !== "websocket") {
				return new Response("expected a WebSocket upgrade\n", { status: 426, headers: { Upgrade: "websocket" } });
			}
			const code = normalizeCode(ws[1] ?? "");
			if (!code) return new Response("unknown or expired code\n", { status: 404 });
			// Checked before the room is touched: a join that gets a slot mints
			// TURN credentials, and failed joins would otherwise probe codes freely.
			if (!(await withinLimit(env.JOIN_LIMITER, request))) return rateLimited("join");
			return env.ROOMS.getByName(code).fetch(request);
		}

		return new Response("not found\n", { status: 404 });
	},
} satisfies ExportedHandler<Env>;

async function createRoom(env: Env, origin: string): Promise<Response> {
	for (let attempt = 0; attempt < CREATE_ATTEMPTS; attempt++) {
		const code = generateCode();
		if (await env.ROOMS.getByName(code).create()) {
			console.log({ msg: "[teleport] room created" });
			return Response.json({ code, join_url: `${origin}/j/${code}` }, { status: 201 });
		}
	}
	console.error({ msg: "[teleport] no free code", attempts: CREATE_ATTEMPTS });
	return new Response("could not allocate a room code\n", { status: 503 });
}

async function withinLimit(limiter: RateLimit, request: Request): Promise<boolean> {
	// Cloudflare sets this on every request it routes to the Worker; only local
	// tools may omit it, and those can share one bucket.
	const key = request.headers.get("CF-Connecting-IP") ?? "unknown";
	const { success } = await limiter.limit({ key });
	return success;
}

function rateLimited(what: "room creation" | "join"): Response {
	console.log({ msg: "[teleport] rate limited", what });
	return Response.json(
		{ error: "rate_limited", reason: `too many ${what} requests; retry in a minute` },
		{ status: 429, headers: { "Retry-After": String(RATE_LIMIT_PERIOD_S) } },
	);
}

function methodNotAllowed(allow: string): Response {
	return new Response("method not allowed\n", { status: 405, headers: { Allow: allow } });
}
