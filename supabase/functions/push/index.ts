// @ts-nocheck
/* Capital Prime · notificações no celular (Web Push) · função do Supabase (Edge Function)
   - confere o login de quem pede
   - as chaves VAPID são criadas na primeira vez e guardadas no banco (tabela cp_config, que ninguém lê pelo app)
   - pergunta ao banco (RPC cp_push_alvos) QUEM deve receber e se o aviso já foi mandado
   - calcula a comissão e envia a notificação criptografada (RFC 8291 + VAPID), só com WebCrypto */
const ENV = k => (typeof Deno !== 'undefined' ? Deno.env.get(k) : process.env[k]);
const SB_URL = ENV('SUPABASE_URL') || 'https://vabnfbiclklbbsgekuyb.supabase.co';
const SB_KEY = 'sb_publishable_v33c-Zu5sxUexCvpzlP6Xw_3GENCxWU';
const CORS = { 'access-control-allow-origin': 'https://capitalprimeapp.github.io', 'vary': 'origin', 'access-control-allow-headers': 'authorization, x-client-info, apikey, content-type', 'access-control-allow-methods': 'POST, GET, OPTIONS' };
const H = { ...CORS, 'content-type': 'application/json; charset=utf-8', 'cache-control': 'no-store' };
const out = (code, o) => ({ statusCode: code, headers: H, body: JSON.stringify(o) });
const enc = new TextEncoder();
const subtle = globalThis.crypto.subtle;
const b64u = u8 => { let s = ''; for (const b of u8) s += String.fromCharCode(b); return btoa(s).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '') };
const unb64 = s => { s = String(s).replace(/-/g, '+').replace(/_/g, '/'); while (s.length % 4) s += '='; const r = atob(s), u = new Uint8Array(r.length); for (let i = 0; i < r.length; i++) u[i] = r.charCodeAt(i); return u };
const cat = (...a) => { const n = a.reduce((x, y) => x + y.length, 0), u = new Uint8Array(n); let o = 0; for (const y of a) { u.set(y, o); o += y.length } return u };
const uso = new Map();

const hkdf = async (salt, ikm, info, len) => { const k = await subtle.importKey('raw', ikm, 'HKDF', false, ['deriveBits']); return new Uint8Array(await subtle.deriveBits({ name: 'HKDF', hash: 'SHA-256', salt, info }, k, len * 8)) };

/* RFC 8291 (aes128gcm). 'fixo' só é usado nos testes. */
export async function cifrar(texto, p256dh, auth, fixo) {
  const ua = unb64(p256dh), authS = unb64(auth);
  let asPub, privKey;
  if (fixo && fixo.asPriv) {
    asPub = unb64(fixo.asPub);
    privKey = await subtle.importKey('jwk', { kty: 'EC', crv: 'P-256', x: b64u(asPub.slice(1, 33)), y: b64u(asPub.slice(33, 65)), d: fixo.asPriv }, { name: 'ECDH', namedCurve: 'P-256' }, false, ['deriveBits']);
  } else {
    const kp = await subtle.generateKey({ name: 'ECDH', namedCurve: 'P-256' }, true, ['deriveBits']);
    asPub = new Uint8Array(await subtle.exportKey('raw', kp.publicKey)); privKey = kp.privateKey;
  }
  const uaKey = await subtle.importKey('raw', ua, { name: 'ECDH', namedCurve: 'P-256' }, false, []);
  const secret = new Uint8Array(await subtle.deriveBits({ name: 'ECDH', public: uaKey }, privKey, 256));
  const salt = fixo && fixo.salt ? unb64(fixo.salt) : globalThis.crypto.getRandomValues(new Uint8Array(16));
  const ikm = await hkdf(authS, secret, cat(enc.encode('WebPush: info\0'), ua, asPub), 32);
  const cek = await hkdf(salt, ikm, enc.encode('Content-Encoding: aes128gcm\0'), 16);
  const nonce = await hkdf(salt, ikm, enc.encode('Content-Encoding: nonce\0'), 12);
  const aes = await subtle.importKey('raw', cek, 'AES-GCM', false, ['encrypt']);
  const ct = new Uint8Array(await subtle.encrypt({ name: 'AES-GCM', iv: nonce }, aes, cat(enc.encode(texto), new Uint8Array([2]))));
  const rs = new Uint8Array([0, 0, 16, 0]);
  return { corpo: cat(salt, rs, new Uint8Array([asPub.length]), asPub, ct), cek, nonce, ikm, secret };
}

