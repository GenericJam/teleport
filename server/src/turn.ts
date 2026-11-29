import { z } from "zod";

const IceServer = z.object({
	urls: z.union([z.string(), z.array(z.string()).min(1)]),
	username: z.string().optional(),
	credential: z.string().optional(),
});
export type IceServer = z.infer<typeof IceServer>;

const GenerateIceServersResponse = z.object({ iceServers: z.array(IceServer).min(1) });

export const STUN_FALLBACK: IceServer[] = [{ urls: ["stun:stun.cloudflare.com:3478"] }];

// Cloudflare drops a relayed allocation once its credential expires, and the
// app keeps the credentials from its welcome for the whole call, so this has
// to cover the wait for the peer plus the call. Shorter limits what a leaked
// or harvested credential is worth.
const TURN_TTL_SECONDS = 7_200;
const TURN_TIMEOUT_MS = 5_000;

/**
 * Fresh Cloudflare Realtime TURN credentials, or the STUN-only fallback when
 * they can't be generated. A call can still connect over STUN on most
 * networks, so a TURN outage must not block the room.
 */
export async function iceServers(env: Env): Promise<IceServer[]> {
	if (!env.TURN_KEY_ID || !env.TURN_KEY_API_TOKEN) {
		console.error({ msg: "[teleport] TURN secrets missing; sending STUN fallback" });
		return STUN_FALLBACK;
	}

	const url = `https://rtc.live.cloudflare.com/v1/turn/keys/${encodeURIComponent(env.TURN_KEY_ID)}/credentials/generate-ice-servers`;
	let response: Response;
	try {
		response = await fetch(url, {
			method: "POST",
			headers: {
				Authorization: `Bearer ${env.TURN_KEY_API_TOKEN}`,
				"Content-Type": "application/json",
			},
			body: JSON.stringify({ ttl: TURN_TTL_SECONDS }),
			signal: AbortSignal.timeout(TURN_TIMEOUT_MS),
		});
	} catch (error) {
		console.error({ msg: "[teleport] TURN request failed; sending STUN fallback", error: String(error) });
		return STUN_FALLBACK;
	}

	if (!response.ok) {
		await response.body?.cancel();
		console.error({ msg: "[teleport] TURN credentials rejected; sending STUN fallback", status: response.status });
		return STUN_FALLBACK;
	}

	let body: unknown;
	try {
		body = await response.json();
	} catch (error) {
		console.error({ msg: "[teleport] TURN response not JSON; sending STUN fallback", error: String(error) });
		return STUN_FALLBACK;
	}

	const parsed = GenerateIceServersResponse.safeParse(body);
	if (!parsed.success) {
		console.error({ msg: "[teleport] TURN response has no usable iceServers; sending STUN fallback" });
		return STUN_FALLBACK;
	}
	return oneUdpTurnPerHost(parsed.data.iceServers);
}

/**
 * Keeps the first UDP TURN URL for each host and drops the rest (Cloudflare
 * lists :3478 and :443). ex_ice, under the phones' WebRTC stack, gives every
 * UDP TURN server its own allocation on the same socket but hands each TURN
 * packet to the first relay candidate on that socket, so a packet from the
 * second server reaches the first server's client and crashes it
 * (ExTURN.Client FunctionClauseError) and the peer connection with it.
 */
export function oneUdpTurnPerHost(servers: IceServer[]): IceServer[] {
	const seen = new Set<string>();
	const keep = (url: string) => {
		const host = udpTurnHost(url);
		if (host === null) return true;
		if (seen.has(host)) return false;
		seen.add(host);
		return true;
	};

	return servers.flatMap((server) => {
		if (typeof server.urls === "string") return keep(server.urls) ? [server] : [];
		const urls = server.urls.filter(keep);
		return urls.length > 0 ? [{ ...server, urls }] : [];
	});
}

// Only what ex_turn allocates on: ExSTUN.URI parses `turn:host[:port]?transport=udp`
// exactly (lowercase, no other query); anything else it skips, so it must not
// take the host's place.
function udpTurnHost(url: string): string | null {
	const match = /^turn:([^:?[\]]+)(?::\d+)?\?transport=udp$/.exec(url);
	return match?.[1]?.toLowerCase() ?? null;
}
