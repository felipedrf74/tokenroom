{
  const ice = '#eaf6ff', cyan = '#64edff', lilac = '#baa4ff', amber = '#ffd292', muted = '#a4b8ce'
  const repeat = (n, fn) => Array.from({length:n}, (_, i) => fn(i)).join('')
  const svg = (w,h,content,label='') => `<svg width="${w}" height="${h}" viewBox="0 0 ${w} ${h}" ${label ? `role="img" aria-label="${label}"` : 'aria-hidden="true"'} fill="none" xmlns="http://www.w3.org/2000/svg">${content}</svg>`
  const line = (x,y,X,Y,color,width=1,attrs='') => `<path d="M${x} ${y}L${X} ${Y}" stroke="${color}" stroke-width="${width}" ${attrs}/>`
  const dot = (x,y,r,color,attrs='') => `<circle cx="${x}" cy="${y}" r="${r}" fill="${color}" ${attrs}/>`
  const label = (x,y,text,color=muted,size=11,anchor='start') => `<text x="${x}" y="${y}" fill="${color}" font-size="${size}" text-anchor="${anchor}" font-family="ui-monospace,Menlo,monospace">${text}</text>`
  const light = (x,y,r,c) => dot(x,y,r*3,c,'opacity=".09"')+dot(x,y,r*1.7,c,'opacity=".17"')+dot(x,y,r,c)+dot(x,y,r*.44,'white')
  const star = (x,y,r,c) => `<path d="M${x-r} ${y}q${r} 0 ${r} ${-r*1.5}q0 ${r*1.5} ${r} ${r*1.5}q${-r} 0 ${-r} ${r*1.5}q0 ${-r*1.5} ${-r} ${-r*1.5}" fill="${c}"/>`
  function field(w,h,n) {
    let seed=4769
    const rand = () => (seed=seed*16807%2147483647)/2147483647
    return repeat(n,i=>{
      const x=Math.floor(rand()*w),y=Math.floor(rand()*h)
      return i%43 ? dot(x,y,(.27+rand()**3*.95).toFixed(2),ice,`opacity="${(.2+rand()*.65).toFixed(2)}"`) : star(x,y,2+rand()*2.5,ice)
    })
  }
  const glyphs={
    usage:'M3 16a10 10 0 1 1 18 0M12 13l5-6M5 19h14M5 11h1M12 5v1M18 11h1',
    news:'M5 19V4h16v14q0 2-2 2H5q-3 0-3-3V8h3M9 8h8M9 12h3v4H9zM15 12h2m-2 4h2',
    models:'M12 2 2 7l10 5 10-5zM2 12l10 5 10-5M2 17l10 5 10-5',
    skills:'M10 3q0 8 8 9-8 1-8 9-1-8-8-9 7-1 8-9ZM19 2v6m-3-3h6m-3 11v5m-2.5-2.5h5',
    plans:'M3 7l14-4v4M3 7h17q1 0 1 1v11q0 1-1 1H4q-1 0-1-1V7ZM21 11h-6v5h6M17 13.5h.3',
    settings:'M3 6h4m4 0h10M3 12h11m4 0h3M3 18h6m4 0h8M7 4h4v4H7zM14 10h4v4h-4zM9 16h4v4H9z',
    refresh:'M20 5v6h-6M20 11a8 8 0 1 0-1.6 6.2',
    phone:'M8 2h8q2 0 2 2v16q0 2-2 2H8q-2 0-2-2V4q0-2 2-2ZM10 19h4',
    glance:'M8 6V2h8v4M8 18v4h8v-4M9 6h6q4 0 4 4v4q0 4-4 4H9q-4 0-4-4v-4q0-4 4-4ZM12 9v3l2 1',
    cloud:'M7 18a5 5 0 0 1-.7-10 6 6 0 0 1 11.6 1A4.5 4.5 0 0 1 18 18Z',
    mac:'M2 4h20v13H2zM12 17v3M7 20h10',
    arrow:'M4 12h16m-6-6 6 6-6 6',
    lock:'M7 10V7a5 5 0 0 1 10 0v3M5 10h14v11H5zM12 14v3',
    check:'M5 12l5 5 9-10', back:'M15 5l-7 7 7 7',
    wifi:'M2 8q10-8 20 0M5 12q7-6 14 0M8 16q4-4 8 0M11 19h2',
    search:'M17 10a7 7 0 1 1-14 0 7 7 0 0 1 14 0M15 15l6 6',
    image:'M3 4h18v16H3zM3 17l6-6 4 4 3-3 5 5M16 8h.2'
  }
  const glyph=(key,s=18)=>svg(s,s,`<g transform="scale(${s/24})"><path d="${glyphs[key]}" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round"/></g>`)
  const logo=(s=26)=>svg(s,s,`<g transform="scale(${s/30})"><circle cx="15" cy="15" r="10.5" stroke="${cyan}" stroke-width="2.4" stroke-dasharray="48 6 9 3" transform="rotate(-37 15 15)"/><ellipse cx="15" cy="15" rx="15" ry="4.3" transform="rotate(-36 15 15)" stroke="${lilac}" stroke-width="1.7"/>${dot(15,15,2.4,ice)}</g>`)
  const names={usage:'Uso',news:'Notícias',models:'Modelos',skills:'Skills',plans:'Planos',settings:'Ajustes',phone:'iPhone',glance:'Watch'}
  const pages=Object.keys(names).slice(0,6)
  const btn=(id,body,pin=false,cls='')=>`<button type="button" class="ob-btn ${cls}" ${id==='refresh'?'data-action="refresh"':`data-screen="${id}"`} aria-label="${id==='refresh'?'Atualizar leituras':names[id]}" ${pin?'data-pin="3"':''}>${body}</button>`
  const go=(id,txt,pin=true)=>btn(id,txt+glyph('arrow',16),pin,'ob-go')
  const brand=(key)=>`<span class="ob-brand">${typeof icon==='function'?icon(key):key[0]}</span>`
  function sky(id) {
    const horizon = repeat(35,i=>`<ellipse cx="116" cy="398" rx="${222+i*3.3}" ry="${42+i*1.16}" stroke="${i%6?cyan:ice}" stroke-width="${i%6?.45:1}" opacity="${i%6?.12:.29}"/>`)
    return `<div class="ob-sky">${svg(880,620,`
      <defs>
        <radialGradient id="${id}-a" cx=".62" cy=".06" r=".92">
          <stop stop-color="#b6ffff"/><stop offset=".055" stop-color="#56dcfa"/><stop offset=".18" stop-color="#2481be"/><stop offset=".41" stop-color="#223e82"/><stop offset=".65" stop-color="#171e4f"/><stop offset="1" stop-color="#090e24"/>
        </radialGradient>
        <radialGradient id="${id}-b" cx=".35" cy=".98" r=".91">
          <stop stop-color="#252663"/><stop offset=".42" stop-color="#0b1434"/><stop offset=".81" stop-color="#0d193a" stop-opacity=".83"/><stop offset="1" stop-color="#191a44" stop-opacity=".04"/>
        </radialGradient>
        <clipPath id="${id}-clip">${dot(116,398,177,ice)}</clipPath>
      </defs>
      ${field(880,620,590)}
      <g transform="rotate(-22 116 398)">
        ${horizon}
        ${repeat(15,i=>dot(116,398,179+i*i*.45,'none',`stroke="${i>6?lilac:cyan}" stroke-width="${1+i}" opacity="${(.13/(1+i*.36)).toFixed(3)}"`))}
        ${dot(116,398,177,`url(#${id}-a)`,'stroke="#86ceff"')}
        <g clip-path="url(#${id}-clip)">
          ${repeat(93,i=>`<path d="M-70 ${205+i*3}q190 ${76+Math.sin(i*.65)*11} 410 0" stroke="#92e2ff" opacity="${i%3?.06:.11}" stroke-width="${i%3?.55:1.6}"/>`)}
          ${dot(116,398,177,`url(#${id}-b)`)}
        </g>
        ${repeat(35,i=>`<path d="M${116-222-i*3.3} 398a${222+i*3.3} ${42+i*1.16} 0 0 0 ${444+i*6.6} 0" stroke="${i%5?lilac:ice}" stroke-width="${i%5?.6:1.3}" opacity="${i%5?.26:.48}"/>`)}
        ${star(162,226,11,ice)}${dot(251,170,11,`url(#${id}-a)`)}
      </g>`)}</div>`
  }
  function meter(value,color,w=90) {
    const n=Math.floor(w/4)
    return svg(w,14,`<path d="M0 7h${w}" stroke="#34445a" stroke-width="8"/><path d="M0 7h${w*value/100}" stroke="${color}" stroke-width="8"/>${repeat(n,i=>line((i+1)*w/n,2,(i+1)*w/n,12,'#111c31',1.45))}`)
  }
  function dial(stale,w) {
    const pt=(p,r)=>[90+Math.sin((p*2.7-135)*Math.PI/180)*r,90-Math.cos((p*2.7-135)*Math.PI/180)*r].map(x=>+x.toFixed(2))
    const ring=(r,v,c)=>{
      const arc=p=>`M${pt(0,r)}A${r} ${r} 0 ${p>66.66?1:0} 1 ${pt(p,r)}`
      return `<path d="${arc(100)}" stroke="#273852" stroke-width="7"/><path d="${arc(v)}" stroke="${c}" stroke-width="6.5" ${stale?'stroke-dasharray="3 2"':''}/>${light(...pt(v,r),3.7,c)}`
    }
    const a=stale?muted:cyan,b=stale?muted:lilac
    return svg(w,Math.round(w*.9),`<g transform="scale(${w/180})">
      ${repeat(101,i=>line(...pt(i,84),...pt(i,i%10?i%5?81:78:75),i%10?'#54718b':ice,i%10?.8:1.45))}
      ${ring(68,78,a)}${ring(56,92,b)}
      <text x="90" y="95" text-anchor="middle" fill="${ice}" font-size="35" font-weight="570" letter-spacing="-1.7">78<tspan font-size="20">%</tspan></text>
      ${label(90,113,'USO · 5H',a,11,'middle')}${label(37,156,'0',muted,11,'middle')}${label(145,156,'100',muted,11,'middle')}${star(90,143,4,b)}
    </g>`, 'Uso de 78% em 5 horas e 92% na semana')
  }
  function context(state) {
    const stale=state==='stale',waiting=state==='waiting'
    return {stale,waiting, time:stale?'11h20':'12h58', tone:stale||waiting?amber:cyan,
      status:stale?'Codex · leitura antiga':waiting?'Claude · aguarda API':'Leituras em dia',
      detail:stale?'Medido 11h20 · recebido 12h58':waiting?'Mac respondeu · Claude aguarda API até 13h02':'Mac conectado · iCloud privado'}
  }
  function mainGauge(c,small=false) {
    return `<div class="ob-gauge">
      <div class="ob-row ob-between"><div class="ob-row">${brand('GPT')}<b>Codex</b><span class="ob-muted">OpenAI</span></div><span class="ob-time" data-pin="2" style="color:${c.stale?amber:muted}">Medido ${c.time}</span></div>
      <div class="ob-row ob-between ob-orbit">${dial(c.stale,small?132:166)}
        <div class="ob-future" data-pin="1">${c.stale?
          `<div class="ob-kicker ob-warn">Leitura antiga</div><strong style="font-size:${small?17:21}px">Sem previsão</strong><span>Recebido 12h58</span>`:
          `<div class="ob-kicker">Limite semanal</div><strong>14h05</strong><span>Estimativa no ritmo atual</span>`}
        </div>
      </div>
      ${[['5 horas','78%','15h',cyan],['Semana','92%','amanhã',lilac]].map(([period,val,t,col])=>`<div class="ob-window"><i style="background:${c.stale?muted:col}"></i>${period}<b>${val}</b><span>Renova ${t}</span></div>`).join('')}
    </div>`
  }
  function others(c,small=false) {
    return [['Claude',64,'12h57',lilac],['Cursor',32,'12h59',cyan]].map(([name,value,time,col])=>{
      const wait=c.waiting&&name==='Claude'
      return `<div class="ob-row ob-provider">${brand(name)}<div><b>${name}</b><div class="ob-muted">Semana · ${time}</div></div>
        <div class="ob-end">${wait?`<span class="ob-warn">API até 13h02</span>`:meter(value,col,small?58:85)}<b>${value}%</b></div></div>`
    }).join('')
  }
  function desktop(c) {
    return `<div class="ob-menubar ob-row">
        ${svg(17,19,'<path fill="white" d="M8 5q0-4 4-4 0 4-4 4M8 6Q1 3 1 11q2 9 6 7 1-1 3 0 4 2 6-5-5-3-1-7-2-2-7 0"/>')}<b>Finder</b>Arquivo<span>Editar</span><span>Visualizar</span><span>Ir</span><span>Janela</span><span>Ajuda</span>
        <div class="ob-status ob-row">${logo(19)} ${c.stale?'78% · antiga':'78%'}</div>
        <div class="ob-battery"></div>${glyph('wifi',17)}${glyph('search',15)}${glyph('settings',15)} 13:00
      </div>
      <div class="ob-pop ob-glass">
        <div class="ob-row ob-top">${logo()}<b>Tokenroom</b>${btn('refresh',glyph('refresh'),true,'ob-spacer')}${btn('settings',glyph('settings'))}</div>
        <div class="ob-row ob-tabs">${pages.slice(0,5).map(id=>btn(id,names[id],false,id==='usage'?'ob-on':'')).join('')}</div>
        ${mainGauge(c)}${others(c)}
        <div class="ob-row ob-sync" style="color:${c.tone}">${glyph('cloud',17)}${c.stale?'Codex antigo · sem previsão':c.detail}${btn('phone',glyph('phone',17),false,'ob-spacer')}</div>
      </div>`
  }
  function phone(c) {
    return `<div class="ob-mac-link ob-glass">
        <div class="ob-row">${glyph('mac',21)}<b>Mac</b><span class="ob-spacer ob-time">13h00</span></div>
        <div class="ob-row ob-between" style="margin:15px 0 8px;color:${c.tone}">
          ${glyph('cloud',20)}<b>${c.waiting?'Mac respondeu':c.status}</b>${btn('usage',glyph('arrow',18),false,'ob-spacer')}
        </div>
        <span class="ob-muted">${c.stale?c.detail:c.waiting?'Codex e Cursor confirmados':'iCloud privado · a cada 10 min'}</span>
      </div>
      <div class="ob-beam">${svg(118,35,repeat(21,i=>line(9+i*5,17-10*Math.sin(i/3)**6,9+i*5,18+10*Math.sin(i/3)**6,c.tone,1.3))+light(6,17,3,c.tone)+light(113,17,3,c.tone))}</div>
      <div class="ob-phone">
        <div class="ob-row ob-statusbar">13:00<div class="ob-island"></div>${glyph('wifi',15)}<div class="ob-battery"></div></div>
        <div class="ob-row ob-top"><b>Uso</b>${btn('refresh',glyph('refresh'),true,'ob-spacer')}${btn('settings',glyph('settings'))}</div>
        ${mainGauge(c,true)}${others(c,true)}
        <div class="ob-row ob-sync" style="color:${c.tone}">${glyph('cloud',16)}${c.stale?'Codex antigo · sem previsão':c.waiting?'Mac respondeu · Claude aguarda API':'Via Mac · iCloud privado'}</div>
        <div class="ob-row ob-phonenav">${['phone','news','models','glance'].map(id=>btn(id,glyph(id==='phone'?'usage':id,19)+(id==='phone'?'Uso':names[id]),false,id==='phone'?'ob-on':'')).join('')}</div>
        <div class="ob-handle"></div>
      </div>`
  }
  function glance(c) {
    const trace=c.stale?'Sem previsão':'Limite semanal estimado'
    const eta=c.stale?'Antiga':'14h05'
    return `<div class="ob-strap"></div>
      <div class="ob-watch">
        <div class="ob-crown"></div><div class="ob-side"></div>
        <div class="ob-face">
          <div class="ob-row ob-between">${logo(22)}<b>13:00</b></div>
          <div class="ob-row ob-between" style="margin:6px -6px">${dial(c.stale,115)}
            <div style="text-align:right;padding-right:6px"><b>Codex</b><div class="ob-muted" style="margin-top:5px">${c.time}</div></div>
          </div>
          <div class="ob-row ob-between ob-lav"><b>Semana</b>${meter(92,c.stale?muted:lilac,65)}<b>92%</b></div>
          <div class="ob-watch-eta" data-pin="1" style="color:${c.stale?amber:cyan}">${c.stale?'Leitura antiga':'≈ 14h05'}<div>${trace}</div></div>
        </div>
      </div>
      <div class="ob-comp-label ob-kicker">Complicação</div>
      <div class="ob-comp ob-row">${logo(24)}<div><b>Codex · 78% em 5h</b><div style="color:${c.stale?amber:lilac}">${c.stale?'Antiga · 11h20':'Semana 92% · ≈ 14h05'}</div></div></div>
      <div class="ob-paired">
        <div class="ob-live-island ob-row">${brand('GPT')}<b>78%</b><span class="ob-spacer" style="color:${c.stale?amber:lilac}">${c.stale?'Antiga':'≈ 14h05'}</span></div>
        <div class="ob-kicker">Widget · Uso semanal</div>
        <div class="ob-widget ob-glass">
          ${[['GPT','Codex',92,c.stale?muted:lilac],['Claude','Claude',64,lilac],['Cursor','Cursor',32,cyan]].map(([k,name,v,color],i)=>`<div class="ob-row">${brand(k)}<b>${name}</b><span class="ob-time" style="color:${!i&&c.stale||i===1&&c.waiting?amber:muted}">${[c.stale?'Antiga':c.time,c.waiting?'Aguarda':'12h57','12h59'][i]}</span>${meter(v,color,92)}<b>${v}%</b></div>`).join('')}
          <div class="ob-row ob-muted" style="color:${c.tone}">${glyph('cloud',16)}${c.waiting?'Mac respondeu · API até 13h02':c.stale?'Codex medido 11h20':'iCloud privado · 13h00'}</div>
        </div>
        <div class="ob-kicker">Atividade ao Vivo</div>
        <div class="ob-live ob-glass">
          <div class="ob-row">${brand('GPT')}<b>Codex</b><span class="ob-spacer ob-time" data-pin="2">${c.stale?'11h20 · recebido 12h58':'Medido 12h58'}</span></div>
          <div class="ob-row ob-between" style="margin:15px 0 6px"><b style="color:${c.stale?amber:cyan};font-size:23px">${c.stale?eta:'≈ '+eta}</b><span class="ob-muted">${trace}</span></div>
          <div class="ob-row ob-between ob-muted">5h · 78% até 15h<span>Semana · 92% até amanhã</span></div>
        </div>
        <div class="ob-row ob-between ob-glance-nav">${go('phone','Abrir no iPhone')}${btn('refresh',glyph('refresh')+'Atualizar')}</div>
      </div>`
  }
  function shell(page,c,content) {
    return `<div class="ob-app ob-glass">
      <aside class="ob-rail">
        <div class="ob-row ob-lights"><i></i><i></i><i></i></div>
        <div class="ob-row ob-name">${logo(28)}Tokenroom</div>
        ${pages.map(id=>btn(id,glyph(id)+names[id],false,page===id?'ob-on':'')).join('')}
        <div class="ob-kicker">Dispositivos</div>
        ${['phone','glance'].map(id=>btn(id,glyph(id)+names[id])).join('')}
        <div class="ob-rail-state"><div class="ob-row" style="color:${c.tone}">${glyph('cloud',17)}${c.stale?'Codex antigo':c.waiting?'Mac respondeu':'Em dia'}</div>
        ${c.stale?'Medido 11h20<br>Recebido 12h58':c.waiting?'Claude aguarda<br>API até 13h02':'iCloud privado<br>Via Mac'}</div>
      </aside>
      <div class="ob-pane">
        <div class="ob-toolbar ob-row">${glyph(page,17)}<b>${names[page]}</b><span class="ob-spacer ob-time">13h00</span>${btn('refresh',glyph('refresh',17),page==='settings')}</div>
        <div class="ob-body">${content}</div>
      </div>
    </div>`
  }
  function eclipse() {
    return svg(226,162,`${field(226,162,94)}
      <g transform="translate(116,80) rotate(-30)">
        ${repeat(6,i=>dot(0,0,45+i*6,'none',`stroke="${i%2?cyan:lilac}" opacity=".18" stroke-dasharray="${i%2?'1 4':'2 2'}"`))}
        ${repeat(72,i=>`<path d="M0 -70v${i%6?3:7}" stroke="${i%6?'#5d6e96':ice}" transform="rotate(${i*5})"/>`)}
        ${repeat(5,i=>`<ellipse rx="${87+i*7}" ry="${17+i*3}" stroke="${i===2?cyan:lilac}" opacity="${i===2?.8:.33}"/>`)}
        ${dot(0,0,45,'#0c1932','stroke="#92f5ff" stroke-width="1.5"')}
        ${repeat(9,i=>`<ellipse rx="${5+5*i}" ry="45" stroke="${cyan}" opacity=".4" stroke-width=".7"/>`)}
        ${repeat(9,i=>`<ellipse ry="${5+5*i}" rx="45" stroke="${lilac}" opacity=".42" stroke-width=".7"/>`)}
        ${dot(-9,-7,42,'#0b172e','opacity=".92"')}${star(18,41,9,ice)}${light(101,0,3,cyan)}${light(-65,16,2.4,lilac)}
      </g>`)
  }
  function news() {
    return `<div class="ob-article">
        <div class="ob-kicker ob-lav">Arquivo · 13 fev 2026</div>
        <h2 data-pin="1">GPT-4o saiu<br>do ChatGPT</h2>
        <div class="ob-row ob-muted">${brand('GPT')}OpenAI · Comunicado oficial</div>
        <div class="ob-eclipse">${eclipse()}</div>
      </div>
      <h3>O que mudou em cada canal</h3>
      <div class="ob-events" data-pin="2">
        ${[['ChatGPT','GPT-4o retirado','13 fev',lilac],['gpt-4o','ID da API fora deste aviso','API',cyan],['chatgpt-4o-latest','Alias com aviso separado','17 fev',amber]].map(([id,status,tag,col],i)=>`<div class="ob-row">
          ${svg(24,46,line(12,i===0?23:0,12,i===2?23:46,'#3f5472',1.2)+light(12,23,3,col))}<b>${id}</b><span class="ob-muted">${status}</span><span class="ob-time ob-spacer" style="color:${col}">${tag}</span></div>`).join('')}
      </div>
      <div class="ob-next ob-row ob-between"><div><b>Revisão de 100 telas</b><div class="ob-muted">A tarefa exige entrada de imagem.</div></div>${go('models','Comparar modelos')}</div>`
  }
  function head(kicker,title,note) {
    return `<div class="ob-kicker">${kicker}</div><h2 data-pin="1">${title}</h2><div class="ob-muted">${note}</div>`
  }
  function models() {
    const data=[['GPT-5 mini',2.8,cyan],['GPT-4.1 mini',3.84,lilac],['Sonnet 4.5',30,ice],['DeepSeek V3.2',null,muted]]
    const chart=svg(600,214,`
      ${repeat(31,i=>line(174+i*10,19,174+i*10,i%5?24:204,i%5?'#4a6078':'#2e425d',1))}
      ${repeat(7,i=>label(174+i*50,12,i*5,muted,11,'middle'))}
      ${data.map(([name,v,col],i)=>{
        const y=49+i*46,x=174+v*10
        return `<text x="0" y="${y+5}" font-size="14" font-weight="550" fill="${col}">${name}</text>`+
          (v ? line(174,y,474,y,'#2d405d',1)+line(174,y,x,y,col,4)+light(x,y,3.8,col)+
          label(598,y+5,'US$ '+v.toFixed(2).replace('.',','),col,14,'end'):
          line(174,y,474,y,'#52657c',1,'stroke-dasharray="2 6"')+label(598,y+4,'Sem imagem',amber,13,'end'))
      }).join('')}`,'Custo estimado em dólares para 100 execuções. GPT-5 mini 2,80. GPT-4.1 mini 3,84. Sonnet 4.5 30,00. DeepSeek V3.2 não aceita imagem.')
    return `${head('Comparador · API','Revisão de 100 telas','100 execuções · 80 mil tokens de entrada e 4 mil de saída por execução')}
      <div class="ob-row ob-between ob-legend"><b>Custo estimado em US$</b><span class="ob-row ob-lav">${glyph('image',16)}Imagem obrigatória</span></div>
      <div data-pin="2">${chart}</div>
      <div class="ob-next ob-row ob-between"><div><b>GPT-5 mini · menor custo</b><div class="ob-muted">Preço de tabela. Acesso e qualidade a verificar.</div></div>${go('plans','Ver planos')}</div>`
  }
  function skills() {
    const plot=svg(600,191,`
      ${field(600,188,85)}
      ${repeat(6,i=>line(198,18+i*30,558,18+i*30,'#263b58',1,'stroke-dasharray="2 5"'))}
      ${repeat(31,i=>line(198+12*i,165,198+12*i,i%5?171:19,i%5?'#4a6683':'#344966'))}
      ${repeat(7,i=>label(198+60*i,186,25*i,muted,11,'middle'))}
      ${[['swiftui-macos',24,cyan],['apple-docs',144,lilac]].map(([name,n,col],i)=>{
        const x=198+2.4*n,y=58+i*67
        return label(1,y+5,'#'+(16+i),col,14)+`<text x="44" y="${y+5}" font-size="15" font-weight="550" fill="${ice}">${name}</text>`+
          line(198,y,x,y,col,1.8)+line(x,y,x,168,col,1,'stroke-dasharray="2 4"')+
          repeat(3,j=>dot(x,y,10+j*6,'none',`stroke="${col}" opacity="${.6-j*.2}" stroke-dasharray="${j===2?'1 3':'none'}"`))+
          light(x,y,4,col)+star(x,y,9,ice)+label(x+31,y+5,n,col,15)
      }).join('')}`,'ClawHub. swiftui-macos em 16º com 24 instalações. apple-docs em 17º com 144 instalações.')
    return `${head('ClawHub · Em alta','Desenvolvimento Apple','Duas skills em destaque nas últimas 24 horas do recorte.')}
      <div class="ob-row ob-between ob-legend"><b>Posição original</b><span>Instalações</span></div>
      <div data-pin="2">${plot}</div>
      <div class="ob-note">A posição no ClawHub segue a ordem da fonte.</div>
      <div class="ob-next ob-row ob-between"><div><b>Compatibilidade desconhecida</b><div class="ob-muted">Confira os requisitos e o código de cada pacote.</div></div>${go('models','Ver modelos')}</div>`
  }
  function plans() {
    const links=[[40,40,cyan],[40,100,cyan],[100,100,muted],[100,160,muted],[160,160,lilac]]
    const map=svg(600,202,`
      ${repeat(13,i=>line(201+i*19,12,201+i*19,188,'#233753',1,'stroke-dasharray="1 5"'))}
      ${links.map(([a,b,col])=>`<path d="M170 ${a} C295 ${a} 322 ${b} 448 ${b}" stroke="${col}" stroke-width="${col===muted?1.5:9}" opacity="${col===muted?.55:.13}" ${col===muted?'stroke-dasharray="4 5"':''}/>${col===muted?'':`<path d="M170 ${a} C295 ${a} 322 ${b} 448 ${b}" stroke="${col}" stroke-width="2"/>`}`).join('')}
      ${[['Lume','€24','Código',cyan],['Vento','€16','Texto',muted],['Sal','€12','Imagem',lilac]].map(([name,cost,task,col],i)=>{
        const y=40+i*60
        return `<text x="1" y="${y+5}" fill="${col}" font-size="16" font-weight="600">${name}</text>`+label(132,y+5,cost,col,15,'end')+light(170,y,4,col)+
         light(448,y,4,i===2?lilac:cyan)+`<text x="476" y="${y+5}" fill="${ice}" font-size="15">${task}</text>`
      }).join('')}`,'Lume cobre código e texto, Vento cobre texto e imagem e Sal cobre imagem. Lume e Sal juntos cobrem os três usos.')
    return `${head('Simulação · Planos fictícios','€36 por mês com Lume e Sal','Menor total para cobrir código, texto e imagem entre os três planos.')}
      <div class="ob-row ob-between ob-legend"><b>Hoje · €52/mês</b><span class="ob-row ob-muted">${svg(26,12,line(0,6,26,6,muted,1.5,'stroke-dasharray="4 4"'))}Vento fora da simulação</span></div>
      <div data-pin="2">${map}</div>
      <div class="ob-next ob-row ob-between"><div><b>Diferença de €16 por mês</b><div class="ob-muted">Valores manuais. Nenhuma assinatura será alterada.</div></div>${go('usage','Ver uso')}</div>`
  }
  function settings(c) {
    const diagram=svg(600,83,`
      ${repeat(3,i=>`<path d="M${[51,300,549][i]} 8 C${[51,300,549][i]} 40 300 18 300 52" stroke="${[c.stale?amber:cyan,c.waiting?amber:lilac,cyan][i]}" stroke-width="1.5" ${(c.stale&&i===0)||(c.waiting&&i===1)?'stroke-dasharray="3 4"':''}/>`)}
      ${[51,300,549].map((x,i)=>light(x,8,2.7,[c.stale?amber:cyan,c.waiting?amber:lilac,cyan][i])).join('')}
      ${light(300,52,3.8,ice)}${label(300,79,'Mac  /  iCloud privado',ice,12,'middle')}`)
    return `${head('Sincronização','Diagnóstico das leituras',c.waiting?'Mac respondeu · Codex e Cursor confirmados':c.stale?'Codex chegou às 12h58 com uma medição antiga.':'Mac conectado · três provedores confirmados')}
      <div class="ob-row ob-between ob-net">${[['GPT','Codex'],['Claude','Claude'],['Cursor','Cursor']].map(([key,name])=>`<span class="ob-row">${brand(key)}${name}</span>`).join('')}</div>
      ${diagram}
      <div data-pin="2" class="ob-health">
      ${[['Codex',c.time,c.stale?'Antiga · sem previsão':'Confirmado',c.stale],['Claude','12h57',c.waiting?'Aguarda API até 13h02':'Confirmado',c.waiting],['Cursor','12h59','Confirmado',false]].map(([name,t,txt,fault])=>`<div class="ob-row"><b>${name}</b><span class="ob-time">Medido ${t}</span><span class="ob-row ob-spacer" style="color:${fault?amber:cyan}">${txt}${glyph(fault?'refresh':'check',16)}</span></div>`).join('')}
      </div>
      <div class="ob-next ob-row ob-between"><div><b class="ob-row">${glyph('lock',16)}iCloud privado</b><div class="ob-muted">Intervalo configurado de 10 min</div></div>${go('phone','Ver iPhone',false)}</div>`
  }
  const styles=`<style>
    .ob-root{position:relative;isolation:isolate;width:880px;height:620px;background:radial-gradient(ellipse at 18% 55%,#164b87,transparent 55%),radial-gradient(ellipse at 80% 0%,#393367,transparent 63%),#080f25;color:${ice};font:14px/1.3 -apple-system,BlinkMacSystemFont,"Segoe UI",sans-serif;font-variant-numeric:tabular-nums;letter-spacing:-.14px;text-align:left;color-scheme:dark}
    .ob-root *{box-sizing:border-box}
    .ob-root svg{display:block;flex-shrink:0}
    .ob-root b{font-weight:600}
    .ob-root .ob-sky{position:absolute;inset:0;pointer-events:none;z-index:-1}
    .ob-root .ob-row{display:flex;align-items:center;gap:8px}
    .ob-root .ob-between{justify-content:space-between}
    .ob-root .ob-spacer{margin-left:auto}
    .ob-root .ob-muted,.ob-root .ob-time,.ob-root .ob-note{color:${muted};font-size:13px;font-weight:400}
    .ob-root .ob-time{font-size:12px}
    .ob-root .ob-kicker{font:600 11px/1.35 ui-monospace,Menlo,monospace;text-transform:uppercase;letter-spacing:1.15px;color:${cyan}}
    .ob-root .ob-lav{color:${lilac}}
    .ob-root .ob-warn{color:${amber}}
    .ob-root .ob-btn{appearance:none;display:flex;align-items:center;justify-content:center;gap:7px;border:0;border-radius:8px;padding:6px;color:#c0d2e7;background:transparent;cursor:pointer;font:inherit;letter-spacing:inherit;white-space:nowrap;line-height:1.22}
    .ob-root .ob-btn:hover{color:white;background:#88deff26}
    .ob-root .ob-btn:focus-visible{outline:2px solid ${cyan};outline-offset:1px}
    .ob-root .ob-on{color:${cyan};background:#61dafb19}
    .ob-root .ob-go{color:${cyan};background:#5ad8ff14;border:1px solid #6beaff47;font-size:13px;font-weight:550;padding:9px 13px}
    .ob-root .ob-glass{background:linear-gradient(124deg,#182742f7,#0b1528fa 60%,#121a33fa);border:1px solid #b8d8ff3b;box-shadow:0 12px 30px #03061d59,inset 0 1px #ffffff0f;border-radius:20px;backdrop-filter:blur(16px)}
    .ob-root .ob-brand{width:26px;height:26px;display:grid;place-items:center;background:#edf4ff;border-radius:8px;color:#17233b;flex-shrink:0}
    .ob-root .ob-brand img{display:block;width:20px;height:20px;object-fit:contain}
    .ob-root .ob-menubar{height:28px;padding:0 17px;background:#0a102985;gap:19px;color:#fff;font-size:13px}
    .ob-root .ob-status{margin-left:auto;border-radius:6px;padding:3px 10px;background:#ffffff2e;font-weight:600;gap:5px}
    .ob-root .ob-battery{position:relative;width:22px;height:11px;box-shadow:inset 0 0 0 1px #ffffff9e;border-radius:3px}
    .ob-root .ob-battery:after,.ob-root .ob-battery:before{content:"";position:absolute;background:currentColor;border-radius:1px}
    .ob-root .ob-battery:before{inset:2px 4px 2px 2px}
    .ob-root .ob-battery:after{right:-2px;top:3px;width:1px;height:5px}
    .ob-root .ob-pop{position:absolute;top:41px;right:84px;width:387px;padding:13px 17px 9px}
    .ob-root .ob-pop:before{content:"";position:absolute;top:-7px;right:145px;width:11px;height:11px;background:#152039;border-left:1px solid #b8d8ff3b;border-top:1px solid #b8d8ff3b;transform:rotate(45deg)}
    .ob-root .ob-top{font-size:17px;gap:6px}
    .ob-root .ob-tabs{margin:11px -3px 16px;justify-content:space-between;background:#070e1f8a;padding:3px;border-radius:10px;font-size:12px;gap:1px}
    .ob-root .ob-tabs .ob-btn{flex:1;padding:6px 8px}
    .ob-root .ob-gauge{margin:0 1px 9px}
    .ob-root .ob-gauge b{font-size:15px}
    .ob-root .ob-orbit{margin:6px 0 4px;background:radial-gradient(ellipse at 23% 60%,#2d7a9830,transparent 65%)}
    .ob-root .ob-future{width:48%;display:flex;flex-direction:column;align-items:flex-start;gap:4px;padding-left:4px}
    .ob-root .ob-future .ob-kicker{font-size:10px;color:${lilac};letter-spacing:.8px}
    .ob-root .ob-future .ob-warn{color:${amber}}
    .ob-root .ob-future strong{font-size:35px;font-weight:550;letter-spacing:-1.1px;line-height:1.2}
    .ob-root .ob-future span{font-size:12px;color:${muted}}
    .ob-root .ob-window{display:grid;grid-template-columns:6px 1fr 54px 1.6fr;align-items:center;gap:8px;height:27px;font-size:13px}
    .ob-root .ob-window i{width:6px;height:6px;border-radius:50%}
    .ob-root .ob-window b{text-align:right;font-size:14px}
    .ob-root .ob-window span{text-align:right;color:${muted}}
    .ob-root .ob-provider{height:58px;border-top:1px solid #9bb9ed22}
    .ob-root .ob-provider .ob-muted{font-size:12px;margin-top:1px}
    .ob-root .ob-end{display:flex;gap:12px;align-items:center;margin-left:auto}
    .ob-root .ob-sync{border-top:1px solid #9bb9ed22;padding-top:7px;gap:6px;font-size:12px;min-height:36px}
    .ob-root .ob-sync .ob-btn{padding:5px 0 5px 4px}
    .ob-root .ob-phone{position:absolute;right:119px;top:12px;width:305px;height:596px;border:6px solid #03060c;box-shadow:0 0 0 2px #8792a0,0 0 0 4px #333b4a,0 23px 60px #01041688,inset 0 0 0 1px #3b475c;border-radius:45px;padding:0 15px;background:radial-gradient(circle at 0% 20%,#193455,transparent 58%),linear-gradient(140deg,#111c34,#090f20 76%,#121d37)}
    .ob-root .ob-statusbar{height:40px;padding:0 10px;font-size:13px;font-weight:600;gap:6px}
    .ob-root .ob-island{background:#000;width:89px;height:24px;border-radius:18px;margin:0 auto}
    .ob-root .ob-phone .ob-top{font-size:24px;margin:4px 0 15px}
    .ob-root .ob-phone .ob-top b{letter-spacing:-.8px}
    .ob-root .ob-phone .ob-gauge{margin:0 0 10px}
    .ob-root .ob-phone .ob-gauge .ob-muted{font-size:11px}
    .ob-root .ob-phone .ob-gauge .ob-row{gap:5px}
    .ob-root .ob-phone .ob-orbit{margin:10px 0}
    .ob-root .ob-phone .ob-future{padding:0}
    .ob-root .ob-phone .ob-future strong{font-size:28px;letter-spacing:-.6px}
    .ob-root .ob-phone .ob-future .ob-kicker{font-size:10px;letter-spacing:.45px}
    .ob-root .ob-phone .ob-window{grid-template-columns:6px 1fr 42px 1.85fr}
    .ob-root .ob-phone .ob-provider{height:61px}
    .ob-root .ob-phone .ob-end{font-size:13px;gap:7px}
    .ob-root .ob-phone .ob-end .ob-warn{font-size:11px}
    .ob-root .ob-phone .ob-sync{font-size:11.5px}
    .ob-root .ob-phonenav{position:absolute;bottom:22px;left:12px;right:12px;border-top:1px solid #8da7d12b;justify-content:space-around;gap:0;padding-top:8px}
    .ob-root .ob-phonenav .ob-btn{flex-direction:column;gap:4px;font-size:11px;background:transparent;padding:4px 6px}
    .ob-root .ob-handle{position:absolute;bottom:8px;width:96px;height:4px;border-radius:8px;background:#fff;left:calc(50% - 48px)}
    .ob-root .ob-mac-link{position:absolute;width:262px;left:77px;top:242px;padding:18px 19px}
    .ob-root .ob-mac-link .ob-muted{font-size:12px}
    .ob-root .ob-beam{position:absolute;left:336px;top:293px}
    .ob-root .ob-strap{position:absolute;left:124px;top:0;width:172px;height:423px;border-radius:0 0 42px 42px;background:linear-gradient(90deg,#141b37,#63719a3d 20%,#3f4a7333 80%,#101934),repeating-linear-gradient(45deg,#21304a 0 2px,#111c34 2px 4px);border:1px solid #536385;box-shadow:0 18px 42px #05092080}
    .ob-root .ob-watch{position:absolute;top:67px;left:80px;width:260px;height:317px;border-radius:70px;padding:8px;background:linear-gradient(125deg,#d4e0fa,#495263 18%,#969ba9 43%,#383e50 60%,#9babbc 78%,#2d3343);box-shadow:0 14px 40px #02061c9c,inset 0 0 0 2px #cbd4e059}
    .ob-root .ob-crown,.ob-root .ob-side{position:absolute;right:-11px;top:79px;width:12px;height:45px;border-radius:0 6px 6px 0;background:repeating-linear-gradient(#a0a9ba 0 1px,#525d6d 1px 3px);border-right:2px solid #bbc1cd}
    .ob-root .ob-side{right:-3px;top:170px;height:65px;background:#737e8b;width:5px}
    .ob-root .ob-face{position:relative;background:radial-gradient(ellipse at 32% 38%,#14213b,black 64%);border:2px solid #212835;border-radius:62px;height:100%;padding:20px 20px;box-shadow:inset 0 0 0 5px #010305;font-size:16px}
    .ob-root .ob-face>.ob-row:first-child{padding:0 11px;font-size:18px}
    .ob-root .ob-watch-eta{margin-top:11px;text-align:center;border-top:1px solid #324258;padding-top:9px;font-size:20px;font-weight:600}
    .ob-root .ob-watch-eta div{font-weight:450;font-size:13px;color:${muted};margin-top:2px}
    .ob-root .ob-comp-label{position:absolute;left:85px;top:464px}
    .ob-root .ob-comp{position:absolute;left:83px;top:491px;border-radius:22px;width:254px;background:#030711eb;box-shadow:inset 0 0 0 1px #8bb0d53b;padding:15px 20px;gap:14px;line-height:1.55}
    .ob-root .ob-paired{position:absolute;top:43px;right:75px;width:359px}
    .ob-root .ob-live-island{background:#000;padding:0 17px;width:207px;height:43px;border-radius:25px;margin:0 auto 34px;box-shadow:0 0 0 1px #8887a97d}
    .ob-root .ob-live-island .ob-brand{width:20px;height:20px;border-radius:50%}
    .ob-root .ob-live-island img{width:16px;height:16px}
    .ob-root .ob-paired .ob-kicker{margin-left:9px}
    .ob-root .ob-widget,.ob-root .ob-live{padding:15px 19px;margin:10px 0 26px;border-radius:26px}
    .ob-root .ob-widget>.ob-row{height:36px}
    .ob-root .ob-widget>.ob-row:not(:last-child){display:grid;grid-template-columns:26px 55px 58px 92px 1fr}
    .ob-root .ob-widget b:last-child{text-align:right}
    .ob-root .ob-widget>.ob-row:last-child{height:29px;border-top:1px solid #a3c5ff2e;margin-top:8px;padding-top:8px;font-size:12px}
    .ob-root .ob-live{padding:19px;margin-bottom:17px}
    .ob-root .ob-live .ob-muted{font-size:12px}
    .ob-root .ob-glance-nav{padding:0 6px}
    .ob-root .ob-app{position:absolute;inset:23px 20px;display:grid;grid-template-columns:175px 1fr;background:linear-gradient(120deg,#101d39d9,#0c172afc 47%,#0a1427fa);border-radius:18px}
    .ob-root .ob-rail{border-right:1px solid #afceff22;padding:0 13px 20px;display:flex;flex-direction:column;gap:4px}
    .ob-root .ob-lights{height:48px;gap:7px;padding-left:6px}
    .ob-root .ob-lights i{width:12px;height:12px;border-radius:50%;background:#ff655f;box-shadow:inset 0 0 0 1px #0001}
    .ob-root .ob-lights i:nth-child(2){background:#ffc04c}
    .ob-root .ob-lights i:last-child{background:#5ad775}
    .ob-root .ob-name{font-size:17px;font-weight:600;letter-spacing:-.4px;margin:9px 0 20px 5px}
    .ob-root .ob-rail .ob-btn{justify-content:flex-start;gap:12px;padding:9px 12px;font-size:14px}
    .ob-root .ob-rail .ob-kicker{margin:18px 0 5px 11px;color:${muted};font-size:10px}
    .ob-root .ob-rail-state{font-size:12px;margin:auto 9px 0;padding-top:13px;line-height:1.5;color:${muted};border-top:1px solid #97c5f22e}
    .ob-root .ob-rail-state .ob-row{gap:6px;font-size:13px;font-weight:550;margin-bottom:5px}
    .ob-root .ob-toolbar{height:49px;border-bottom:1px solid #a0bbda24;padding:0 21px 0 30px;color:#c3d6e8}
    .ob-root .ob-toolbar .ob-btn{background:#8ac8ff0d;margin-left:5px}
    .ob-root .ob-body{position:relative;padding:28px 31px 0;height:520px}
    .ob-root .ob-body h2{font:600 32px/1.15 -apple-system,BlinkMacSystemFont,"Segoe UI",sans-serif;letter-spacing:-1.25px;color:${ice};margin:9px 0}
    .ob-root .ob-body h3{margin:20px 0 10px;font-size:16px;letter-spacing:-.3px;font-weight:600}
    .ob-root .ob-body .ob-muted{font-size:14px}
    .ob-root .ob-article{position:relative;border-bottom:1px solid #97c6eb2e;padding:3px 0 23px;background:radial-gradient(ellipse 180px 110px at 80% 47%,#24427699,transparent)}
    .ob-root .ob-article h2{font-size:37px;width:360px;margin:11px 0 14px}
    .ob-root .ob-eclipse{position:absolute;right:0;top:0}
    .ob-root .ob-events .ob-row{gap:13px}
    .ob-root .ob-events b{width:173px}
    .ob-root .ob-events .ob-time{font-size:13px}
    .ob-root .ob-next{position:absolute;bottom:20px;left:31px;right:31px;padding-top:18px;border-top:1px solid #9cc9fa2b}
    .ob-root .ob-next b{font-size:15px}
    .ob-root .ob-next .ob-muted{font-size:13px;margin-top:5px}
    .ob-root .ob-legend{margin:27px 0 15px;font-size:14px}
    .ob-root .ob-legend span{font-size:13px}
    .ob-root .ob-note{margin-top:15px}
    .ob-root .ob-net{margin:25px 0 8px;padding:0 6px}
    .ob-root .ob-net .ob-row{font-weight:600;width:93px;justify-content:center}
    .ob-root .ob-health{margin-top:16px}
    .ob-root .ob-health>.ob-row{height:43px;border-top:1px solid #9cc9fa22}
    .ob-root .ob-health b{width:124px}
    .ob-root .ob-health .ob-time{font-size:14px}
  </style>`
  window.concepts.observatory = function(screen,state) {
    const c=context(state)
    const views={usage:desktop,phone,glance,news,models,skills,plans,settings}
    const content=views[screen](c)
    return `<div class="ob-root" lang="pt-BR">${styles}${sky('ob-'+screen+'-'+state)}${['usage','phone','glance'].includes(screen)?content:shell(screen,c,content)}</div>`
  }
}
