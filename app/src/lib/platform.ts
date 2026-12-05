// Which runtime the UI runs in: the Tauri app, or a plain browser (the web player that the
// server serves at `/`). Browser builds talk to the same-origin /api/v1 with a session cookie.
export const isTauri = typeof window !== 'undefined' && '__TAURI_INTERNALS__' in window;
