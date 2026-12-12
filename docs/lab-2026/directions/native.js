{
  const routes = {
    usage: 'Uso', phone: 'iPhone', glance: 'Widgets e Watch', news: 'Notícias',
    models: 'Modelos', skills: 'Skills', plans: 'Planos', settings: 'Ajustes'
  }
  const glyphs = {
    usage: '<path d="M4 19a10 10 0 1 1 16 0ZM6 14H5m2-5 1 1m4-4v1m5 2-1 1m2 4h1m-7 1 3-4"/><circle cx="12" cy="15" r="1.4"/>',
    phone: '<rect x="5.6" y="2" width="12.8" height="20" rx="3"/><path d="M11 5h2m-3 14h4"/>',
    glance: '<rect x="5" y="5" width="14" height="14" rx="4"/><path d="m8 5 1-3h6l1 3m0 14-1 3H9l-1-3m4-11v4l3 2m6-5v2"/>',
    news: '<path d="M6 17V4h15v14q0 2-2 2H5q-2 0-2-2V8h3m4 0h7m-7 4h7m-7 4h4"/>',
    models: '<path d="m12 2 10 5-10 5L2 7zM2 12l10 5 10-5M2 17l10 5 10-5"/>',
    skills: '<path d="M10 4c1 7 2 8 8 9-6 1-7 2-8 9-1-7-2-8-8-9 6-1 7-2 8-9Zm8-2v7m-3.5-3.5h7"/>',
    plans: '<rect x="2" y="5" width="20" height="14" rx="3"/><path d="M2 10h20M6 15h4"/>',
    settings: '<path d="M10 2h4l.6 2.4 2 .9 2.3-1.2 2.6 3.2-1.6 2.1.5 2.2 2.2 1.2-1 4-2.6-.1-1.5 1.8.4 2.5-3.9 1.5-1.5-2.1h-2L9 22.3l-3.7-1.7.5-2.6-1.4-1.6-2.5-.2-.7-4 2.3-1 .5-2.1-1.4-2.2L5.5 4l2.2 1.3 1.8-.9Z"/><circle cx="12" cy="12" r="3.6"/>',
    refresh: '<path d="M19.5 9A8 8 0 1 0 20 14M20 3.5V9h-5.5"/>',
    cloud: '<path d="M6.5 18.5h11a4.8 4.8 0 1 0-.8-9.5A6.2 6.2 0 0 0 4.5 10.5a4.2 4.2 0 0 0 2 8Z"/>',
    check: '<path d="m5 12 4.5 5L20 6"/>',
    ok: '<circle cx="12" cy="12" r="9.5"/><path d="m7.5 12 3 3 6-6"/>',
    clock: '<circle cx="12" cy="12" r="9.5"/><path d="M12 6v6l4 2"/>',
    mac: '<rect x="4" y="4" width="16" height="12" rx="1.6"/><path d="M2 19h20"/>',
    right: '<path d="m9 5 7 7-7 7"/>',
    next: '<path d="M3 12h17m-7-7 7 7-7 7"/>',
    code: '<path d="m7 7-5 5 5 5m10-10 5 5-5 5M14 4l-4 16"/>',
    book: '<path d="M12 6Q8 3 2 5v14q6-2 10 1 4-3 10-1V5q-6-2-10 1v14"/>',
    photo: '<rect x="2" y="4" width="20" height="16" rx="3"/><circle cx="8" cy="9" r="1.6"/><path d="m4 18 5-5 3 3 5-6 5 5"/>',
    wifi: '<path d="M2 9a15 15 0 0 1 20 0M5.5 13a10 10 0 0 1 13 0M9 17a4.7 4.7 0 0 1 6 0" stroke-width="2.7"/>',
    battery: '<rect x="1" y="6.5" width="20" height="11" rx="3"/><rect x="3" y="8.5" width="15" height="7" rx="1" fill="currentColor" stroke="none"/><path d="M23 11v2"/>',
    sliders: '<path d="M4 7h3m5 0h8M4 17h8m5 0h3"/><circle cx="9.5" cy="7" r="2.5"/><circle cx="14.5" cy="17" r="2.5"/>',
    lock: '<rect x="5" y="10" width="14" height="11" rx="3"/><path d="M8 10V7a4 4 0 0 1 8 0v3m-4 5v2"/>',
    archive: '<rect x="2" y="4" width="20" height="4" rx="1"/><path d="M4 9v9q0 2 2 2h12q2 0 2-2V9m-11 3h6"/>',
    pulse: '<path d="M1 13h5l4-10 4 18 4-12 2 4h3"/>'
  }
  const symbol = (key, size = 17) => `<svg width="${size}" height="${size}" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.85" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">${glyphs[key]}</svg>`
  const mark = (name, size = 24) => `<span class="na-mark" style="width:${size}px;height:${size}px">${icon(name)}</span>`
  const brand = '<span class="na-brand" aria-hidden="true"></span>'
  const button = (key, content, cls = '', pin = false) => `<button type="button" class="na-row ${cls}" ${key === 'refresh' ? 'data-action="refresh" aria-label="Atualizar uso"' : `data-screen="${key}" aria-label="${routes[key]}"`} ${pin ? 'data-pin="3"' : ''}>${content}</button>`
  const tool = (key, pin) => button(key, symbol(key), 'na-tool', pin)
  const link = (key, label) => button(key, label + symbol('next', 15), 'na-go', true)
  const line = (left, right = '', cls = '') => `<div class="na-row na-between ${cls}">${left}${right}</div>`
  const note = text => `<div class="na-note">${text}</div>`
  const title = text => `<div class="na-title" data-pin="1">${text}</div>`
  const sub = text => `<div class="na-sub">${text}</div>`
  const tones = {92: '#e9473f', 78: '#ef821f', 64: '#ecb815', 32: '#50ade7'}
  const tone = (value, old) => old ? '#949ca7' : tones[value]
  function ring(value, size, old, center) {
    return `<div class="na-ring" style="width:${size}px;height:${size}px;font-size:${size * .307}px;color:${old ? '#747c88' : 'inherit'}">
      <svg viewBox="0 0 100 100" width="${size}" height="${size}" fill="none" stroke-width="9.5" aria-hidden="true">
        <circle cx="50" cy="50" r="43" stroke="currentColor" opacity=".095"/>
        <circle cx="50" cy="50" r="43" stroke="${tone(value, old)}" pathLength="100" stroke-dasharray="${value} 100" stroke-linecap="round" transform="rotate(-90 50 50)"/>
      </svg>${center || `<span>${value}<small>%</small></span>`}</div>`
  }
  const meter = (v, old) => `<div class="na-meter"><span style="width:${v}%;background:${tone(v, old)}">${v === 78 && !old ? '<i></i>' : ''}</span></div>`
  function sky(id) {
    const bands = [
      ['#b2d8ff','#ecf6ff','#b3cafa','#6e99f5'],
      ['#ecfcff','#97d4ff','#7aabfb','#3769db'],
      ['#fbffff','#b0e8ff','#638cf3','#3040b5'],
      ['#def4ff','#738bee','#2e56c0','#8ca5fc'],
      ['#f4fcff','#b9ceff','#80b9ff','#ddf3ff']
    ]
    const paths = [
      'M-10 58C284 62 348 562 915 158V630H-10Z',
      'M-10 135C216 637 556 185 894 65V630H-10Z',
      'M-10 548C355 533 441 11 906 158V640H-10Z',
      'M-10 623C362 419 486 544 906 205V630H-10Z'
    ]
    return `<svg class="na-sky" viewBox="0 0 880 620" preserveAspectRatio="none" aria-hidden="true">
      <defs>${bands.map((colors,i) => `<linearGradient id="${id}-sky${i}" x1="${i % 2 ? 0 : .7}" y1="0" x2="${i % 2 ? .4 : .35}" y2="1">${colors.map((c,n) => `<stop offset="${[0,.21,.65,1][n]}" stop-color="${c}"/>`).join('')}</linearGradient>`).join('')}
      <radialGradient id="${id}-glow"><stop stop-color="#fff"/><stop offset="1" stop-color="#fff" stop-opacity="0"/></radialGradient></defs>
      <rect width="880" height="620" fill="url(#${id}-sky0)"/>
      ${paths.map((d,i)=>`<path d="${d}" fill="url(#${id}-sky${i+1})" stroke="white" stroke-opacity=".48"/>`).join('')}
      <ellipse cx="70" cy="315" rx="300" ry="260" opacity=".28" fill="url(#${id}-glow)"/>
      <ellipse cx="830" cy="110" rx="240" ry="260" opacity=".43" fill="url(#${id}-glow)"/>
    </svg>`
  }
  function chart(id, old, width, height) {
    const path = 'M8 74L19 73 25 72 33 72 40 68 48 67 54 67 61 63 71 62 82 57 90 57 97 55 110 55 118 51 130 49 136 46 153 46 162 44 175 43 184 40 189 37 200 36 208 32 221 31 233 29 244 25 255 24 267 20'
    const ink = old ? '#818a96' : '#2879da'
    return `<svg class="na-chart" width="${width}" height="${height}" viewBox="0 0 336 103" preserveAspectRatio="none" role="img" aria-label="Uso semanal do Codex até ${old ? '11h20, leitura antiga' : '12h58, com projeção até 14h05'}">
      <defs><linearGradient id="${id}" x2="0" y2="1"><stop stop-color="${ink}" stop-opacity=".26"/><stop offset="1" stop-color="${ink}" stop-opacity=".015"/></linearGradient></defs>
      <path d="M8 9H327M8 43H327M8 78H327M8 9V78M95 9V78M181 9V78M267 9V78M326 9V78" stroke="#7186a1" stroke-opacity=".32" stroke-dasharray="2 3" fill="none"/>
      <path d="${path}V78H8Z" fill="url(#${id})"/><path d="${path}" fill="none" stroke="${ink}" stroke-width="2.3" stroke-linejoin="round"/>
      ${old ? '' : '<path d="M267 20 326 9" stroke="#e9473f" stroke-width="2.2" stroke-dasharray="4 3"/><circle cx="267" cy="20" r="4.7" fill="#e9473f" stroke="white" stroke-width="2"/>'}
      <g font-size="${width < 300 ? 13 : 11}" fill="#536579"><text x="7" y="96">${old ? '6h50' : '8h30'}</text><text x="95" y="96" text-anchor="middle">${old ? '8h20' : '10h'}</text><text x="181" y="96" text-anchor="middle">${old ? '9h50' : '11h30'}</text><text x="267" y="96" text-anchor="middle">${old ? '11h20' : '12h58'}</text><text x="329" y="96" text-anchor="end">${old ? '' : '14h05'}</text></g>
    </svg>`
  }

  let sequence = 0
  window.concepts.native = function(screen, state) {
    const id = 'na-' + (++sequence)
    const old = state === 'stale'
    const wait = state === 'waiting'
    const status = old ? 'Codex · leitura antiga' : wait ? 'Mac respondeu' : '3 leituras confirmadas'
    const other = wait ? 'Aguarda API até 13h02' : 'Medido às 12h57'
    const forecast = old ? 'Sem previsão' : 'Limite estimado às 14h05'
    const receipt = old ? 'Medido às 11h20 · recebido às 12h58' : 'Medido às 12h58'
    const activity = old ? '5h · leitura antiga' : 'Janela de 5h'
    const desktop = () => `<div class="na-menu na-row">
      <svg width="16" height="18" viewBox="0 0 20 23" aria-hidden="true"><path fill="currentColor" d="M10 5c0-3 2-5 5-5 0 3-2 5-5 5ZM10 6.5C7 6 6 4.6 3 6.4-2 9 1 19 5 22c1.7 1 3-1 5-1s3 2 5 1q2-1.5 3.5-5.5c-4-1.5-5-7-.7-9-2-3-5-2.5-7.8-1Z"/></svg>
      <b>Finder</b><span>Arquivo</span><span>Editar</span><span>Visualizar</span><span>Ir</span><span>Janela</span><span>Ajuda</span>
      <span class="na-spacer"></span><span class="na-row na-extra">${mark('GPT',16)}${old ? '—' : '92%'}</span>${symbol('battery',22)}${symbol('wifi',18)}${symbol('sliders',17)}<b>Sáb. 12 de dez.　13:00</b></div>`
    function secondary(name, value, time) {
      return `<div class="na-row na-provider">${mark(name,27)}<div class="na-spacer">${line(`<b>${name}</b>`, '<span class="na-mini">Semanal</span>')}${note(time)}</div>${ring(value,49)}</div>`
    }
    const shortWindow = () => `<div>${line('<b>Janela de 5h</b><span class="na-mini na-spacer">Renova às 15h</span>', `<b class="${old ? 'na-weak' : ''}">78%</b>`)}${meter(78,old)}</div>`
    function usage() {
      return `${desktop()}<div class="na-pop na-glass">
        <div class="na-row na-head">${brand}<div class="na-spacer"><b>Tokenroom</b>${note(status)}</div>${tool('phone')}${tool('refresh',true)}</div>
        <div class="na-sheet na-primary">
          ${line(`<span class="na-row">${mark('GPT',23)}<strong>Codex</strong><span class="na-mini">OpenAI</span></span>`,`<span class="na-mini" ${old ? '' : 'data-pin="2"'}>${old ? 'Leitura antiga' : wait ? 'Confirmado · 12h58' : 'Medido às 12h58'}</span>`)}
          <div class="na-row na-focus"><div data-pin="1">${ring(92,88,old)}</div><div><b>Uso semanal</b><div class="na-est">${forecast}</div>${note('Renova amanhã')}</div></div>
          ${chart(id+'-mac',old,336,83)}
          ${old ? `<div data-pin="2">${note(receipt)}</div>` : ''}
          <div class="na-rule"></div>${shortWindow()}
        </div>
        <div class="na-sheet na-pair">${secondary('Claude',64,wait ? '12h57 · '+other : other)}${secondary('Cursor',32,wait ? 'Confirmado · 12h59' : 'Medido às 12h59')}</div>
        <div class="na-row na-footer">${['news','models','plans','settings'].map(k=>button(k,symbol(k,15)+routes[k])).join('')}</div>
      </div>`
    }
    function handset(content) {
      return `<div class="na-case"><div class="na-phone">
        <div class="na-row na-status"><b>13:00</b><span></span><div class="na-row">${symbol('wifi',14)}${symbol('battery',18)}</div></div>
        ${content}
        <div class="na-tabs na-row">${['usage','news','settings'].map(k=>button(k,symbol(k,18)+routes[k])).join('')}</div><div class="na-home"></div>
      </div></div>`
    }
    function phone() {
      const tiles = [['Claude',64,'12h57'],['Cursor',32,'12h59']].map(([name,value,time])=>
        `<div class="na-sheet na-tile"><div class="na-row">${mark(name,18)}<b>${name}</b></div>${ring(value,57)}<b>Semanal</b>${note('Medido às '+time)}</div>`).join('')
      return `<div class="na-duo na-row">${handset(`
        ${line('<b class="na-large">Uso</b>',tool('refresh'))}
        <div class="na-row na-sync">${symbol('mac',14)}${status}</div>
        <div class="na-sheet na-lead">
          ${line(`<b class="na-row">${mark('GPT',19)}Codex</b>`, '<span class="na-mini">OpenAI</span>')}
          <div class="na-row na-focus"><span data-pin="1">${ring(92,68,old)}</span><div><b>Uso semanal</b><div class="na-est">${old ? forecast : 'Limite às 14h05*'}</div>${note('Renova amanhã')}</div></div>
          ${shortWindow()}${note(old ? receipt : '*Estimativa · medido às 12h58')}
        </div>
        <b class="na-section">Outros planos</b><div class="na-row">${tiles}</div>
        <div class="na-caption">${wait ? 'Claude aguarda API até 13h02<br>Codex e Cursor confirmados' : old ? 'Codex sem atualização desde 11h20' : 'Do Mac via iCloud privado'}</div>
      `)}${handset(`
        ${line(`<b class="na-row na-detail">${mark('GPT',25)}Codex</b>`,tool('settings'))}
        <div class="na-sheet na-facts">
          ${ring(92,94,old)}
          <b>Uso semanal · 8% restantes</b>
          <div class="na-est">${forecast}</div>
          ${note('Renova amanhã')}
          <div class="na-rule"></div>${shortWindow()}
        </div>
        <b class="na-section">Uso semanal hoje</b>
        <div class="na-sheet na-history">${chart(id+'-phone',old,222,81)}<div data-pin="2">${note(receipt)}</div></div>
        ${button('glance',symbol('glance',15)+'Ver no Apple Watch','na-open',true)}
      `)}</div>`
    }
    function glance() {
      const row = (name,v,time) => `<div class="na-row na-watchrow">${ring(v,40,false,mark(name,20))}<div class="na-spacer"><b>${name}</b>${note(time)}</div><b>${v}%</b></div>`
      const widgetRow = (name,v,time) => `<div class="na-row na-widgetrow">${mark(name,23)}<div class="na-spacer">${line('<b>'+ (name==='GPT' ? 'Codex' : name)+'</b>',`<span class="na-mini">${time}</span>`)}${meter(v,name==='GPT' && old)}</div><b>${v}%</b></div>`
      return `<div class="na-watchgroup">
        <div class="na-band"></div><div class="na-watch"><div class="na-dial">
          ${line('<b>Uso semanal</b>','<b>13:00</b>','na-watchhead')}
          <div class="na-watchlead"><div class="na-row"><span data-pin="1">${ring(92,62,old)}</span><div><b class="na-row">${mark('GPT',17)}Codex</b>${note(old ? 'Antiga · 11h20' : 'Renova amanhã')}</div></div>
          <div class="na-watchtime">${forecast}</div></div>
          ${row('Claude',64,wait ? 'API até 13h02' : '12h57')}${row('Cursor',32,'12h59')}
        </div></div>
        <div class="na-complication na-row">${ring(92,51,old,mark('GPT',27))}<div><b>Codex · 92%</b>${note(old ? 'Antiga · 11h20' : 'Semanal · 12h58')}</div></div>
      </div>
      <div class="na-stack">
        <div class="na-island na-row">${mark('GPT',23)}<span></span>${old ? symbol('clock',18) : ring(78,25)}${old ? '11h20' : '78%'}</div>
        <div class="na-live na-glass">
          ${line(`<b class="na-row">${mark('GPT',25)}Codex</b>`,`<span>${activity}</span>`)}
          ${line('<b>78% usados</b>','<span>Renova às 15h</span>','na-livevalue')}${meter(78,old)}
          <div data-pin="2">${note(receipt)}</div>
        </div>
        <div class="na-widget na-glass">
          ${line(`<b class="na-row">${brand}Uso semanal</b>`,tool('refresh',true))}
          ${widgetRow('GPT',92,old ? 'Antiga · 11h20' : '12h58')}${widgetRow('Claude',64,wait ? '12h57 · API até 13h02' : '12h57')}${widgetRow('Cursor',32,'12h59')}
          ${note(wait ? 'Mac respondeu · Codex e Cursor confirmados' : status)}
        </div>
        ${button('phone',symbol('phone',15)+'Abrir no iPhone','na-return')}
      </div>`
    }
    function rail() {
      const nav = list => list.map(k=>button(k,symbol(k,18)+routes[k],k === screen ? 'na-selected' : '')).join('')
      return `<div class="na-rail">
        <div class="na-traffic"><i></i><i></i><i></i></div>
        <div class="na-row na-app">${brand}Tokenroom</div>
        ${nav(['usage','plans','settings'])}
        <b>Descobrir</b>${nav(['news','models','skills'])}
        <b>Dispositivos</b>${nav(['phone','glance'])}
        <div class="na-spacer"></div>
        <div class="na-health"><div class="na-row">${symbol('mac',16)}<b>Mac · 13h00</b></div>
        ${note(wait ? 'Mac respondeu<br>Claude · API até 13h02' : old ? 'Codex · leitura antiga<br>Medido às 11h20' : '3 leituras confirmadas')}</div>
      </div>`
    }
    function news() {
      const entries = [
        ['news','ChatGPT','13 fev 2026','GPT-4o saiu do seletor de modelos.'],
        ['code','API · gpt-4o','Fora do aviso','A retirada no ChatGPT não define o prazo deste ID na API.'],
        ['clock','API · chatgpt-4o-latest','17 fev 2026','A OpenAI publicou um aviso separado para esse alias.']
      ]
      return `<div class="na-story">
        <div class="na-cover">${sky(id+'-art')}<div>${mark('GPT',70)}</div></div>
        <div class="na-storytext"><b class="na-row">${mark('GPT',20)}OpenAI · Comunicado oficial</b>
          ${title('GPT-4o saiu do ChatGPT')}
          ${note('13 de fevereiro de 2026')}</div>
      </div>
      ${sub('O que mudou em cada canal')}
      <div class="na-sheet na-list" data-pin="2">${entries.map(([key,name,date,desc])=>`
        <div class="na-row na-event"><span class="na-tint">${symbol(key,19)}</span><div class="na-spacer">${line(`<b>${name}</b>`,`<span class="na-mini">${date}</span>`)}${note(desc)}</div></div>`).join('')}</div>
      ${line('<div><b>Revisão de 100 telas</b>'+note('Tarefa salva · requer entrada de imagem')+'</div>',link('models','Comparar modelos'),'na-tail')}`
    }
    function models() {
      const list = [['GPT','GPT-5 mini',2.8],['GPT','GPT-4.1 mini',3.84],['Claude','Sonnet 4.5',30]]
      return `${title('Revisão de 100 telas')}
        ${note('100 execuções com imagem · estimativa em dólar americano')}
        <div class="na-row na-inputs">${[['photo','Imagem','Obrigatória'],['code','Entrada por execução','80 mil tokens'],['next','Saída por execução','4 mil tokens']].map(([key,label,val])=>`<div class="na-row">${symbol(key,21)}<div>${note(label)}<b>${val}</b></div></div>`).join('')}</div>
        ${sub('Custo estimado para as 100 telas')}
        <div class="na-sheet na-list" data-pin="2">
          ${list.map(([name,model,price])=>`<div class="na-row na-price">${mark(name,24)}<b>${model}</b><div class="na-cost"><span style="width:${100*price/30}%"></span></div><strong>US$ ${price.toFixed(2).replace('.',',')}</strong></div>`).join('')}
          <div class="na-row na-price na-weak">${symbol('code',24)}<b>DeepSeek V3.2</b><div class="na-spacer">Sem entrada de imagem</div><b>Excluído</b></div>
        </div>
        ${note('Preços de catálogo do OpenRouter · 11 dez 2026. Acesso e qualidade não avaliados.')}
        ${line('<div><b>GPT-5 mini</b>'+note('Menor custo entre as opções com imagem')+'</div>',link('plans','Ver planos'),'na-tail')}`
    }
    function skills() {
      const items = [['swiftui-macos',16,24,'code','Interfaces em SwiftUI para macOS'],['apple-docs',17,144,'book','Consulta à documentação da Apple']]
      return `${title('Skills em alta')}${note('ClawHub · ranking de 24 horas · 11 dez 2026')}
        <div class="na-browser">
          <div class="na-picks">${items.map(([name,rank,count,key],i)=>`<label class="na-row">
            <input type="radio" name="${id}-pick" value="${i}" ${i ? '' : 'checked'}><span class="na-tint">${symbol(key,21)}</span>
            <span><b>${name}</b>${note('#'+rank+' · '+count+' instalações')}</span></label>`).join('')}
            <div class="na-advice">${symbol('pulse',18)}<b>Posição no ClawHub</b>${note('O ranking considera as últimas 24 horas. As instalações são acumuladas.')}</div>
          </div>
          <div class="na-sheet na-skill" data-pin="2">${items.map(([name,rank,count,key,desc])=>`<div class="na-inspect">
            <div class="na-art">${symbol(key,39)}</div><strong>${name}</strong>${note(desc)}
            <div class="na-row na-stats"><div><b>#${rank}</b>${note('Posição')}</div><div><b>${count}</b>${note('Instalações')}</div></div>
            ${line('<b>Compatibilidade</b>','<span>Desconhecida</span>')}
          </div>`).join('')}</div>
        </div>
        ${line('<div><b>Publicação da comunidade</b>'+note('Confira as permissões e o código antes de usar.')+'</div>',link('news','Ver notícias'),'na-tail')}`
    }
    function plans() {
      const items = [['Lume',24,true,true,false],['Vento',16,false,true,true],['Sal',12,false,false,true]]
      return `<div class="na-bill">
        ${note('Total mensal · planos fictícios')}${title('€52 <small>/ mês</small>')}
        <div class="na-row na-stripe">${items.map(([name,cost],i)=>`<span style="flex:${cost}" class="na-color${i}">${name} · €${cost}</span>`).join('')}</div>
      </div>
      ${sub('Cobertura dos planos')}
      <div class="na-sheet na-list na-matrix" data-pin="2">
        <div class="na-grid na-mini"><span>Plano</span><span>Código</span><span>Texto</span><span>Imagem</span><span>Mensal</span></div>
        ${items.map(([name,cost,...checks],i)=>`<div class="na-grid"><b class="na-row"><i class="na-color${i}"></i>${name}</b>${checks.map(ok=>ok ? `<span class="na-blue" aria-label="Incluído">${symbol('ok',18)}</span>` : '<span aria-label="Não incluído">—</span>').join('')}<b>€${cost}</b></div>`).join('')}
      </div>
      <div class="na-saving na-row"><div class="na-spacer"><b>Lume + Sal · €36/mês</b>${note('Menor total para as três tarefas. Sem Vento, você economizaria €16/mês.')}</div>${link('models','Ver tarefa')}</div>
      ${note('Simulação com valores manuais. Nenhuma assinatura será alterada.')}`
    }
    function settings() {
      const data = [
        ['GPT','Codex',receipt,old ? 'Leitura antiga' : 'Confirmado'],
        ['Claude','Claude','Medido às 12h57',wait ? other : 'Confirmado'],
        ['Cursor','Cursor','Medido às 12h59','Confirmado']
      ]
      return `${title('Provedores e iCloud')}${note('Diagnóstico das leituras deste Mac às 13h00')}
        ${sub('Provedores ativos')}
        <div class="na-sheet na-list" data-pin="2">${data.map(([key,name,detail,result])=>`<div class="na-row na-diagnosis">${mark(key,28)}<div class="na-spacer"><b>${name}</b>${note(detail)}</div><span class="na-row">${symbol(result==='Confirmado' ? 'ok' : 'clock',16)}${result}</span></div>`).join('')}</div>
        ${sub('Sincronização')}
        <div class="na-sheet na-list">
          ${line(`<b class="na-row">${symbol('cloud',20)}iCloud privado</b>`,`<span class="na-row">${symbol('lock',14)}Conta atual</span>`)}
          ${line(`<b class="na-row">${symbol('clock',19)}Intervalo de consulta</b>`,'<span>A cada 10 min</span>')}
        </div>
        ${line(`<div><b>${status}</b>${note(wait ? 'Codex e Cursor confirmados' : old ? 'A chegada pelo iCloud não atualiza a medição.' : 'A frequência de entrega depende do iCloud.')}</div>`,button('refresh',symbol('refresh',15)+'Atualizar uso','na-go',true),'na-tail')}`
    }
    const contents = {news,models,skills,plans,settings}
    const context = {
      news: ['archive','Arquivo'], models: ['photo','Tarefas salvas'], skills: ['skills','ClawHub'],
      plans: ['plans','Simulação'], settings: ['pulse','Diagnóstico']
    }
    function mac() {
      const [key,label] = context[screen]
      return `<div class="na-window na-glass">${rail()}<div class="na-pane">
        <div class="na-toolbar na-row"><b>${routes[screen]}</b><span class="na-row na-mini">${symbol(key,15)}${label}</span><div class="na-spacer"></div>${tool('refresh')}${screen !== 'settings' ? tool('settings') : tool('usage')}</div>
        <div class="na-body">${contents[screen]()}</div></div></div>`
    }
    const draw = {usage, phone, glance}[screen] || mac
    return `<div class="na-root na-${screen}-screen" lang="pt-BR"><style>${css}</style>${sky(id)}${draw()}</div>`
  }
  const css = `
.na-root{position:relative;isolation:isolate;width:880px;height:620px;display:grid;place-items:center;overflow:hidden;color:#192331;background:#cbe1fb;font:13px/1.26 -apple-system,BlinkMacSystemFont,"SF Pro Text",system-ui,sans-serif;letter-spacing:-.13px;font-variant-numeric:tabular-nums;text-align:left;color-scheme:light;--na-muted:#536171;--na-blue:#0968cc;--na-line:1px solid #253b571b;--na-shadow:0 12px 35px #0f256234,0 1px 5px #0c22542b,inset 0 1px #fff}
.na-root *{box-sizing:border-box}
.na-root b{font-weight:620}.na-root strong{font-weight:670;font-size:15px}
.na-root svg{display:block;flex:none}
.na-root button{appearance:none;cursor:pointer;margin:0;border:none;text-transform:none;font:inherit;letter-spacing:inherit;background:transparent;color:inherit;padding:0;box-shadow:none;border-radius:8px;white-space:nowrap;transition:background .15s,filter .15s}
.na-root button:hover{background:#5279a51c}.na-root button:active{filter:brightness(.91)}
.na-root button:focus-visible,.na-picks label:has(input:focus-visible){outline:3px solid #177bfc80;outline-offset:1px}
.na-root .na-row{display:flex;align-items:center;gap:8px}
.na-root .na-between{justify-content:space-between}
.na-spacer{flex:1;min-width:0}
.na-sky{position:absolute;inset:0;width:100%;height:100%;z-index:-1}
.na-glass{background:linear-gradient(140deg,#f6fbfff2,#eaf2ffd6 65%,#fbfcffdf);backdrop-filter:blur(29px) saturate(135%);-webkit-backdrop-filter:blur(29px) saturate(135%);border:1px solid #ffffffce;box-shadow:var(--na-shadow)}
.na-sheet{background:#ffffffec;box-shadow:0 1px 3px #26416a0b,0 0 0 1px #2538510a;border-radius:16px}
.na-root .na-note,.na-mini{font-size:11.5px;font-weight:450;line-height:1.3;color:var(--na-muted)}
.na-root .na-note{margin-top:3px}
.na-root .na-weak{color:#626d7d}
.na-root .na-blue,.na-tint{color:var(--na-blue)}
.na-root .na-tool{width:30px;height:30px;justify-content:center;border-radius:50%;box-shadow:0 1px 3px #374c6c1a,0 0 0 1px #62768f15;background:#ffffffa8}
.na-root .na-tool:hover,.na-root .na-return:hover,.na-root .na-open:hover{background:#fff}
.na-mark,.na-brand{display:inline-grid;place-items:center;position:relative;flex:none;vertical-align:middle;border-radius:24%;background:white;box-shadow:0 .6px 2px #24385c23,0 0 0 .6px #24385c17}
.na-root .na-mark img{display:block;object-fit:contain;width:100%;height:100%;border-radius:inherit;margin:0}
.na-brand{width:30px;height:30px;background:linear-gradient(#ffbd65,#fc801e 53%,#e45c0e);box-shadow:inset 0 1px 2px #fff9,inset 0 -2px 4px #a5311166,0 2px 4px #bc6e2629}
.na-brand:before,.na-brand:after{content:"";position:absolute;background:white;border-radius:8px}
.na-brand:before{width:65%;height:15%;top:23%}.na-brand:after{width:16%;height:34%;top:45%}
.na-ring{display:grid;place-items:center;position:relative;flex:none;font-weight:610;letter-spacing:-.04em}
.na-ring svg{position:absolute;inset:0}.na-ring small{font-size:.6em;margin-left:.05em}
.na-meter{height:7px;position:relative;border-radius:6px;margin-top:6px;background:#54657b1a}
.na-meter span{display:block;height:100%;border-radius:inherit;box-shadow:inset 13px 0 10px -8px #ffffff38}
.na-meter i{position:absolute;top:-2px;bottom:-2px;left:60%;width:1.5px;background:#283341b8;box-shadow:0 0 0 1px #fff}
.na-chart{width:100%;display:block}
.na-rule{height:0;border-top:var(--na-line);margin:10px 0}
.na-root .na-menu{position:absolute;top:0;left:0;right:0;height:32px;padding:0 18px;gap:17px;background:#f4faff9e;color:#132136;box-shadow:0 1px 0 #2847781f;font-size:13px;font-weight:500;white-space:nowrap}
.na-root .na-extra{width:69px;height:26px;border-radius:6px;background:#4054792b;justify-content:center;font-weight:640;gap:5px}
.na-extra .na-mark{background:none;box-shadow:none}
.na-pop{position:absolute;right:119px;top:43px;width:384px;padding:0 12px;border-radius:24px}
.na-pop:before{content:"";position:absolute;width:18px;height:18px;left:175px;top:-9px;transform:rotate(45deg);background:#f1f8ff;border-radius:4px 0 0;border:1px solid white;border-width:1px 0 0 1px;z-index:-1}
.na-root .na-head{height:58px;padding:0 5px;gap:10px}
.na-head b{font-size:16px;letter-spacing:-.5px}.na-head .na-note{margin:0}
.na-primary{padding:14px}
.na-root .na-focus{gap:16px;margin:10px 0 5px}
.na-est{font-size:16px;font-weight:650;letter-spacing:-.4px;margin-top:3px}
.na-pair{margin-top:10px;padding:0 14px}
.na-root .na-provider{height:63px;gap:12px}
.na-provider+.na-provider{border-top:var(--na-line)}
.na-provider b{font-size:14px}
.na-root .na-footer{height:45px;gap:0;justify-content:space-between}
.na-root .na-footer button{font-weight:500;padding:7px 5px;gap:5px;font-size:12px}
.na-root .na-duo{gap:58px}
.na-case,.na-watch{position:relative;background:linear-gradient(115deg,#798899,#e1ebf8 9%,#758194 22%,#eaf3ff 45%,#8392a5 72%,#edf6ff 90%,#576170);padding:3px;box-shadow:0 24px 40px -13px #12205673,0 3px 6px #151e4659,inset 0 0 0 1px #1d273b80,inset 0 0 2px 2px white}
.na-case{height:586px;width:282px;border-radius:44px}
.na-case:before,.na-case:after{content:"";position:absolute;top:120px;width:3px;height:38px;left:-2px;background:#8b98a9;border-radius:2px;box-shadow:0 47px #8b98a9}
.na-case:after{top:160px;left:auto;right:-2px;height:60px;box-shadow:none}
.na-phone{height:100%;background:linear-gradient(#e9f2ff,#f3f4f9 52%,#e7ebf5);border:7px solid #0a0b0f;border-radius:41px;padding:0 12px;position:relative;font-size:11px}
.na-phone .na-status{height:37px;justify-content:space-between;padding:0 7px 0 12px}
.na-status b{font-size:11.5px}.na-phone .na-status .na-row{gap:4px}
.na-status>span{width:79px;height:21px;border-radius:40px;background:#07080a;position:absolute;left:50%;transform:translateX(-50%);top:7px}
.na-status>span:after{content:"";position:absolute;right:7px;top:7px;border-radius:50%;width:7px;height:7px;background:radial-gradient(#30365e,#080e18)}
.na-large{font-size:26px;letter-spacing:-1px}.na-phone .na-detail{font-size:18px;letter-spacing:-.6px}
.na-phone .na-note,.na-phone .na-mini{font-size:10px}
.na-phone .na-sync{gap:5px;color:var(--na-muted);margin:4px 0 10px}
.na-phone .na-lead,.na-facts{padding:13px}
.na-phone .na-focus{gap:10px;margin:8px 0 10px}
.na-phone .na-est{font-size:13px;letter-spacing:-.25px}
.na-lead>.na-note{margin-top:9px}
.na-section{font-size:14px;letter-spacing:-.25px;display:block;margin:11px 0 6px 3px}
.na-tile{padding:10px;flex:1;text-align:center}
.na-tile .na-ring{margin:6px auto 4px}.na-tile .na-row{gap:5px;justify-content:center}
.na-caption{font-size:10.5px;text-align:center;color:#506077;line-height:1.4;margin-top:10px}
.na-facts{text-align:center;margin-top:10px}.na-facts .na-rule{margin:8px 0}
.na-facts .na-ring{margin:0 auto 6px}
.na-history{padding:8px;text-align:center}
.na-phone .na-open,.na-root .na-return{margin:11px auto 0;padding:8px 14px;justify-content:center;border-radius:20px;color:var(--na-blue);font-weight:600;background:#ffffffdf;box-shadow:0 1px 3px #29466c16}
.na-phone .na-tabs{position:absolute;bottom:15px;width:216px;left:50%;transform:translateX(-50%);padding:4px;background:#ffffffdf;border:1px solid white;box-shadow:0 4px 16px #2c436921,inset 0 -1px 3px #7f8ba026;border-radius:32px;gap:0}
.na-tabs button.na-row{font-size:9px;font-weight:600;flex:1;border-radius:24px;flex-direction:column;gap:2px;padding:5px 0}
.na-tabs button:first-child{background:#e2edff;color:#0869d9}
.na-home{position:absolute;bottom:5px;height:3.5px;width:86px;background:#111;border-radius:8px;left:50%;transform:translateX(-50%)}
.na-watchgroup,.na-stack{position:absolute;display:flex;align-items:center;flex-direction:column}
.na-watchgroup{left:100px;top:39px;width:263px;height:542px;justify-content:center}
.na-band{position:absolute;top:0;width:166px;height:430px;border-radius:53px;box-shadow:0 12px 28px #1529714d,inset 0 -6px 12px #25396c66,inset 0 4px 5px #ffffff52;background:repeating-linear-gradient(45deg,#fff1 0 1px,transparent 1px 3px),repeating-linear-gradient(-45deg,#00114618 0 1px,transparent 1px 4px),linear-gradient(90deg,#39598e,#7b9cc9 22%,#557aad 75%,#2d4a7b)}
.na-watch{border-radius:68px;width:254px;height:301px;padding:8px;position:absolute;top:64px}
.na-watch:before,.na-watch:after{content:"";position:absolute;right:-9px;top:67px;width:10px;height:47px;border-radius:2px 7px 7px 2px;background:repeating-linear-gradient(#657284 0 1px,#c7d1dc 1px 2px);box-shadow:inset -2px 0 2px #414956,0 2px 3px #15287159}
.na-watch:after{width:5px;right:-4px;top:173px;height:68px;background:#9aaac0}
.na-dial,.na-complication,.na-island{background:#07080a;color:#fff}
.na-dial{height:100%;border-radius:61px;padding:17px 13px;box-shadow:inset 0 0 4px 1px #70859a}
.na-watchhead{padding:1px 14px 8px}
.na-watchlead,.na-watchrow{background:#222328;border-radius:22px;padding:7px 11px;margin-bottom:5px}
.na-watchrow{padding:5px 10px}
.na-dial .na-note,.na-complication .na-note{color:#c3c6cd;font-size:11px}
.na-watchtime{font-size:12.5px;text-align:center;margin-top:4px;font-weight:570}
.na-complication{position:absolute;bottom:4px;padding:12px 23px;border-radius:30px;box-shadow:var(--na-shadow)}
.na-stack{width:354px;right:100px;top:49px;gap:24px}
.na-island{border-radius:60px;padding:10px 15px;box-shadow:0 6px 14px #25377929;font-size:15px;font-weight:600}
.na-island>span:nth-child(2){width:66px}
.na-live,.na-widget{width:100%;border-radius:30px;padding:18px 22px}
.na-livevalue{margin:14px 0 10px}.na-livevalue b{font-size:22px;letter-spacing:-.6px}
.na-live .na-note,.na-widget>.na-note{margin-top:12px}
.na-widget .na-brand{width:23px;height:23px}
.na-widgetrow{margin-top:15px}.na-widgetrow>b{min-width:38px;text-align:right;font-size:16px}
.na-stack .na-return{margin:0;color:#123664}
.na-window{width:818px;height:560px;border-radius:23px;display:grid;grid-template-columns:173px 1fr;background:linear-gradient(134deg,#f9fcffdb,#cde4ffb3 58%,#e0eaffa3);box-shadow:0 20px 46px #0f25623b,0 3px 7px #0c225433}
.na-rail{padding:0 10px 14px;display:flex;flex-direction:column}
.na-traffic{height:48px;display:flex;gap:8px;align-items:center;padding-left:9px}
.na-traffic i{width:12px;height:12px;border-radius:50%;background:#ff5e57;box-shadow:inset 0 0 0 1px #0001}
.na-traffic i:nth-child(2){background:#ffbd2f}.na-traffic i:nth-child(3){background:#29ca42}
.na-app{padding:5px 8px 17px;font-size:16px;letter-spacing:-.4px;font-weight:650}
.na-app .na-brand{width:26px;height:26px}
.na-rail button{height:35px;padding:0 10px;font-weight:510;border-radius:10px;gap:10px}
.na-rail button svg{color:#156ed2}
.na-rail .na-selected,.na-rail .na-selected:hover{background:#187cf3;color:white;box-shadow:inset 0 1px 0 #ffffff35,0 2px 6px #317edf26}
.na-rail .na-selected svg{color:white}
.na-rail>b{font-size:11.5px;color:#51647b;margin:17px 0 4px 11px}
.na-health{margin:0 8px;padding:11px 0 0;border-top:var(--na-line);font-size:12px}
.na-health .na-note{font-size:11px;line-height:1.45}
.na-pane{background:linear-gradient(130deg,#fffffffa,#f6f8fcf7);border-radius:18px;margin:4px 4px 4px 0;box-shadow:-1px 0 4px #2542670c;min-width:0}
.na-root .na-toolbar{padding:0 18px 0 23px;height:54px;border-bottom:var(--na-line)}
.na-toolbar>b{font-size:15px;letter-spacing:-.25px}
.na-toolbar .na-mini{margin-left:5px;padding-left:12px;border-left:var(--na-line);gap:5px}
.na-body{padding:21px 24px 0}
.na-title{font-size:27px;font-weight:710;letter-spacing:-.95px;line-height:1.18}
.na-body>.na-note,.na-body .na-note{font-size:12px;line-height:1.4}
.na-sub{font-size:16px;letter-spacing:-.38px;font-weight:640;margin:20px 0 10px}
.na-body .na-sheet{border:var(--na-line);border-radius:14px;box-shadow:0 2px 4px #142c4d04}
.na-list{padding:0 15px}
.na-list>div+div{border-top:var(--na-line)}
.na-body .na-tail{margin-top:20px}
.na-tail b,.na-saving b{font-size:14px;letter-spacing:-.25px}
.na-root .na-go{padding:8px 14px;background:linear-gradient(#2489ff,#076be2);color:white;font-weight:570;border-radius:18px;box-shadow:0 1px 3px #085dd739,inset 0 0 0 .5px #0d58c64d}
.na-root .na-go:hover{filter:brightness(.93)}
.na-story{height:141px;position:relative;background:linear-gradient(120deg,#f2f8ff,#dcf0ff);border-radius:16px;isolation:isolate;overflow:hidden}
.na-storytext{position:absolute;inset:23px 0 0 22px}
.na-storytext .na-title{margin:14px 0 5px}
.na-cover{width:242px;height:100%;position:absolute;right:0;isolation:isolate;display:grid;place-items:center;mask-image:linear-gradient(90deg,transparent,#000 45%);-webkit-mask-image:linear-gradient(90deg,transparent,#000 45%)}
.na-cover>div{transform:translateX(26px) rotate(10deg);padding:10px;border:1px solid #fffa;border-radius:24px;background:#ffffff65;box-shadow:0 16px 21px #1c49b85e,0 3px 5px #17386e30,inset 0 1px 1px white}
.na-cover .na-mark{box-shadow:0 5px 9px #0c26642e}
.na-root .na-event{height:65px;gap:13px}
.na-tint{display:grid;place-items:center;flex:none;width:35px;height:35px;border-radius:10px;background:#e9f2ff}
.na-root .na-inputs{border:var(--na-line);border-radius:14px;background:#edf5ff;margin-top:18px;padding:15px;justify-content:space-between}
.na-inputs>div{flex:1;justify-content:center;gap:10px}
.na-inputs>div+div{border-left:var(--na-line)}
.na-inputs .na-note{margin:0 0 3px;font-size:11.5px}
.na-inputs svg{color:var(--na-blue)}
.na-root .na-price{height:48px;gap:10px}
.na-price>b:first-of-type{width:116px}.na-price>b:last-child,.na-price>strong{width:94px;text-align:right;font-size:13px}
.na-cost{flex:1;background:#eef2f8;border-radius:7px;height:12px}
.na-cost span{display:block;height:100%;border-radius:7px;background:linear-gradient(90deg,#61abff,#2583f7)}
.na-price:nth-child(2) .na-cost span{background:#619ae6}.na-price:nth-child(3) .na-cost span{background:#94b6e4}
.na-models-screen .na-list+.na-note,.na-plans-screen .na-body>.na-note{font-size:11.5px;margin-top:10px}
.na-browser{display:grid;grid-template-columns:220px 1fr;gap:18px;margin-top:24px;height:290px}
.na-picks label{padding:15px 11px;position:relative;border-radius:13px;cursor:pointer;margin-bottom:6px;border:1px solid transparent}
.na-picks label:hover{background:#e8effb}.na-picks label:has(input:checked){background:#e0eeff;border-color:#207beb30}
.na-picks .na-tint{background:white;box-shadow:0 2px 4px #3459881c}
.na-picks input{position:absolute;opacity:0;width:1px;height:1px}
.na-browser:has(input[value="0"]:checked) .na-inspect:last-child,.na-browser:has(input[value="1"]:checked) .na-inspect:first-child{display:none}
.na-advice{margin:21px 10px 0;padding-top:16px;border-top:var(--na-line)}
.na-advice svg{color:var(--na-blue);margin-bottom:6px}
.na-inspect{padding:20px;text-align:center}
.na-art{display:grid;place-items:center;width:68px;height:68px;margin:0 auto 13px;border-radius:18px;background:linear-gradient(142deg,#80d9ff,#1684ff 56%,#5865d3);box-shadow:inset 0 1px 3px white,0 5px 12px #0767d736;color:white}
.na-inspect:last-child .na-art{background:linear-gradient(142deg,#8ecafd,#7454db)}
.na-inspect strong{font-size:19px;letter-spacing:-.55px}
.na-stats{margin:19px 0 13px;border-top:var(--na-line);border-bottom:var(--na-line);padding:13px 0}
.na-stats>div{flex:1}.na-stats>div+div{border-left:var(--na-line)}.na-stats b{font-size:19px}
.na-bill{border-radius:15px;padding:14px 19px 17px;background:#eaf3ff}
.na-bill .na-title{font-size:32px;margin:2px 0 11px}
.na-bill small{font-size:15px;color:var(--na-muted);letter-spacing:-.3px;font-weight:500}
.na-root .na-stripe{gap:3px}
.na-stripe span{border-radius:5px;text-align:center;padding:8px 0;color:white;font-size:12px;font-weight:630}
.na-stripe span:first-child{border-radius:10px 5px 5px 10px}.na-stripe span:last-child{border-radius:5px 10px 10px 5px}
.na-color0{background:#1176e1}.na-color1{background:#6664cf}.na-color2{background:#16847f}
.na-grid{display:grid;align-items:center;height:41px;grid-template-columns:1.2fr 1fr 1fr 1fr .8fr;text-align:center}
.na-grid.na-mini{height:32px}
.na-grid>span:first-child{text-align:left}.na-grid>:last-child{text-align:right}
.na-grid svg{margin:auto}.na-grid i{width:10px;height:10px;border-radius:3px}
.na-root .na-saving{margin:17px 0 0;padding:13px 16px;border-radius:13px;background:#eaf3ff;gap:14px}
.na-settings-screen .na-list>div{height:43px}.na-settings-screen .na-list>.na-diagnosis{height:55px;gap:12px}
.na-diagnosis>span:last-child,.na-settings-screen .na-list .na-between>span{font-size:12px;color:var(--na-muted)}
.na-diagnosis svg,.na-settings-screen .na-list b svg{color:var(--na-blue)}
`
}
