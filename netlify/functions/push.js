/* Capital Prime · notificações no celular (Web Push) · função do Netlify, sem dependências
   - confere o login do Supabase de quem pede
   - pergunta ao banco (RPC cp_push_alvos) QUEM deve receber e se o aviso já foi mandado (sem repetir)
   - calcula a comissão e envia a notificação criptografada (RFC 8291 + VAPID) */
const crypto = require('crypto');
const SB_URL = process.env.SUPABASE_URL || 'https://vabnfbiclklbbsgekuyb.supabase.co';
const SB_KEY = process.env.SUPABASE_ANON_KEY || 'sb_publishable_v33c-Zu5sxUexCvpzlP6Xw_3GENCxWU';
const VAPID_PUB = process.env.VAPID_PUBLIC_KEY || 'BAG_LmuE0SUO_bQbaocU0Kf1anqzOUzNZilqHy0g0KqoxQJJ8RxIyI_XhGYkMcQfXsqd_6p1Ln3aAFsFaW_iSmU';
const H = { 'content-type': 'application/json; charset=utf-8', 'cache-control': 'no-store' };
const out = (code, o) => ({ statusCode: code, headers: H, body: JSON.stringify(o) });
const b64u = b => Buffer.from(b).toString('base64url');
const unb64 = s => Buffer.from(String(s), 'base64url');
const uso = new Map();

const hkdf = (salt, ikm, info, len) => Buffer.from(crypto.hkdfSync('sha256', ikm, salt, info, len));

/* RFC 8291 (aes128gcm). 'fixo' só é usado nos testes. */
function cifrar(texto, p256dh, auth, fixo) {
  const ua = unb64(p256dh), authS = unb64(auth);
  const ecdh = crypto.createECDH('prime256v1');
  if (fixo && fixo.asPriv) ecdh.setPrivateKey(unb64(fixo.asPriv)); else ecdh.generateKeys();
  const asPub = ecdh.getPublicKey();
  const secret = ecdh.computeSecret(ua);
  const salt = fixo && fixo.salt ? unb64(fixo.salt) : crypto.randomBytes(16);
  const ikm = hkdf(authS, secret, Buffer.concat([Buffer.from('WebPush: info\0'), ua, asPub]), 32);
  const cek = hkdf(salt, ikm, Buffer.from('Content-Encoding: aes128gcm\0'), 16);
  const nonce = hkdf(salt, ikm, Buffer.from('Content-Encoding: nonce\0'), 12);
  const c = crypto.createCipheriv('aes-128-gcm', cek, nonce);
  const ct = Buffer.concat([c.update(Buffer.concat([Buffer.from(texto), Buffer.from([2])])), c.final(), c.getAuthTag()]);
  const rs = Buffer.alloc(4); rs.writeUInt32BE(4096);
  return { corpo: Buffer.concat([salt, rs, Buffer.from([asPub.length]), asPub, ct]), cek, nonce, ikm, secret };
}

function vapidJwt(endpoint, privD, pub, subj) {
  const u = new URL(endpoint), x = unb64(pub).subarray(1, 33), y = unb64(pub).subarray(33, 65);
  const key = crypto.createPrivateKey({ key: { kty: 'EC', crv: 'P-256', x: b64u(x), y: b64u(y), d: privD }, format: 'jwk' });
  const h = b64u(JSON.stringify({ typ: 'JWT', alg: 'ES256' })), p = b64u(JSON.stringify({ aud: u.origin, exp: Math.floor(Date.now() / 1000) + 12 * 3600, sub: subj }));
  const sig = crypto.sign('sha256', Buffer.from(h + '.' + p), { key, dsaEncoding: 'ieee-p1363' });
  return h + '.' + p + '.' + b64u(sig);
}

async function enviar(sub, payload, ambiente) {
  const priv = ambiente.priv, pub = ambiente.pub, subj = ambiente.subj;
  const { corpo } = cifrar(JSON.stringify(payload), sub.keys.p256dh, sub.keys.auth);
  const jwt = vapidJwt(sub.endpoint, priv, pub, subj);
  const r = await fetch(sub.endpoint, { method: 'POST', body: corpo, headers: { authorization: 'vapid t=' + jwt + ', k=' + pub, 'content-encoding': 'aes128gcm', 'content-type': 'application/octet-stream', ttl: '86400', urgency: 'high' } });
  return r.status;
}

