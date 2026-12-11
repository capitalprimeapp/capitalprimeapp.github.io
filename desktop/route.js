// Decide de onde sai cada endereço. O sistema continua "morando" em https://capitalprimeapp.github.io
// (mesma origem do site), mas os arquivos vêm de dentro do programa instalado: por isso abre sem internet.
const path = require('path');
const HOST = 'capitalprimeapp.github.io';
const LIBS = [
  [/\/@supabase\/supabase-js@[^/]+\/dist\/umd\/supabase(\.min)?\.js$/, 'lib/supabase.js'],
  [/\/pdf\.js\/3\.11\.174\/pdf\.min\.js$/, 'lib/pdf.min.js'],
  [/\/pdf\.js\/3\.11\.174\/pdf\.worker\.min\.js$/, 'lib/pdf.worker.min.js'],
  [/\/xlsx\/0\.18\.5\/xlsx\.full\.min\.js$/, 'lib/xlsx.full.min.js'],
];
const CDN = /^(cdn\.jsdelivr\.net|unpkg\.com|cdnjs\.cloudflare\.com)$/;
// Retorna {file} (caminho relativo dentro de app/), {notFound:true} ou null (deixa seguir para a internet)
function route(urlStr) {
  let u; try { u = new URL(urlStr); } catch (e) { return null; }
  if (u.host === HOST) {
    let p = decodeURIComponent(u.pathname);
    if (p === '/' || p === '') p = '/index.html';
    const norm = path.posix.normalize(p).replace(/^\/+/, '');
    if (norm.startsWith('..') || norm.includes('\0')) return { notFound: true };
    return { file: norm };
  }
  if (CDN.test(u.host)) {
    for (const [re, f] of LIBS) if (re.test(u.pathname)) return { file: f };
  }
  return null;
}
module.exports = { route, HOST };
