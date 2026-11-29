import { env, runDurableObjectAlarm, runInDurableObject } from "cloudflare:test";
import { exports } from "cloudflare:workers";
import { type MockInstance, afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { CODE_ALPHABET } from "../src/code";
import { MAX_MESSAGE_BYTES, PING_FRAME, PONG_FRAME, STALE_AFTER_MS } from "../src/room";

const ORIGIN = "https://teleport.example.workers.dev";
const TURN_URL = "https://rtc.live.cloudflare.com/v1/turn/keys/test-key-id/credentials/generate-ice-servers";
const TURN_SERVERS = [
	{ urls: ["stun:stun.cloudflare.com:3478"] },
	{
		urls: ["turn:turn.cloudflare.com:3478?transport=udp", "turns:turn.cloudflare.com:443?transport=tcp"],
		username: "turn-user",
		credential: "turn-pass",
	},
];
const STUN_ONLY = [{ urls: ["stun:stun.cloudflare.com:3478"] }];
// The per-IP limits in wrangler.jsonc ("ratelimits"), per 60 s window.
const CREATE_LIMIT = 20;
const JOIN_LIMIT = 30;

type Message = { type: string; [key: string]: unknown };

/** A test-side WebSocket that buffers frames so assertions can await them in order. */
class Client {
	private readonly queue: Message[] = [];
	private readonly waiters: ((m: Message) => void)[] = [];
	readonly closed: Promise<CloseEvent>;

	constructor(readonly ws: WebSocket) {
		ws.addEventListener("message", (event) => {
			const message = JSON.parse(event.data as string) as Message;
			const waiter = this.waiters.shift();
			if (waiter) waiter(message);
			else this.queue.push(message);
		});
		const closed = Promise.withResolvers<CloseEvent>();
		ws.addEventListener("close", closed.resolve);
		this.closed = closed.promise;
		ws.accept();
	}

	next(): Promise<Message> {
		const queued = this.queue.shift();
		if (queued) return Promise.resolve(queued);
		const { promise, resolve } = Promise.withResolvers<Message>();
		this.waiters.push(resolve);
		return promise;
	}

	send(value: unknown): void {
		this.ws.send(typeof value === "string" ? value : JSON.stringify(value));
	}
}

/**
 * A new client address per call by default, so the per-IP rate limits only
 * bite in the tests that reuse one address on purpose.
 */
function freshIp(): string {
	const groups = Array.from(crypto.getRandomValues(new Uint16Array(3)), (n) => n.toString(16));
	return `2001:db8:${groups.join(":")}::1`;
}

function postRooms(ip = freshIp()): Promise<Response> {
	return exports.default.fetch(`${ORIGIN}/rooms`, { method: "POST", headers: { "CF-Connecting-IP": ip } });
}

async function createRoom(): Promise<string> {
	const res = await postRooms();
	expect(res.status).toBe(201);
	const body = await res.json<{ code: string; join_url: string }>();
	return body.code;
}

function upgrade(code: string, ip = freshIp()): Promise<Response> {
	return exports.default.fetch(`${ORIGIN}/rooms/${code}/ws`, { headers: { Upgrade: "websocket", "CF-Connecting-IP": ip } });
}

async function connect(code: string): Promise<Client> {
	const res = await upgrade(code);
	expect(res.status).toBe(101);
	const ws = res.webSocket;
	if (!ws) throw new Error("101 without a webSocket");
	return new Client(ws);
}

/**
 * Makes the socket in `role`'s slot look accepted (and never pinged) longer
 * ago than the stale limit; workerd's clock can't be advanced from a test.
 */
async function backdateLastPing(code: string, role: "host" | "guest"): Promise<void> {
	await runInDurableObject(env.ROOMS.getByName(code), (_room, state) => {
		for (const ws of state.getWebSockets(role)) {
			ws.serializeAttachment({ ...ws.deserializeAttachment(), pingedAt: Date.now() - STALE_AFTER_MS - 1000 });
		}
	});
}

/**
 * Limiter windows are aligned to the wall clock; waits out the end of one so
 * a test's burst doesn't straddle a reset. A real wait: the limiter counts in
 * miniflare's own clock, which fake timers here can't move.
 */
async function awayFromWindowEdge(): Promise<void> {
	const intoWindow = Date.now() % 60_000;
	if (intoWindow <= 57_000) return;
	const { promise, resolve } = Promise.withResolvers<void>();
	setTimeout(resolve, 60_000 - intoWindow + 100);
	await promise;
}

let turnFetch: MockInstance<typeof fetch>;

beforeEach(() => {
	turnFetch = vi.spyOn(globalThis, "fetch").mockImplementation(async () => Response.json({ iceServers: TURN_SERVERS }));
});

afterEach(() => {
	vi.restoreAllMocks();
});

describe("POST /rooms", () => {
	it("creates a room with a 6-char code and a join URL", async () => {
		const res = await postRooms();
		expect(res.status).toBe(201);
		const body = await res.json<{ code: string; join_url: string }>();
		expect(body.code).toMatch(new RegExp(`^[${CODE_ALPHABET}]{6}$`));
		expect(body.join_url).toBe(`${ORIGIN}/j/${body.code}`);
	});

	it("rejects other methods", async () => {
		const res = await exports.default.fetch(`${ORIGIN}/rooms`);
		expect(res.status).toBe(405);
		expect(res.headers.get("Allow")).toBe("POST");
	});
});

describe("GET /j/<code>", () => {
	it("serves a join page with the code and the app link", async () => {
		const res = await exports.default.fetch(`${ORIGIN}/j/k7q2mx`);
		expect(res.status).toBe(200);
		expect(res.headers.get("Content-Type")).toBe("text/html; charset=utf-8");
		const html = await res.text();
		expect(html).toContain('href="teleport://join/K7Q2MX"');
		expect(html).toContain('window.location.href = "teleport://join/K7Q2MX"');
		expect(html).toContain(">K7Q2MX</span>");
		expect(html).toContain('name="viewport"');
		expect(html).toContain("--bg: #0B0F14");
		expect(html).toContain("--accent: #5EEAD4");
		// No third-party fetches: the page loads nothing but itself.
		expect(html).not.toMatch(/<link|@import|url\(|src="http/);
	});

	it("404s for something that can't be a code", async () => {
		expect((await exports.default.fetch(`${ORIGIN}/j/NOPE0`)).status).toBe(404);
		expect((await exports.default.fetch(`${ORIGIN}/j/%3Cscript%3E`)).status).toBe(404);
	});
});

describe("GET /rooms/<code>/ws", () => {
	it("pairs host and guest and relays signals verbatim", async () => {
		const code = await createRoom();

		const host = await connect(code);
		const hostWelcome = await host.next();
		expect(hostWelcome).toEqual({ type: "welcome", role: "host", peer_present: false, ice_servers: TURN_SERVERS });

		const guest = await connect(code.toLowerCase());
		expect(await guest.next()).toEqual({ type: "welcome", role: "guest", peer_present: true, ice_servers: TURN_SERVERS });
		expect(await host.next()).toEqual({ type: "peer_joined" });

		const offer = { kind: "offer", description: { type: "offer", sdp: "v=0\r\no=- 1 2 IN IP4 127.0.0.1\r\n" } };
		host.send({ type: "signal", data: offer });
		expect(await guest.next()).toEqual({ type: "signal", data: offer });

		const answer = { kind: "answer", description: { type: "answer", sdp: "v=0\r\n" } };
		guest.send({ type: "signal", data: answer });
		expect(await host.next()).toEqual({ type: "signal", data: answer });

		const candidate = { kind: "candidate", candidate: { candidate: "candidate:1 1 udp 1 1.2.3.4 5 typ host", sdpMid: "0", sdpMLineIndex: 0 } };
		guest.send({ type: "signal", data: candidate });
		expect(await host.next()).toEqual({ type: "signal", data: candidate });

		expect(turnFetch).toHaveBeenCalledTimes(2);
		const [url, init] = turnFetch.mock.calls[0] ?? [];
		expect(String(url)).toBe(TURN_URL);
		expect(init?.method).toBe("POST");
		expect(new Headers(init?.headers).get("Authorization")).toBe("Bearer test-token");
		expect(JSON.parse(String(init?.body))).toEqual({ ttl: 7200 });
	});

	it("409s a third peer", async () => {
		const code = await createRoom();
		await connect(code);
		await connect(code);
		const third = await upgrade(code);
		expect(third.status).toBe(409);
	});

	it("404s an unknown or malformed code", async () => {
		expect((await upgrade("ZZZZZZ")).status).toBe(404);
		expect((await upgrade("abc")).status).toBe(404);
	});

	it("426s a plain GET", async () => {
		const code = await createRoom();
		expect((await exports.default.fetch(`${ORIGIN}/rooms/${code}/ws`)).status).toBe(426);
	});

	it("sends peer_left (disconnected) when the other peer's socket closes and frees its slot", async () => {
		const code = await createRoom();
		const host = await connect(code);
		await host.next();
		const guest = await connect(code);
		await guest.next();
		await host.next();

		guest.ws.close(1000, "done");
		expect(await host.next()).toEqual({ type: "peer_left", reason: "disconnected" });
		expect((await guest.closed).code).toBe(1000);

		const again = await connect(code);
		expect(await again.next()).toMatchObject({ type: "welcome", role: "guest" });
		expect(await host.next()).toEqual({ type: "peer_joined" });
	});

	it("gives a reconnecting host its free slot back", async () => {
		const code = await createRoom();
		const host = await connect(code);
		await host.next();
		const guest = await connect(code);
		await guest.next();

		host.ws.close(1000);
		await host.closed;
		expect(await guest.next()).toEqual({ type: "peer_left", reason: "disconnected" });

		const back = await connect(code);
		expect(await back.next()).toMatchObject({ type: "welcome", role: "host", peer_present: true });
		expect(await guest.next()).toEqual({ type: "peer_joined" });
	});

	it("evicts a slot whose socket stopped pinging instead of answering 409", async () => {
		const code = await createRoom();
		const host = await connect(code);
		await host.next();
		const guest = await connect(code);
		await guest.next();
		expect(await host.next()).toEqual({ type: "peer_joined" });

		await backdateLastPing(code, "guest");

		const fresh = await connect(code);
		expect(await fresh.next()).toMatchObject({ type: "welcome", role: "guest", peer_present: true });
		const close = await guest.closed;
		expect(close.code).toBe(4000);
		expect(close.reason).toBe("stale");
		expect(await host.next()).toEqual({ type: "peer_left", reason: "disconnected" });
		expect(await host.next()).toEqual({ type: "peer_joined" });

		const offer = { kind: "offer", description: { type: "offer", sdp: "v=0\r\n" } };
		host.send({ type: "signal", data: offer });
		expect(await fresh.next()).toEqual({ type: "signal", data: offer });
	});

	it("evicts a lone stale socket before allocating, so a reconnecting host gets host back", async () => {
		const code = await createRoom();
		const host = await connect(code);
		await host.next();

		await backdateLastPing(code, "host");

		const back = await connect(code);
		expect(await back.next()).toMatchObject({ type: "welcome", role: "host", peer_present: false });
		const close = await host.closed;
		expect(close.code).toBe(4000);
		expect(close.reason).toBe("stale");

		const guest = await connect(code);
		expect(await guest.next()).toMatchObject({ type: "welcome", role: "guest", peer_present: true });
		expect(await back.next()).toEqual({ type: "peer_joined" });
	});

	it("evicts both sockets when both went stale", async () => {
		const code = await createRoom();
		const host = await connect(code);
		await host.next();
		const guest = await connect(code);
		await guest.next();
		await host.next();

		await backdateLastPing(code, "host");
		await backdateLastPing(code, "guest");

		const fresh = await connect(code);
		expect(await fresh.next()).toMatchObject({ type: "welcome", role: "host", peer_present: false });
		expect((await host.closed).code).toBe(4000);
		expect((await guest.closed).code).toBe(4000);
	});

	it("still 409s when the old socket's last runtime-answered ping is recent", async () => {
		const code = await createRoom();
		const host = await connect(code);
		await host.next();
		const guest = await connect(code);
		await guest.next();

		await backdateLastPing(code, "guest");
		guest.send(PING_FRAME);
		expect(await guest.next()).toEqual(JSON.parse(PONG_FRAME));

		expect((await upgrade(code)).status).toBe(409);
	});

	it("still 409s when the old socket's last object-answered ping is recent", async () => {
		const code = await createRoom();
		const host = await connect(code);
		await host.next();
		const guest = await connect(code);
		await guest.next();

		await backdateLastPing(code, "guest");
		// Not the exact auto-response frame, so the object's own handler must answer.
		guest.send('{ "type" : "ping" }');
		expect(await guest.next()).toEqual({ type: "pong" });

		expect((await upgrade(code)).status).toBe(409);
	});

	it("turns bye into peer_left (bye) and closes the sender", async () => {
		const code = await createRoom();
		const host = await connect(code);
		await host.next();
		const guest = await connect(code);
		await guest.next();
		await host.next();

		guest.send({ type: "bye" });
		expect(await host.next()).toEqual({ type: "peer_left", reason: "bye" });
		const close = await guest.closed;
		expect(close.code).toBe(1000);
		expect(close.reason).toBe("bye");
	});

	it("reports malformed messages and keeps the connection", async () => {
		const code = await createRoom();
		const host = await connect(code);
		await host.next();

		host.send("not json");
		expect(await host.next()).toEqual({ type: "error", reason: "invalid JSON" });

		host.send([1, 2]);
		expect(await host.next()).toMatchObject({ type: "error" });

		host.send({ type: "teleport" });
		expect(await host.next()).toMatchObject({ type: "error" });

		host.send({ type: "signal", data: "offer" });
		expect(await host.next()).toMatchObject({ type: "error", reason: expect.stringContaining("data") });

		host.send({ type: "signal", data: { kind: "offer", sdp: "x".repeat(MAX_MESSAGE_BYTES) } });
		expect(await host.next()).toEqual({ type: "error", reason: `message larger than ${MAX_MESSAGE_BYTES} bytes` });

		host.ws.send(new Uint8Array([1, 2, 3]));
		expect(await host.next()).toEqual({ type: "error", reason: "binary frames are not supported" });

		host.send({ type: "ping" });
		expect(await host.next()).toEqual({ type: "pong" });
	});

	it("answers the exact ping frame", async () => {
		const code = await createRoom();
		const host = await connect(code);
		await host.next();
		host.send(PING_FRAME);
		expect(await host.next()).toEqual(JSON.parse(PONG_FRAME));
	});

	it("falls back to STUN when TURN credentials fail", async () => {
		turnFetch.mockImplementation(async () => new Response("unauthorized", { status: 401 }));
		const code = await createRoom();
		const host = await connect(code);
		expect(await host.next()).toEqual({ type: "welcome", role: "host", peer_present: false, ice_servers: STUN_ONLY });

		turnFetch.mockImplementation(async () => {
			throw new TypeError("network down");
		});
		const guest = await connect(code);
		expect(await guest.next()).toEqual({ type: "welcome", role: "guest", peer_present: true, ice_servers: STUN_ONLY });
	});

	it("falls back to STUN when the TURN response has no servers", async () => {
		turnFetch.mockImplementation(async () => Response.json({ iceServers: [] }));
		const code = await createRoom();
		const host = await connect(code);
		expect(await host.next()).toEqual({ type: "welcome", role: "host", peer_present: false, ice_servers: STUN_ONLY });
	});

	it("hands out one UDP TURN URL per host (ex_ice misroutes a second one on the same socket)", async () => {
		const cloudflare = [
			{ urls: ["stun:stun.cloudflare.com:3478", "stun:stun.cloudflare.com:443"] },
			{
				urls: [
					"turn:turn.cloudflare.com:3478?transport=udp",
					"turn:turn.cloudflare.com:3478?transport=tcp",
					"turns:turn.cloudflare.com:5349?transport=tcp",
					"turn:turn.cloudflare.com:443?transport=udp",
					"turn:turn.cloudflare.com:80?transport=tcp",
					"turns:turn.cloudflare.com:443?transport=tcp",
				],
				username: "turn-user",
				credential: "turn-pass",
			},
		];
		turnFetch.mockImplementation(async () => Response.json({ iceServers: cloudflare }));
		const code = await createRoom();
		const host = await connect(code);
		const welcome = (await host.next()) as unknown as { ice_servers: { urls: string[] }[] };
		expect(welcome.ice_servers[0]).toEqual(cloudflare[0]);
		expect(welcome.ice_servers[1]).toEqual({
			...cloudflare[1],
			urls: [
				"turn:turn.cloudflare.com:3478?transport=udp",
				"turn:turn.cloudflare.com:3478?transport=tcp",
				"turns:turn.cloudflare.com:5349?transport=tcp",
				"turn:turn.cloudflare.com:80?transport=tcp",
				"turns:turn.cloudflare.com:443?transport=tcp",
			],
		});
	});

	it("expires the room after its alarm fires", async () => {
		const code = await createRoom();
		const host = await connect(code);
		await host.next();

		expect(await runDurableObjectAlarm(env.ROOMS.getByName(code))).toBe(true);
		const close = await host.closed;
		expect(close.reason).toBe("room expired");
		expect((await upgrade(code)).status).toBe(404);
	});

	it("404s a join whose TURN request outlived the room", async () => {
		const code = await createRoom();
		const turnStarted = Promise.withResolvers<void>();
		const turnRelease = Promise.withResolvers<void>();
		turnFetch.mockImplementationOnce(async () => {
			turnStarted.resolve();
			await turnRelease.promise;
			return Response.json({ iceServers: TURN_SERVERS });
		});

		const pending = upgrade(code);
		await turnStarted.promise;
		expect(await runDurableObjectAlarm(env.ROOMS.getByName(code))).toBe(true);
		turnRelease.resolve();

		expect((await pending).status).toBe(404);
	});
});

describe("rate limits", () => {
	it("429s room creation past the per-IP limit without affecting other IPs", async () => {
		await awayFromWindowEdge();
		const ip = freshIp();
		for (let i = 0; i < CREATE_LIMIT; i++) expect((await postRooms(ip)).status).toBe(201);

		const limited = await postRooms(ip);
		expect(limited.status).toBe(429);
		expect(limited.headers.get("Retry-After")).toBe("60");
		expect(await limited.json()).toMatchObject({ error: "rate_limited" });

		expect((await postRooms(freshIp())).status).toBe(201);
	});

	it("429s joins past the per-IP limit before the room or TURN is touched", async () => {
		await awayFromWindowEdge();
		const ip = freshIp();
		for (let i = 0; i < JOIN_LIMIT; i++) expect((await upgrade("ZZZZZZ", ip)).status).toBe(404);

		const code = await createRoom();
		const limited = await upgrade(code, ip);
		expect(limited.status).toBe(429);
		expect(limited.headers.get("Retry-After")).toBe("60");
		expect(await limited.json()).toMatchObject({ error: "rate_limited" });
		expect(turnFetch).not.toHaveBeenCalled();

		// The refused join took no slot, and other addresses still get in.
		const host = await connect(code);
		expect(await host.next()).toMatchObject({ type: "welcome", role: "host", peer_present: false });
		expect(turnFetch).toHaveBeenCalledTimes(1);
	});
});