export async function vapidJwt(endpoint, privD, pub, subj) {
  const u = new URL(endpoint), p = unb64(pub);
  const key = await subtle.importKey('jwk', { kty: 'EC', crv: 'P-256', x: b64u(p.slice(1, 33)), y: b64u(p.slice(33, 65)), d: privD }, { name: 'ECDSA', namedCurve: 'P-256' }, false, ['sign']);
  const h = b64u(enc.encode(JSON.stringify({ typ: 'JWT', alg: 'ES256' }))), c = b64u(enc.encode(JSON.stringify({ aud: u.origin, exp: Math.floor(Date.now() / 1000) + 12 * 3600, sub: subj })));
  const sig = new Uint8Array(await subtle.sign({ name: 'ECDSA', hash: 'SHA-256' }, key, enc.encode(h + '.' + c)));
  return h + '.' + c + '.' + b64u(sig);
}

/* só serviços de push conhecidos: ninguém faz o servidor chamar um endereço qualquer */
let PUSH_OK = /^https:\/\/(fcm\.googleapis\.com|[a-z0-9.-]+\.push\.apple\.com|updates\.push\.services\.mozilla\.com|[a-z0-9.-]+\.notify\.windows\.com|[a-z0-9.-]+\.push\.services\.mozilla\.com)\//i;
export const _soTeste = re => { PUSH_OK = re }; // usado apenas nos testes
export async function enviar(sub, payload, amb) {
  if (!sub || !PUSH_OK.test(String(sub.endpoint || ''))) return 400;
  const { corpo } = await cifrar(JSON.stringify(payload), sub.keys.p256dh, sub.keys.auth);
  const jwt = await vapidJwt(sub.endpoint, amb.priv, amb.pub, amb.subj);
  const r = await fetch(sub.endpoint, { method: 'POST', body: corpo, headers: { authorization: 'vapid t=' + jwt + ', k=' + amb.pub, 'content-encoding': 'aes128gcm', 'content-type': 'application/octet-stream', ttl: '86400', urgency: 'high' } });
  return r.status;
}

const money = n => 'R$ ' + new Intl.NumberFormat('pt-BR', { minimumFractionDigits: 2, maximumFractionDigits: 2 }).format(n);
const parseMoney = s => { if (typeof s === 'number') return s; const t = String(s == null ? '' : s).replace(/[^\d,.-]/g, ''); if (!t) return NaN; return parseFloat(t.includes(',') ? t.replace(/\./g, '').replace(',', '.') : t) };
const sellers = v => String(v || '').split(/\s*(?:,|;|&|\/|\+|\be\b)\s*/i).map(x => x.trim()).filter(Boolean);
/* mesma regra do painel: percentual da venda, ou taxa do vendedor (origem x forma) dividida entre os vendedores */
export function comissao(c, rates) {
  const v = parseMoney(c.preco); if (isNaN(v)) return null;
  const pv = parseMoney(c.pctVend);
  if (!isNaN(pv) && pv > 0) return Math.round(v * pv) / 100;
  const o = c.origemCliente === 'proprio' ? 'proprio' : 'empresa', f = c.forma || 'parcelado';
  const x = rates && rates[o] && rates[o][f]; if (typeof x !== 'number' || isNaN(x)) return null;
  return Math.round(v * x / Math.max(1, sellers(c.vendedor).length)) / 100;
}
export function mensagem(evento, c, rates) {
  const com = comissao(c, rates), un = c.unidade ? 'Un. ' + String(c.unidade).slice(0, 12) : '';
  const titulo = evento === 'aprovada' ? 'Venda aprovada!' : 'Venda pendente!';
  const corpo = com == null ? (un || 'Confira no sistema') : 'Comissão: ' + money(com) + (un ? ' · ' + un : '');
  return { titulo, corpo };
}

/* propostas: título e texto do aviso conforme o passo */
export function condTexto(c) {
  c = c || {}; const m = n => money(+n || 0).replace(',00', '');
  if (c.f === 'avista') return 'À vista ' + m(c.total);
  return m(c.total) + ': ' + (c.f === 'entrada_parcelada' && +c.eN > 1 ? 'entrada ' + c.eN + 'x de ' + m(c.entV) : 'entrada ' + m(c.ent)) + ' + ' + c.n + 'x de ' + m(c.parc);
}
export function msgProposta(a) {
  const un = ' · Un. ' + String(a.un || '?').slice(0, 24), q = String(a.nome || 'Equipe').slice(0, 40), cli = String(a.cli || '').slice(0, 40), rec = a.msg ? ' · "' + String(a.msg).slice(0, 90) + '"' : '';
  const T = { enviou: 'Nova proposta', nova: 'Proposta alterada', contra: 'Contraproposta', autorizou: 'Proposta autorizada', recusou: 'Proposta recusada', aceitou: 'Contraproposta aceita' };
  return { titulo: (T[a.acao] || 'Proposta') + un, corpo: cli + ' · ' + condTexto(a.cond) + ' · por ' + q + rec };
}

