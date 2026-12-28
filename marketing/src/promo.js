// Builds one panel from the URL hash: #iphone-1 … #ipad-6, #watch-1-422x514.
const [plat, num, dims] = (location.hash.slice(1) || 'iphone-1').split('-');
const pad = plat === 'ipad';
const SIZES = { iphone: [1320, 2868], ipad: [2064, 2752] };
const [W, H] = plat === 'watch' ? dims.split('x').map(Number) : SIZES[plat];
document.documentElement.className = 'p-' + plat;
const stage = document.getElementById('stage');
stage.style.width = W + 'px';
stage.style.height = H + 'px';

const device = (name, css) =>
  `<div class="device${pad ? ' pad' : ''}" style="${css}"><div class="screen"><div class="ui" data-w="${pad ? 678 : 393}" data-h="${pad ? 904 : 852}">${SCREENS[name](pad)}</div></div><div class="island"></div></div>`;

// The tilted device that starts on panel 2 and peeks into panel 3.
const tilted = (panelOffset) => pad
  ? device('editor', `--dw:118rem;left:${36 + panelOffset * (W / 14)}rem;top:60rem;transform:rotate(6deg)`)
  : device('editor', `--dw:112rem;left:${20 + panelOffset * (W / 10)}rem;top:96rem;transform:rotate(8deg)`);

const laurel = (flip) => {
  let leaves = '';
  for (let i = 0; i < 8; i++) {
    const t = (112 + i * 19) * Math.PI / 180;
    const x = 62 + 40 * Math.cos(t), y = 52 - 40 * Math.sin(t);
    leaves += `<ellipse cx="${x.toFixed(1)}" cy="${y.toFixed(1)}" rx="10.5" ry="4.6" transform="rotate(${(-(112 + i * 19) + 52).toFixed(0)} ${x.toFixed(1)} ${y.toFixed(1)})"/>`;
  }
  return `<svg viewBox="8 0 50 104" fill="#1D1613"${flip ? ' style="transform:scaleX(-1)"' : ''}>${leaves}</svg>`;
};
const badge = (a, b) => `<div class="badge">${laurel(false)}<div><b>${a}</b>${b}</div>${laurel(true)}</div>`;

const heroArt = () => `<svg viewBox="0 0 640 760" style="filter:drop-shadow(0 34px 44px rgba(90,40,20,.2))">
  <g transform="rotate(-7 320 380)">
    <path d="M84 60 H420 L556 196 V652 a44 44 0 0 1 -44 44 H128 a44 44 0 0 1 -44 -44 Z" fill="#fff"/>
    <path d="M420 60 L556 196 H470 Q420 196 420 146 Z" fill="#EBD3CD"/>
    <rect x="140" y="150" width="210" height="30" rx="15" fill="#A42516"/>
    <rect x="140" y="462" width="330" height="22" rx="11" fill="#E9E1DA"/>
    <rect x="140" y="506" width="290" height="22" rx="11" fill="#E9E1DA"/>
    <rect x="140" y="550" width="180" height="22" rx="11" fill="#E9E1DA"/>
    <rect x="128" y="246" width="384" height="150" fill="#FBEFEC" stroke="#A42516" stroke-width="7"/>
    <text x="150" y="358" font-family="Onest" font-weight="800" font-size="108" letter-spacing="-5" fill="#1D1613">Edit</text>
    <rect x="384" y="270" width="8" height="102" rx="4" fill="#1D1613"/>
    <g fill="#A42516"><rect x="114" y="232" width="28" height="28"/><rect x="498" y="232" width="28" height="28"/><rect x="114" y="382" width="28" height="28"/><rect x="498" y="382" width="28" height="28"/></g>
    <path d="M150 640 c30 -52 62 -58 60 -20 c-2 30 -34 26 -8 -4 c30 -34 60 -30 62 -2 c2 22 26 -40 52 -18 c14 12 -6 30 20 22 c26 -8 40 -26 84 -22" fill="none" stroke="#A42516" stroke-width="8" stroke-linecap="round" stroke-linejoin="round"/>
  </g>
  <g transform="rotate(9 520 150)"><rect x="456" y="86" width="128" height="128" rx="34" fill="#F2B01E"/></g>
  <g transform="rotate(-10 104 600)"><rect x="40" y="536" width="128" height="128" rx="34" fill="#1D1613"/></g>
</svg>
<i class="ic" data-i="highlighter" style="position:absolute;left:74.5%;top:13.2%;width:13.5%;color:#1D1613;transform:rotate(9deg)"></i>
<i class="ic" data-i="signature" style="position:absolute;left:9.6%;top:72.4%;width:13.5%;color:#fff;transform:rotate(-10deg)"></i>`;

