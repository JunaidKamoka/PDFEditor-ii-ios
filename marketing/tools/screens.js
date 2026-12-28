// In-device app screens, drawn in logical points. `pad` switches the wider iPad arrangement.
const ic = (name, color) => `<i class="ic" data-i="${name}"${color ? ` style="color:${color}"` : ''}></i>`;

const statusBar = () => `<div class="sb"><span>9:41</span><span class="r"><i class="sig"></i><i class="wifi"></i><i class="bat"></i></span></div>`;

const tabBar = (on) => `<div class="tab">${[['home-01', 'Home'], ['folder-01', 'Files'], ['dashboard-square-01', 'Tools']]
  .map(([g, t]) => `<div class="${t === on ? 'on' : ''}">${ic(g)}${t}</div>`).join('')}</div>`;

const SCREENS = {
  // Editor in Markup mode
  editor: () => `<div class="app">${statusBar()}
    <div class="nav"><span class="nb">${ic('arrow-left-02')}</span><div class="nt">Quarterly Review<small>Page 3 of 12</small></div>
      <span class="nb">${ic('undo-02')}</span><span class="nb">${ic('more-horizontal')}</span></div>
    <div class="seg"><b>${ic('view')}Read</b><b class="on">${ic('highlighter')}Markup</b><b>${ic('text-font')}Edit</b></div>
    <div class="chips"><span class="on">Markup</span><span>Draw</span><span>Shapes</span><span>Insert</span><span>Redact</span></div>
    <div class="canvas"><div class="sheet">
      <div class="kick">Q3 REVIEW · DRAFT 2</div>
      <div class="big"><mark>Review.</mark></div>
      <div class="big"><span class="sel">Rewrite.<i class="a"></i><i class="b"></i><i class="c"></i><i class="d"></i><i class="caret"></i></span></div>
      <div class="big"><u>Sign.</u><span class="hand">checked<br>the totals ✓</span></div>
      <p class="para">Revenue grew <mark>18% quarter over quarter</mark>, led by renewals on the studio plan. Churn held under two percent and support load dropped <s>slightly</s> by a third after the new onboarding shipped.</p>
      <p class="para">Next quarter the team moves the annual plan to the front of the pricing page and retires the legacy tier.</p>
      <p class="para">Open questions for Thursday: hiring plan for the platform group, and whether the partner programme launches before or after the summer release.</p>
    </div></div>
    <div class="tools"><span class="t on">${ic('highlighter')}</span><span class="t">${ic('text-underline')}</span><span class="t">${ic('brush')}</span>
      <span class="t">${ic('comment-01')}</span><span class="t">${ic('eraser')}</span>
      <span class="dot on" style="background:#FFD84A"></span><span class="dot" style="background:var(--brick)"></span></div>
  </div>`,

  // Fill & Sign on a form
  sign: () => `<div class="app">${statusBar()}
    <div class="nav"><span class="nb">${ic('arrow-left-02')}</span><div class="nt">Fill &amp; Sign</div><span class="act">Done</span></div>
    <div class="chips"><span>Text</span><span class="on">Signature</span><span>Date</span><span>Check</span><span>Stamp</span></div>
    <div class="canvas"><div class="sheet doc">
      <h3>Service Agreement</h3><div class="rule"></div>
      <div class="row"><label>Date</label><div>14 March 2026</div></div>
      <div class="row"><label>Client</label><div>Amelia Hart</div></div>
      <div class="row"><label>Company</label><div class="live">Harbor &amp; Pine Studio</div></div>
      <div class="row"><label>Address</label><div>22 Mill Lane, Bristol BS1 4QA</div></div>
      <p class="txt">The studio agrees to deliver the work described in Schedule A by the dates set out there. Fees are due within thirty days of each invoice. Either party may end this agreement with fourteen days' written notice.</p>
      <div class="sign"><div class="box"><i style="left:-5px;top:-5px"></i><i style="right:-5px;top:-5px"></i><i style="left:-5px;bottom:-5px"></i><i style="right:-5px;bottom:-5px"></i></div>
        <div class="ink">Amelia Hart</div><div class="ln"></div></div>
      <div class="cap">Client signature</div>
    </div></div>
    <div class="tools"><span class="t">${ic('text-font')}</span><span class="t on">${ic('signature')}</span><span class="t">${ic('calendar-03')}</span>
      <span class="t">${ic('checkmark-square-02')}</span><span class="t">${ic('stamp')}</span></div>
  </div>`,

  // Tools tab, Convert category
  convert: (pad) => {
    const card = ([g, c, t, s]) => `<div class="tc"><div class="it" style="background:color-mix(in srgb, ${c} 13%, #fff);color:${c}">${ic(g)}</div><b>${t}</b><small>${s}</small></div>`;
    const from = [['file-01', 'var(--blue)', 'PDF → Word', 'Editable document'], ['table', 'var(--green)', 'PDF → Excel', 'Tables to a sheet'],
      ['image-02', 'var(--teal)', 'PDF → Images', 'One image per page'], ['text', '#6B717C', 'PDF → Text', 'Plain text out']]
      .concat(pad ? [['global', 'var(--orange)', 'PDF → HTML', 'A web page'], ['file-01', 'var(--indigo)', 'PDF → ODT', 'OpenDocument text'],
        ['image-02', 'var(--pink)', 'PDF → CBZ', 'Comic archive'], ['printer', 'var(--brick)', 'PDF → PostScript', 'Print-ready file']] : []);
    const to = [['camera-01', 'var(--brick)', 'Scan to PDF', 'From the camera'], ['image-02', 'var(--pink)', 'Images → PDF', 'Photos into pages'],
      ['layers-01', 'var(--orange)', 'PowerPoint → PDF', 'Slides to a file'], ['text', 'var(--indigo)', 'Text → PDF', 'Type it, save it']];
    return `<div class="app">${statusBar()}
      <div class="lt">Tools</div>
      <div class="search">${ic('search-01')}Search 50+ tools</div>
      <div class="chips"><span>Organize</span><span>Edit</span><span class="on">Convert</span><span>Read</span><span>Create</span><span>Secure</span><span>Optimize</span></div>
      <div class="scroll"><div class="sec">Convert from PDF</div><div class="grid">${from.map(card).join('')}</div>
        <div class="sec">Convert to PDF</div><div class="grid">${to.map(card).join('')}</div></div>
      ${tabBar('Tools')}</div>`;
  },

  // Organize Pages
  organize: (pad) => {
    const hues = ['#E9B44C', '#4E8FD9', '#C9553D', '#58A67A', '#8B6FD1'];
    const body = (i) => {
      switch (i % 5) {
        case 0: return `<i class="h"></i><i></i><i></i><i class="s"></i><i></i><i class="x"></i><i></i><i class="s"></i>`;
        case 1: return `<div class="im" style="background:linear-gradient(135deg, ${hues[i % 5]}, ${hues[(i + 2) % 5]})"></div><i></i><i class="s"></i><i></i><i class="x"></i>`;
        case 2: return `<i class="h"></i><div class="cols"><div><i></i><i></i><i class="s"></i><i></i><i class="x"></i></div><div><i></i><i class="s"></i><i></i><i></i><i class="s"></i></div></div>`;
        case 3: return `<i class="h"></i><div class="bars"><b style="height:45%"></b><b style="height:70%;opacity:.75"></b><b style="height:55%;opacity:.55"></b><b style="height:100%"></b><b style="height:80%;opacity:.7"></b></div><i></i><i class="s"></i>`;
        default: return `<i></i><i class="s"></i><div class="im" style="background:linear-gradient(160deg, ${hues[3]}, ${hues[1]})"></div><i></i><i class="x"></i>`;
      }
    };
    const n = pad ? 16 : 12, picked = [1, 4];
    const pages = Array.from({ length: n }, (_, i) =>
      `<div class="pg${picked.includes(i) ? ' on' : ''}"><div class="th">${body(i)}</div>${picked.includes(i) ? `<span class="ck">${ic('tick-02')}</span>` : ''}${i + 1}</div>`).join('');
    return `<div class="app">${statusBar()}
      <div class="nav"><span class="plain">Cancel</span><div class="nt">Organize Pages</div><span class="act">Save</span></div>
      <div class="info">${n} pages · 2 selected · drag to reorder</div>
      <div class="acts"><span>${ic('rotate-clockwise')}Rotate</span><span>${ic('delete-02')}Delete</span><span>${ic('file-download')}Extract</span><span>${ic('file-add')}Insert</span></div>
      <div class="scroll" style="padding-top:8px"><div class="pages">${pages}</div></div></div>`;
  },
};