const sb = (path, tk, body) => fetch(SB_URL + path, { method: body ? 'POST' : 'GET', body: body ? JSON.stringify(body) : undefined, headers: { apikey: SB_KEY, authorization: 'Bearer ' + tk, 'content-type': 'application/json' } });
const svc = (path, o) => { const k = ENV('SUPABASE_SERVICE_ROLE_KEY'); return fetch(SB_URL + path, { ...(o || {}), headers: { apikey: k, authorization: 'Bearer ' + k, 'content-type': 'application/json', ...((o && o.headers) || {}) } }) };

/* chaves VAPID: criadas na primeira vez, guardadas em cp_config (só a função, com a chave de serviço, lê) */
let VCACHE = null;
export async function chaves() {
  if (VCACHE) return VCACHE;
  const le = async () => { const r = await svc('/rest/v1/cp_config?select=k,v&k=in.(vapid_private,vapid_public)'); if (!r.ok) throw new Error('config ' + r.status); const rows = await r.json(), m = {}; for (const x of rows) m[x.k] = x.v; return m };
  let m = await le();
  if (!m.vapid_private || !m.vapid_public) {
    const kp = await subtle.generateKey({ name: 'ECDSA', namedCurve: 'P-256' }, true, ['sign']);
    const j = await subtle.exportKey('jwk', kp.privateKey), pub = cat(new Uint8Array([4]), unb64(j.x), unb64(j.y));
    await svc('/rest/v1/cp_config', { method: 'POST', headers: { prefer: 'resolution=ignore-duplicates,return=minimal' }, body: JSON.stringify([{ k: 'vapid_private', v: j.d }, { k: 'vapid_public', v: b64u(pub) }]) });
    m = await le();
  }
  VCACHE = { priv: m.vapid_private, pub: m.vapid_public, subj: 'mailto:contato@capitalprime.com.br' };
  return VCACHE;
}

