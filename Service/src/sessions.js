// Sessions (docs/design/ACCOUNTS.md). Shared by the routes and the job.

/** How long a session proven by a Google account the service can't ask about holds without a fresh proof. */
export const SESSION_PROOF = 30 * 24 * 60 * 60 * 1000;

/** A web app session's life from sign-in; the job deletes it after. */
export const WEB_SESSION_LIFE = 30 * 24 * 60 * 60 * 1000;

/** A web sign-in handoff is redeemed within this, or never. */
export const WEB_HANDOFF_LIFE = 60 * 1000;
