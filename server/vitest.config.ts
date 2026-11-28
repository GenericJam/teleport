import { cloudflareTest } from "@cloudflare/vitest-plugin";
import { defineConfig } from "vitest/config";

export default defineConfig({
	plugins: [
		cloudflareTest({
			wrangler: { configPath: "./wrangler.jsonc" },
			miniflare: {
				// Placeholders so tests never see the real TURN key from .dev.vars;
				// every test mocks the TURN endpoint.
				bindings: { TURN_KEY_ID: "test-key-id", TURN_KEY_API_TOKEN: "test-token" },
			},
		}),
	],
});