export async function handler(ev) {
  try {
    if (ev.httpMethod === 'OPTIONS') return { statusCode: 204, headers: CORS, body: '' };
    const tk = String(ev.headers.authorization || ev.headers.Authorization || '').replace(/^Bearer\s+/i, '');
    if (!tk) return out(401, { erro: 'sem_login' });
    const u = await fetch(SB_URL + '/auth/v1/user', { headers: { apikey: SB_KEY, authorization: 'Bearer ' + tk } });
    if (!u.ok) return out(401, { erro: 'login_invalido' });
    const uid = (await u.json()).id;
    if (ev.httpMethod === 'GET') { const k = await chaves(); return out(200, { pub: k.pub }) }
    if (ev.httpMethod !== 'POST') return out(405, { erro: 'use POST' });
    const agora = Date.now(), lst = (uso.get(uid) || []).filter(t => agora - t < 60000);
    if (lst.length >= 20) return out(429, { erro: 'muitos_pedidos' });
    lst.push(agora); uso.set(uid, lst);
    let b = {}; try { b = JSON.parse(ev.body || '{}') } catch (e) { return out(400, { erro: 'json' }) }
    const amb = await chaves();

    if (b.teste) { // aviso de teste para o próprio aparelho de quem pediu
      const s = b.sub; if (!s || !s.endpoint || !s.keys || !/^https:\/\//.test(s.endpoint)) return out(400, { erro: 'assinatura' });
      const st = await enviar(s, { titulo: 'Notificações ativadas!', corpo: 'Você vai receber aqui as vendas pendentes e aprovadas.', url: './' }, amb);
      return out(st >= 200 && st < 300 ? 200 : 502, { ok: st >= 200 && st < 300, status: st });
    }
    if (b.ping) { // advisor chama a atenção de uma pessoa: aviso de teste a todos os aparelhos dela
      const rp = await sb('/rest/v1/rpc/cp_push_ping', tk, { p_uid: String(b.ping).slice(0, 64) });
      if (!rp.ok) return out(502, { erro: 'banco', status: rp.status });
      const ap = await rp.json();
      if (!ap || ap.erro) return out(403, { erro: (ap && ap.erro) || 'vazio' });
      let ok2 = 0; const mortos2 = [];
      await Promise.all((ap.subs || []).map(async s => {
        try { const st = await enviar(s.sub, { titulo: 'Capital Prime', corpo: 'Teste de aviso: seu celular está recebendo as notificações.', url: './', tag: 'ping-' + Date.now() }, amb); if (st >= 200 && st < 300) ok2++; else if (st === 404 || st === 410) mortos2.push(s.id) } catch (e) { }
      }));
      if (mortos2.length) await sb('/rest/v1/rpc/cp_push_drop', tk, { p_ids: mortos2 }).catch(() => { });
      return out(200, { enviados: ok2, aparelhos: (ap.subs || []).length });
    }
    if (b.chat) { // mensagem nova nas Conversas: avisa os aparelhos de quem recebe
      const rc = await sb('/rest/v1/rpc/cp_push_chat', tk, { p_para: String(b.chat.para || '').slice(0, 64), p_msg: String(b.chat.msg || '').slice(0, 120) });
      if (!rc.ok) return out(502, { erro: 'banco', status: rc.status });
      const ac = await rc.json();
      if (!ac || ac.erro) return out(200, { enviados: 0, motivo: (ac && ac.erro) || 'vazio' });
      let ok3 = 0; const mortos3 = [];
      await Promise.all((ac.subs || []).map(async s => {
        try { const st = await enviar(s.sub, { titulo: ac.nome, corpo: ac.txt || 'Nova mensagem', url: './?chat=' + uid, tag: 'chat-' + uid }, amb); if (st >= 200 && st < 300) ok3++; else if (st === 404 || st === 410) mortos3.push(s.id) } catch (e) { }
      }));
      if (mortos3.length) await sb('/rest/v1/rpc/cp_push_drop', tk, { p_ids: mortos3 }).catch(() => { });
      return out(200, { enviados: ok3, aparelhos: (ac.subs || []).length });
    }
    if (b.prop || b.aguardando) { // proposta (nova, contraproposta, resposta) ou contrato enviado para autorização
      const id = String(b.prop || b.aguardando).slice(0, 64);
      const rp = await sb(b.prop ? '/rest/v1/rpc/cp_push_prop' : '/rest/v1/rpc/cp_push_aguardando', tk, { p_id: id });
      if (!rp.ok) return out(502, { erro: 'banco', status: rp.status });
      const ap = await rp.json();
      if (!ap || ap.erro) return out(200, { enviados: 0, motivo: (ap && ap.erro) || 'vazio' });
      const mp = b.prop ? msgProposta(ap) : { titulo: 'Contrato para autorizar · Un. ' + (ap.un || '?'), corpo: (ap.cli || 'Cliente') + ' · enviado por ' + ap.nome };
      let ok4 = 0; const mortos4 = [];
      await Promise.all((ap.subs || []).map(async s => {
        try { const st = await enviar(s.sub, { ...mp, url: b.prop ? './?prop=' + id : './?contrato=' + encodeURIComponent(id), tag: 'prop-' + id }, amb); if (st >= 200 && st < 300) ok4++; else if (st === 404 || st === 410) mortos4.push(s.id) } catch (e) { }
      }));
      if (mortos4.length) await sb('/rest/v1/rpc/cp_push_drop', tk, { p_ids: mortos4 }).catch(() => { });
      return out(200, { enviados: ok4, aparelhos: (ap.subs || []).length });
    }
    const evento = b.evento === 'aprovada' ? 'aprovada' : b.evento === 'pendente' ? 'pendente' : null;
    if (!evento || !b.id) return out(400, { erro: 'parametros' });
    const r = await sb('/rest/v1/rpc/cp_push_alvos', tk, { p_id: String(b.id), p_evento: evento });
    if (!r.ok) return out(502, { erro: 'banco', status: r.status });
    const a = await r.json();
    if (!a || a.erro) return out(200, { enviados: 0, motivo: (a && a.erro) || 'vazio' });
    const msg = mensagem(evento, a.contrato || {}, a.rates || {});
    const payload = { titulo: msg.titulo, corpo: msg.corpo, url: './', tag: 'venda-' + b.id + '-' + evento };
    let ok = 0; const mortos = [];
    await Promise.all((a.subs || []).map(async s => {
      try { const st = await enviar(s.sub, payload, amb); if (st >= 200 && st < 300) ok++; else if (st === 404 || st === 410) mortos.push(s.id) } catch (e) { }
    }));
    if (mortos.length) await sb('/rest/v1/rpc/cp_push_drop', tk, { p_ids: mortos }).catch(() => { });
    return out(200, { enviados: ok, alvos: (a.subs || []).length });
  } catch (e) { return out(500, { erro: 'falha', d: String(e && e.message || e).slice(0, 80) }) }
}

if (typeof Deno !== 'undefined' && Deno.serve) {
  Deno.serve(async req => {
    const h = {}; req.headers.forEach((v, k) => { h[k] = v });
    const r = await handler({ httpMethod: req.method, headers: h, body: req.method === 'POST' ? await req.text() : '' });
    return new Response(r.statusCode === 204 ? null : r.body, { status: r.statusCode, headers: r.headers });
  });
}
