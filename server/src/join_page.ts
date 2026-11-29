/**
 * The page a call's QR code and share link point at. A phone camera opens it
 * in the browser; the button (and the automatic attempt) hand the code to the
 * app through its URL scheme.
 *
 * Styled after the app (dark, one mint accent; tokens from the design
 * handoff). Fonts are named first so phones that have them use them, with
 * system fallbacks; nothing is fetched from a font CDN.
 *
 * `code` must already be normalized: it is interpolated into HTML and JS, and
 * only the code alphabet makes that safe.
 */
export function joinPage(code: string): string {
	const appUrl = `teleport://join/${code}`;
	return `<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover">
<meta name="color-scheme" content="dark">
<meta name="theme-color" content="#0B0F14">
<title>Join call ${code} · Teleport</title>
<style>
  :root {
    --bg: #0B0F14; --surface: #151B23; --control: #273140;
    --text: #E8EDF2; --muted: #93A1B0;
    --accent: #5EEAD4; --accent-hover: #99F6E4; --on-accent: #04211C; --accent-soft: #10241F;
    --display: "Space Grotesk", ui-sans-serif, system-ui, -apple-system, "Segoe UI", sans-serif;
    --body: Inter, ui-sans-serif, system-ui, -apple-system, "Segoe UI", Roboto, sans-serif;
    --mono: "JetBrains Mono", ui-monospace, SFMono-Regular, Menlo, Consolas, monospace;
  }
  * { box-sizing: border-box; }
  body { margin: 0; min-height: 100vh; background: var(--bg); color: var(--text);
         font: 400 15px/1.5 var(--body); -webkit-font-smoothing: antialiased;
         padding: max(24px, env(safe-area-inset-top)) 24px max(24px, env(safe-area-inset-bottom)); }
  main { max-width: 420px; margin: 0 auto; display: flex; flex-direction: column; gap: 24px; }
  .brand { display: flex; align-items: center; gap: 10px;
           font: 700 20px/1 var(--display); letter-spacing: -0.01em; }
  h1 { font: 700 28px/1.1 var(--display); letter-spacing: -0.02em; margin: 24px 0 0; }
  .lede { color: var(--muted); font-size: 16px; margin: -12px 0 0; }
  .card { background: var(--surface); border: 1px solid var(--control); border-radius: 24px;
          padding: 20px; display: flex; flex-direction: column; gap: 8px; }
  .overline { color: var(--muted); font: 600 12px/1 var(--body); letter-spacing: 0.08em;
              text-transform: uppercase; }
  .code { font: 500 40px/1.1 var(--mono); letter-spacing: 0.12em; color: var(--text); }
  .open { display: flex; align-items: center; justify-content: center; height: 56px;
          border-radius: 16px; background: var(--accent); color: var(--on-accent);
          font: 600 16px/1 var(--body); text-decoration: none; }
  .open:hover, .open:focus-visible { background: var(--accent-hover); }
  .open:focus-visible { outline: 2px solid var(--accent); outline-offset: 3px; }
  .note { background: var(--accent-soft); border-radius: 16px; padding: 14px 16px;
          color: var(--muted); font-size: 14px; }
  .note strong { color: var(--text); font-weight: 600; }
  .note a { color: var(--accent); }
</style>
</head>
<body>
<main>
  <div class="brand">
    <svg width="28" height="28" viewBox="0 0 28 28" fill="none" aria-hidden="true">
      <circle cx="7" cy="14" r="4" stroke="#5EEAD4" stroke-width="2"/>
      <circle cx="21" cy="14" r="4" stroke="#5EEAD4" stroke-width="2"/>
      <path d="M11 14h6" stroke="#5EEAD4" stroke-width="2" stroke-linecap="round" stroke-dasharray="2 2"/>
    </svg>
    Teleport
  </div>
  <h1>You're invited to a call</h1>
  <p class="lede">Open it in Teleport to join.</p>
  <div class="card">
    <span class="overline">Call code</span>
    <span class="code" aria-label="Call code ${code.split("").join(" ")}">${code}</span>
  </div>
  <a class="open" href="${appUrl}">Open in Teleport</a>
  <p class="note">
    <strong>Nothing happened?</strong> Teleport isn't on this phone yet. It's in
    testing. On Android, install the
    <a href="https://github.com/GenericJam/teleport/releases/latest/download/teleport.apk">Teleport APK</a>;
    on iPhone, join the <a href="https://testflight.apple.com/join/3njhswzx">TestFlight beta</a>. Then come back
    and tap Open in Teleport, or enter the code in the app.
  </p>
</main>
<script>window.location.href = ${JSON.stringify(appUrl)};</script>
</body>
</html>
`;
}
