import { createHash } from 'node:crypto';
import type { FastifyInstance } from 'fastify';
import type { Config } from '../config.ts';

// Web documents behind an invite link (https://wakeme.app/i/<token>). They are pages for browsers
// and Apple's link crawler, not API operations, so they are not in the OpenAPI document. Route the
// invite host's /i/* and /.well-known/apple-app-site-association to this service.

const INVITE_TOKEN = /^[A-Za-z0-9_-]{20,64}$/;

// Colours from packages/design-tokens/tokens.json.
const STYLE = `
:root { color-scheme: light dark; --bg: #f6f6fc; --fg: #24232c; --soft: #575666; --accent: #5b50ce; --on: #ffffff; }
@media (prefers-color-scheme: dark) { :root { --bg: #15151d; --fg: #f5f4fc; --soft: #c0bece; --accent: #c2baff; --on: #211b42; } }
body { margin: 0; min-height: 100vh; display: grid; place-items: center; background: var(--bg); color: var(--fg); font: 17px/1.5 system-ui, sans-serif; }
main { max-width: 26rem; padding: 2rem 1.5rem; }
h1 { font-size: 1.75rem; line-height: 1.2; margin: 0 0 .75rem; }
p { color: var(--soft); margin: 0 0 1.25rem; }
a { display: block; padding: .9rem 1.25rem; border-radius: 999px; background: var(--accent); color: var(--on); font-weight: 600; text-align: center; text-decoration: none; }
a:focus-visible { outline: 3px solid var(--fg); outline-offset: 3px; }
`;
const STYLE_HASH = createHash('sha256').update(STYLE).digest('base64');

function page(title: string, body: string): string {
  return `<!doctype html>
<html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1"><meta name="robots" content="noindex"><title>${title}</title><style>${STYLE}</style></head>
<body><main>${body}</main></body></html>
`;
}

/** Universal links for the iPhone and Mac app (one bundle ID). Null until the Apple team is configured. */
export function appleAppSiteAssociation(config: Config): Record<string, unknown> | null {
  if (!config.apns) return null;
  return {
    applinks: {
      details: [{ appIDs: [`${config.apns.teamId}.${config.apns.topic}`], components: [{ '/': '/i/*', comment: 'Invite links' }] }],
    },
  };
}

export function registerWebLinks(app: FastifyInstance, config: Config): void {
  app.get('/.well-known/apple-app-site-association', async (_req, reply) => {
    const doc = appleAppSiteAssociation(config);
    if (!doc) return reply.callNotFound();
    // Apple requires application/json and no redirect.
    return reply.type('application/json').send(doc);
  });

  // Never looks the token up: this page must not tell a stranger which invites exist.
  app.get<{ Params: { token: string } }>('/i/:token', async (req, reply) => {
    const token = req.params.token;
    const valid = INVITE_TOKEN.test(token);
    reply
      .code(valid ? 200 : 404)
      .type('text/html; charset=utf-8')
      .header('content-security-policy', `default-src 'none'; style-src 'sha256-${STYLE_HASH}'; base-uri 'none'; form-action 'none'; frame-ancestors 'none'`);
    if (!valid) return page('Wake Me invite', '<h1>This invite link is incomplete</h1><p>Ask your friend to send it again, or type their invite code in Wake Me under Friends.</p>');
    return page(
      'Wake Me invite',
      `<h1>A friend invited you to Wake Me</h1><p>Open the app to see who it is from. Nothing is accepted until you say so, and becoming friends does not let anyone ring your phone.</p><a href="wakeme://i/${token}">Open Wake Me</a>`,
    );
  });
}
