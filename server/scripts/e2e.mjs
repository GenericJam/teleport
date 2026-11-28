// End-to-end check against a deployed signaling Worker.
// Usage: node scripts/e2e.mjs https://teleport.<subdomain>.workers.dev
// Prints only URL schemes and whether TURN username/credential are present,
// never the credentials themselves.
import { request as httpRequest } from "node:http";
import { request as httpsRequest } from "node:https";
import { randomBytes } from "node:crypto";
import assert from "node:assert/strict";

const base = new URL(process.argv[2] ?? "https://teleport.teleport-signal.workers.dev");
const wsBase = `${base.protocol === "https:" ? "wss" : "ws"}://${base.host}`;

function step(label, detail = "") {
	console.log(`ok  ${label}${detail ? `  ${detail}` : ""}`);
}

/** Buffers frames so the checks can await them in order. */
function open(code) {
	const ws = new WebSocket(`${wsBase}/rooms/${code}/ws`);
	const queue = [];
	const waiters = [];
	ws.addEventListener("message", (event) => {
		const message = JSON.parse(event.data);
		const waiter = waiters.shift();
		if (waiter) waiter(message);
		else queue.push(message);
	});
	const closed = new Promise((resolve) => ws.addEventListener("close", resolve));
	const opened = new Promise((resolve, reject) => {
		ws.addEventListener("open", resolve, { once: true });
		ws.addEventListener("error", () => reject(new Error(`WebSocket to ${code} failed`)), { once: true });
	});
	const next = () => {
		if (queue.length > 0) return Promise.resolve(queue.shift());
		const { promise, resolve, reject } = Promise.withResolvers();
		const timer = setTimeout(() => reject(new Error("no message within 10 s")), 10_000);
		waiters.push((m) => {
			clearTimeout(timer);
			resolve(m);
		});
		return promise;
	};
	return { ws, opened, closed, next, send: (m) => ws.send(typeof m === "string" ? m : JSON.stringify(m)) };
}

/** Status of a raw upgrade attempt; WebSocket clients hide non-101 statuses. */
function upgradeStatus(code) {
	const { promise, resolve, reject } = Promise.withResolvers();
	const request = base.protocol === "https:" ? httpsRequest : httpRequest;
	const req = request(new URL(`/rooms/${code}/ws`, base), {
		headers: {
			Connection: "Upgrade",
			Upgrade: "websocket",
			"Sec-WebSocket-Version": "13",
			"Sec-WebSocket-Key": randomBytes(16).toString("base64"),
		},
	});
	req.on("response", (res) => {
		res.resume();
		resolve(res.statusCode);
	});
	req.on("upgrade", (res, socket) => {
		socket.destroy();
		resolve(res.statusCode);
	});
	req.on("error", reject);
	req.end();
	return promise;
}

function describeIce(servers) {
	return servers.map((server) => {
		const urls = Array.isArray(server.urls) ? server.urls : [server.urls];
		const schemes = urls.map((u) => {
			const transport = /transport=(\w+)/.exec(u)?.[1];
			const port = /:(\d+)/.exec(u.split("?")[0])?.[1];
			return `${u.split(":")[0]}${port ? `:${port}` : ""}${transport ? `/${transport}` : ""}`;
		});
		return { schemes, username: typeof server.username === "string", credential: typeof server.credential === "string" };
	});
}

const created = await fetch(new URL("/rooms", base), { method: "POST" });
assert.equal(created.status, 201);
const { code, join_url } = await created.json();
assert.match(code, /^[23456789ABCDEFGHJKMNPQRSTUVWXYZ]{6}$/);
assert.equal(join_url, `${base.origin}/j/${code}`);
step("POST /rooms -> 201", `code=${code}`);

const page = await fetch(join_url);
assert.equal(page.status, 200);
assert.ok((await page.text()).includes(`teleport://join/${code}`));
step("GET /j/<code> -> 200 with teleport:// link");

assert.equal(await upgradeStatus("ZZZZZZ"), 404);
step("unknown code -> 404");