const money = n => 'R$ ' + new Intl.NumberFormat('pt-BR', { minimumFractionDigits: 2, maximumFractionDigits: 2 }).format(n);
const parseMoney = s => { if (typeof s === 'number') return s; const t = String(s == null ? '' : s).replace(/[^\d,.-]/g, ''); if (!t) return NaN; return parseFloat(t.includes(',') ? t.replace(/\./g, '').replace(',', '.') : t) };
const sellers = v => String(v || '').split(/\s*(?:,|;|&|\/|\+|\be\b)\s*/i).map(x => x.trim()).filter(Boolean);
/* mesma regra do painel: percentual da venda, ou taxa do vendedor (origem x forma) dividida entre os vendedores */
function comissao(c, rates) {
  const v = parseMoney(c.preco); if (isNaN(v)) return null;
  const pv = parseMoney(c.pctVend);
  if (!isNaN(pv) && pv > 0) return Math.round(v * pv) / 100;
  const o = c.origemCliente === 'proprio' ? 'proprio' : 'empresa', f = c.forma || 'parcelado';
  const x = rates && rates[o] && rates[o][f]; if (typeof x !== 'number' || isNaN(x)) return null;
  return Math.round(v * x / Math.max(1, sellers(c.vendedor).length)) / 100;
}
function mensagem(evento, c, rates) {
  const com = comissao(c, rates), un = c.unidade ? 'Un. ' + String(c.unidade).slice(0, 12) : '';
  const titulo = evento === 'aprovada' ? 'Venda aprovada!' : 'Venda pendente!';
  const corpo = com == null ? (un || 'Confira no sistema') : 'Comissão: ' + money(com) + (un ? ' · ' + un : '');
  return { titulo, corpo };
}

const sb = (path, tk, body) => fetch(SB_URL + path, { method: body ? 'POST' : 'GET', body: body ? JSON.stringify(body) : undefined, headers: { apikey: SB_KEY, authorization: 'Bearer ' + tk, 'content-type': 'application/json' } });

exports.cifrar = cifrar; exports.vapidJwt = vapidJwt; exports.comissao = comissao; exports.mensagem = mensagem; exports.enviar = enviar;
exports.handler = async (ev) => {
  try {
    if (ev.httpMethod !== 'POST') return out(405, { erro: 'use POST' });
    const priv = process.env.VAPID_PRIVATE_KEY;
    if (!priv) return out(503, { erro: 'sem_chave', detalhe: 'Falta a variável VAPID_PRIVATE_KEY no Netlify.' });
    const tk = String(ev.headers.authorization || ev.headers.Authorization || '').replace(/^Bearer\s+/i, '');
    if (!tk) return out(401, { erro: 'sem_login' });
    const u = await fetch(SB_URL + '/auth/v1/user', { headers: { apikey: SB_KEY, authorization: 'Bearer ' + tk } });
    if (!u.ok) return out(401, { erro: 'login_invalido' });
    const uid = (await u.json()).id;
    const agora = Date.now(), lst = (uso.get(uid) || []).filter(t => agora - t < 60000);
    if (lst.length >= 20) return out(429, { erro: 'muitos_pedidos' });
    lst.push(agora); uso.set(uid, lst);
    let b = {}; try { b = JSON.parse(ev.body || '{}') } catch (e) { return out(400, { erro: 'json' }) }
    const amb = { priv, pub: VAPID_PUB, subj: process.env.VAPID_SUBJECT || 'mailto:contato@capitalprime.com.br' };

    if (b.teste) { // aviso de teste para o próprio aparelho de quem pediu
      const s = b.sub; if (!s || !s.endpoint || !s.keys || !/^https:\/\//.test(s.endpoint)) return out(400, { erro: 'assinatura' });
      const st = await enviar(s, { titulo: 'Notificações ativadas!', corpo: 'Você vai receber aqui as vendas pendentes e aprovadas.', url: './' }, amb);
      return out(st >= 200 && st < 300 ? 200 : 502, { ok: st >= 200 && st < 300, status: st });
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
  } catch (e) { return out(500, { erro: 'falha' }) }
};
