// Executed only by the external Pi extension host. Configuration and decisions
// are supplied by Go; this resource registers native callbacks and forwards IPC.
import { Socket } from 'node:net';
import { createInterface } from 'node:readline';
import { readFileSync } from 'node:fs';
import { createHash } from 'node:crypto';
const config = JSON.parse(readFileSync(process.env.CHIEF_PI_BRIDGE_CONFIG, 'utf8'));
export default function(pi) {
  const channel = new Socket({fd: 3, readable: true, writable: true});
  const lines = createInterface({input: channel});
  const pending = new Map();
  let sequence = 0;
  let closed = false;
  const write = value => channel.write(JSON.stringify(value) + '\n');
  if (config.readRoleIdentity) {
    pi.on('session_start', async (_, ctx) => {
      try {
        const model = ctx.model;
        if (!model || model.provider !== config.provider || model.id !== config.model) throw new Error();
        const auth = await ctx.modelRegistry.getApiKeyAndHeaders(model);
        if (!auth.ok) throw new Error();
        const headers = { ...model.headers, ...auth.headers };
        let account = auth.apiKey;
        if (ctx.modelRegistry.isUsingOAuth(model) && typeof auth.apiKey === 'string') {
          // Use the principal of the selected native login when the provider
          // exposes it. Opaque grants continue to identify only themselves.
          const parts = auth.apiKey.split('.');
          if (parts.length === 3) {
            let claims;
            try { claims = JSON.parse(Buffer.from(parts[1], 'base64url').toString('utf8')); } catch {}
            const workspace = claims?.['https://api.openai.com/auth'];
            const user = workspace?.chatgpt_user_id || workspace?.user_id;
            if (claims?.iss && workspace?.chatgpt_account_id && user) {
              account = [claims.iss, workspace.chatgpt_account_id, user];
              for (const [name, value] of Object.entries(headers)) {
                if (name.toLowerCase() === 'authorization' && value === 'Bearer ' + auth.apiKey) delete headers[name];
              }
            }
          }
        }
        const sorted = value => Object.entries(value || {}).sort(([a], [b]) => a < b ? -1 : a > b ? 1 : 0);
        const route = [model.provider, auth.baseUrl || model.baseUrl, account, sorted(headers), sorted(auth.env)];
        write({type: 'ready', tools: [], roleIdentity: createHash('sha256').update(JSON.stringify(route)).digest('hex')});
      } catch {
        write({type: 'ready', tools: []});
      }
    });
    pi.on('session_shutdown', async () => { lines.close(); channel.destroy(); });
    return;
  }
  const rejectAll = () => {
    closed = true;
    for (const item of pending.values()) { item.clean(); item.reject(new Error('Chief Host bridge disconnected')); }
    pending.clear();
  };
  channel.on('error', rejectAll);
  channel.on('close', rejectAll);
  lines.on('line', line => {
    let value;
    try { value = JSON.parse(line); } catch { channel.destroy(); return; }
    const item = pending.get(value.id);
    if (!item) return;
    pending.delete(value.id); item.clean();
    if (value.error !== undefined) item.reject(new Error(value.error));
    else item.resolve({content: [{type: 'text', text: JSON.stringify(value.result)}], details: {}});
  });
  for (const tool of config.tools) pi.registerTool({...tool, label: tool.name,
    execute(callId, args, signal) {
      if (closed || channel.destroyed || signal?.aborted) return Promise.reject(new Error('Chief Host call cancelled'));
      const id = String(++sequence);
      return new Promise((resolve, reject) => {
        const abort = () => {
          if (!pending.delete(id)) return;
          signal?.removeEventListener('abort', abort);
          write({type: 'cancel', id}); reject(new Error('Chief Host call cancelled'));
        };
        pending.set(id, {resolve, reject, clean: () => signal?.removeEventListener('abort', abort)});
        signal?.addEventListener('abort', abort, {once: true});
        write({type: 'call', id, callId, name: tool.name, arguments: args});
      });
    }
  });
  pi.on('session_start', async () => {
    if (config.exclusive) pi.setActiveTools(config.tools.map(tool => tool.name));
    write({type: 'ready', tools: pi.getActiveTools()});
  });
  pi.on('before_agent_start', async event => {
    if (closed) throw new Error('Chief Host bridge disconnected');
    return {systemPrompt: config.exclusive ? config.instructions : [event.systemPrompt, config.instructions].filter(Boolean).join('\n\n')};
  });
  pi.on('session_shutdown', async () => { rejectAll(); lines.close(); channel.destroy(); });
}
