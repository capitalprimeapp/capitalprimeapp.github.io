// Monta a pasta app/ com a versão MAIS NOVA do sistema (a mesma publicada no site) + bibliotecas, e acerta a versão do programa.
const fs = require('fs'), path = require('path');
const root = path.join(__dirname, '..'), repo = path.join(root, '..'), app = path.join(root, 'app');
fs.rmSync(app, { recursive: true, force: true }); fs.mkdirSync(path.join(app, 'lib'), { recursive: true });
for (const f of ['index.html', 'sw.js', 'manifest.webmanifest', 'icon-192.png', 'icon-512.png', 'og.png']) if (fs.existsSync(path.join(repo, f))) fs.copyFileSync(path.join(repo, f), path.join(app, f));
if (fs.existsSync(path.join(repo, 'img'))) fs.cpSync(path.join(repo, 'img'), path.join(app, 'img'), { recursive: true });
const nm = path.join(root, 'node_modules');
const libs = [['@supabase/supabase-js/dist/umd/supabase.js', 'supabase.js'], ['pdfjs-dist/build/pdf.min.js', 'pdf.min.js'], ['pdfjs-dist/build/pdf.worker.min.js', 'pdf.worker.min.js'], ['xlsx/dist/xlsx.full.min.js', 'xlsx.full.min.js']];
for (const [src, dst] of libs) { const s = path.join(nm, src); if (!fs.existsSync(s)) throw new Error('Falta biblioteca: ' + src + ' (rode npm install em desktop/)'); fs.copyFileSync(s, path.join(app, 'lib', dst)); }
const html = fs.readFileSync(path.join(app, 'index.html'), 'utf8');
const m = html.match(/APP_VER\s*=\s*'(\d+\.\d+\.\d+)/); if (!m) throw new Error('Não achei APP_VER no index.html');
const pj = path.join(root, 'package.json'), p = JSON.parse(fs.readFileSync(pj, 'utf8')); p.version = m[1]; fs.writeFileSync(pj, JSON.stringify(p, null, 2) + '\n');
console.log('Versão do sistema:', m[1], '| arquivos em app/:', fs.readdirSync(app).join(', '));