const CARDS = [['highlighter', 'var(--gold)', 'Annotate'], ['text-font', 'var(--brick)', 'Edit Text'],
  ['exchange-01', 'var(--blue)', 'Convert'], ['center-focus', 'var(--purple)', 'OCR Scans'],
  ['signature', 'var(--pink)', 'Fill & Sign'], ['translate', 'var(--teal)', 'Translate'],
  ['dashboard-square-01', 'var(--indigo)', 'Organize Pages'], ['arrow-shrink-02', 'var(--green)', 'Compress']];

const titleBlock = (glyph, title, sub, top) =>
  `<div class="tb" style="top:${top}rem"><div class="tile">${ic(glyph)}</div><h2>${title}</h2><p>${sub}</p></div>`;

const PANELS = {
  1: () => `<div class="hl">Every PDF<br>in one</div>
    <div class="hero"><div class="art" style="position:relative">${heroArt()}</div>
      <div class="for">For iPhone, iPad<br>and Apple Watch</div>
      <div class="badges">${badge('50+ tools', 'built in')}${badge('Real text', 'editing')}</div></div>`,
  2: () => `<div class="hl">tool<br>place</div>${tilted(0)}`,
  3: () => `${tilted(-1)}<div class="cards">${CARDS.map(([g, c, t]) => `<div class="card">${ic(g, c)}<span>${t}</span></div>`).join('')}</div>`,
  4: () => titleBlock('signature', 'Fill &amp; Sign', 'forms, contracts', pad ? 8 : 14)
    + device('sign', pad ? '--dw:112rem;left:17.7rem;top:52rem' : '--dw:100rem;left:16rem;top:84rem'),
  5: () => device('convert', pad ? '--dw:112rem;left:17.7rem;top:-40rem' : '--dw:100rem;left:16rem;top:-64rem')
    + titleBlock('exchange-01', 'Convert Files', 'to and from PDF', pad ? 116 : 176),
  6: () => titleBlock('dashboard-square-01', 'Organize Pages', 'merge, split, reorder', pad ? 8 : 14)
    + device('organize', pad ? '--dw:112rem;left:17.7rem;top:52rem' : '--dw:100rem;left:16rem;top:84rem'),
};

// Apple Watch: the bare screen at 205pt wide, scaled to the requested pixel size.
const wrow = (g, c, t, extra = '') => `<div class="rw">${ic(g, c)}${t}${extra}</div>`;
const WATCH = {
  1: () => `<div class="top"><b>Quick Tools</b><span>10:09</span></div><div class="list">
      ${wrow('center-focus', 'var(--acc)', 'Scan to PDF')}${wrow('qr-code', '#7D7AFF', 'QR / Barcode')}${wrow('clock-01', '#FF9F0A', 'Recent Files')}
      <div class="hd">Send to iPhone</div>${wrow('git-merge', '#0A84FF', 'Merge PDFs')}</div>`,
  2: () => `<div class="top"><b>Quick Tools</b><span>10:09</span></div><div class="list">
      <div class="hd">Send to iPhone</div>${wrow('git-merge', '#0A84FF', 'Merge PDFs')}${wrow('arrow-shrink-02', '#30D158', 'Compress')}</div>
      <div class="toast">Opening Merge on iPhone</div>`,
  3: () => `<div class="top"><b>Recents</b><span>10:09</span></div><div class="list">
      ${['Quarterly Review.pdf', 'Service Agreement.pdf', 'Scan 14 Mar.pdf', 'Invoice 0412.pdf'].map((f, i) =>
        `<div class="rw f">${ic('file-01', 'var(--acc)')}${f}${i === 1 ? `<small>${ic('tick-02', '#30D158')}</small>` : ''}</div>`).join('')}</div>`,
  4: () => `<div class="top"><b>QR Code</b><span>10:09</span></div><div class="qr">${QR_SVG}</div><div class="fld">example.com/menu</div>`,
};

if (plat === 'watch') {
  const s = W / 205;
  stage.innerHTML = `<div class="w" style="--acc:#C8402D;transform:scale(${s});height:${H / s}px">${WATCH[num]()}</div>`;
} else {
  stage.innerHTML = PANELS[num]();
  document.querySelectorAll('.ui').forEach((ui) => {
    const w = +ui.dataset.w;
    ui.style.width = w + 'px';
    ui.style.height = ui.dataset.h + 'px';
    ui.style.transform = `scale(${ui.parentElement.clientWidth / w})`;
    if (pad) ui.classList.add('pad');
  });
}

// Inline the Hugeicons so they take the surrounding text colour.
const cache = {};
const load = (n) => cache[n] || (cache[n] = fetch(`../../logos/hugeicons/${n}.svg`).then((r) => {
  if (!r.ok) throw new Error('missing icon ' + n);
  return r.text();
}));
window.ready = Promise.all([...document.querySelectorAll('[data-i]')].map(async (el) => {
  el.innerHTML = (await load(el.dataset.i)).replace(/ (width|height)="24"/g, '');
  if (!el.style.height && el.style.width) el.style.aspectRatio = '1';
})).then(() => document.fonts.ready);