const host = open(code);
await host.opened;
const hostWelcome = await host.next();
assert.equal(hostWelcome.type, "welcome");
assert.equal(hostWelcome.role, "host");
assert.equal(hostWelcome.peer_present, false);
const ice = describeIce(hostWelcome.ice_servers);
const turn = ice.find((s) => s.schemes.some((x) => x.startsWith("turn")));
assert.ok(turn, "ice_servers has a turn: URL");
assert.ok(turn.username && turn.credential, "TURN entry has username and credential");
step("host welcome role=host peer_present=false");
for (const s of ice) console.log(`      ice: ${s.schemes.join(", ")}  username=${s.username} credential=${s.credential}`);

const guest = open(code.toLowerCase());
await guest.opened;
const guestWelcome = await guest.next();
assert.equal(guestWelcome.role, "guest");
assert.equal(guestWelcome.peer_present, true);
step("guest (lower-case code) welcome role=guest peer_present=true");
assert.deepEqual(await host.next(), { type: "peer_joined" });
step("host got peer_joined");

assert.equal(await upgradeStatus(code), 409);
step("third peer -> 409");

const offer = { kind: "offer", description: { type: "offer", sdp: "v=0\r\no=- 4611731400430051336 2 IN IP4 127.0.0.1\r\ns=-\r\nt=0 0\r\n" } };
host.send({ type: "signal", data: offer });
assert.deepEqual(await guest.next(), { type: "signal", data: offer });
step("offer relayed host -> guest verbatim");

const candidate = { kind: "candidate", candidate: { candidate: "candidate:1 1 udp 2122260223 192.0.2.1 54321 typ host", sdpMid: "0", sdpMLineIndex: 0 } };
guest.send({ type: "signal", data: candidate });
assert.deepEqual(await host.next(), { type: "signal", data: candidate });
step("candidate relayed guest -> host verbatim");

host.send('{"type":"ping"}');
assert.deepEqual(await host.next(), { type: "pong" });
step("ping -> pong");

host.send("not json");
assert.equal((await host.next()).type, "error");
step("malformed message -> error");

guest.ws.close(1000, "done");
assert.deepEqual(await host.next(), { type: "peer_left", reason: "disconnected" });
const guestClose = await guest.closed;
step("guest closed -> host got peer_left (disconnected)", `guest close code=${guestClose.code}`);

const again = open(code);
await again.opened;
const againWelcome = await again.next();
assert.equal(againWelcome.role, "guest");
assert.equal(againWelcome.peer_present, true);
assert.deepEqual(await host.next(), { type: "peer_joined" });
again.send({ type: "bye" });
assert.deepEqual(await host.next(), { type: "peer_left", reason: "bye" });
const byeClose = await again.closed;
assert.equal(byeClose.code, 1000);
step("rejoin as guest (peer_present=true), bye -> host got peer_left (bye), sender closed", `code=${byeClose.code} reason=${byeClose.reason}`);

// A guest that never pings holds its slot only until its accept time is
// older than 30 s; the host keeps pinging every 10 s like the app does.
const stale = open(code);
await stale.opened;
assert.equal((await stale.next()).role, "guest");
assert.deepEqual(await host.next(), { type: "peer_joined" });
assert.equal(await upgradeStatus(code), 409);
step("silent guest joined; fresh slots -> 409");

let hostPings = 0;
const pinger = setInterval(() => {
	host.send('{"type":"ping"}');
	hostPings++;
}, 10_000);
await new Promise((resolve) => setTimeout(resolve, 33_000));
clearInterval(pinger);
for (let i = 0; i < hostPings; i++) assert.deepEqual(await host.next(), { type: "pong" });
step("waited 33 s; host pinged", `${hostPings} pongs`);

const fresh = open(code);
await fresh.opened;
const freshWelcome = await fresh.next();
assert.equal(freshWelcome.role, "guest");
assert.equal(freshWelcome.peer_present, true);
const staleClose = await stale.closed;
assert.equal(staleClose.code, 4000);
assert.equal(staleClose.reason, "stale");
assert.deepEqual(await host.next(), { type: "peer_left", reason: "disconnected" });
assert.deepEqual(await host.next(), { type: "peer_joined" });
step("new guest evicted the silent one", `stale close code=${staleClose.code} reason=${staleClose.reason}; host got peer_left (disconnected), peer_joined`);

host.send({ type: "signal", data: offer });
assert.deepEqual(await fresh.next(), { type: "signal", data: offer });
step("offer relayed host -> new guest");

fresh.ws.close(1000);
await fresh.closed;

host.ws.close(1000);
await host.closed;
console.log("all checks passed");
