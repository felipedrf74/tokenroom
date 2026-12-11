{
  const repeat = (count, draw) => Array.from({ length: count }, (_, i) => draw(i)).join('')
  const ink = '#232622', paper = '#fff9eb', red = '#ed4824'
  const svg = (box, contents, cls = '') => `<svg aria-hidden="true" class="ti-${cls || 'drawing'}" viewBox="${box}" fill="none" xmlns="http://www.w3.org/2000/svg">${contents}</svg>`
  const paths = {
    usage: 'M3 19V9m6 10V4m6 15v-7m6 7V7',
    news: 'M5 5h16v13a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2V8h2m1-3v12M10 9h7m-7 4h7m-7 3h4',
    models: 'M12 3 2 8l10 5 10-5zM2 12l10 5 10-5M2 16l10 5 10-5',
    skills: 'M10 3Q10 11 2 12q8 1 8 9 1-8 8-9-7-1-8-9ZM19 2v6m-3-3h6',
    plans: 'M3 7l14-4v4M3 7h17v13H3zM20 11h-6v5h6m-3-2.5h.2',
    settings: 'M3 6h3m5 0h10M3 12h10m5 0h3M3 18h4m5 0h9M6 6a2.5 2.5 0 1 0 5 0 2.5 2.5 0 1 0-5 0M13 12a2.5 2.5 0 1 0 5 0 2.5 2.5 0 1 0-5 0M7 18a2.5 2.5 0 1 0 5 0 2.5 2.5 0 1 0-5 0',
    refresh: 'M20 10a8.2 8.2 0 1 0-.8 7M20 4v6h-6',
    arrow: 'M3 12h17m-6-6 6 6-6 6',
    check: 'M4 13l5 5L20 6',
    clock: 'M21 12a9 9 0 1 1-18 0 9 9 0 0 1 18 0M12 7v5l3 2',
    cloud: 'M6 18a4.5 4.5 0 0 1 0-9 6.2 6.2 0 0 1 12 1 4 4 0 0 1 0 8Z',
    wifi: 'M2 8q10-8 20 0M5 12q7-6 14 0M8 16q4-3 8 0M12 19h.1',
    battery: 'M2 7h18v10H2zM23 11v2M5 10h11v4H5zM5 12h11',
    search: 'M16 16l5 5M18 10.5A7.5 7.5 0 1 1 3 10.5a7.5 7.5 0 1 1 15 0',
    x: 'M6 6l12 12M6 18 18 6'
  }
  const glyph = name => svg('0 0 24 24', `<path d="${paths[name]}" stroke="currentColor" stroke-width="1.85" stroke-linecap="round" stroke-linejoin="round"/>`, 'glyph')
  const brand = svg('0 0 30 25', `<g fill="currentColor"><path d="M1 17a14 14 0 0 1 28 0zM1 19h28v2H1zm6 4h16v1H7z"/></g><path d="m6 9 8 4 9-8-8 11z" fill="${paper}"/>`, 'brand')
  const wordmark = `<span class="ti-word">${brand}Tokenroom</span>`
  const nav = { usage: 'Uso', news: 'Notícias', models: 'Modelos', skills: 'Skills', plans: 'Planos', settings: 'Ajustes' }
  const menu = active => `<nav class="ti-nav" aria-label="Tokenroom">${Object.entries(nav).map(([key, title]) =>
    `<button type="button" data-screen="${key}" ${key === active ? 'aria-current="page"' : ''}>${glyph(key)}${title}</button>`).join('')}</nav>`
  const button = (target, label, cls = 'cta', pin = false) => `<button type="button" class="ti-${cls}" ${target === 'refresh' ? 'data-action="refresh"' : `data-screen="${target}"`} ${pin ? 'data-pin="3"' : ''}>${label}${glyph(target === 'refresh' ? 'refresh' : 'arrow')}</button>`
  const refresh = '<button type="button" class="ti-refresh" data-action="refresh" aria-label="Atualizar leituras">' + glyph('refresh') + '</button>'
  const provider = (key, name) => `<span class="ti-provider">${typeof icon === 'function' ? icon(key) : ''}${name}</span>`

  function swift(x, y, scale, angle = 0, color = ink) {
    return `<g transform="translate(${x} ${y}) rotate(${angle}) scale(${scale})" fill="${color}">
      <path d="M-8 2Q-22-17-62-23-33-24-5-10L4-6Q14-19 42-26 20-16 13-4L25-2 15 0Q9 7-5 6L-23 18l9-13-19 4Z"/>
      <path d="M-44-20Q-19-14-6-3L-13-6ZM2-3 28-20 11-6Z" fill="${paper}"/>
    </g>`
  }

  function landscape(mirror = false) {
    const hill = (base, rise, color, line, offset) => {
      const curve = repeat(46, i => {
        const y = base + rise * i / 45 + 17 * Math.sin(i / 3.75 + offset) + 6 * Math.cos(i * .83 + offset) + 3 * Math.sin(i * 2.6)
        return `${i ? 'L' : 'M'}${i * 20 - 10} ${y.toFixed(1)}`
      })
      return `<path fill="${color}" d="${curve}V900H-10Z"/><g stroke="${line}" stroke-width="1.05" opacity=".47">${repeat(27, i => `<path d="${curve}" transform="translate(0 ${4 + i * 4 + .12 * i * i})"/>`)}</g>`
    }
    const pine = (x, y, h, color) => `<g transform="translate(${x} ${y}) scale(${h / 100})" fill="${color}"><path d="M-1 0 0-100 1 0Z"/>${repeat(17, i => {
      const a = i * 4.9 - 98, w = 2 + i * .72 + 2 * Math.sin(i * 5 + x)
      return `<path d="M0 ${a}l${w} ${w * .9} -${w * .54} -2 3 4L0 ${a + 9}l-${w} 4 4-5 -6 2Z"/>`
    })}</g>`
    return svg('0 0 880 620', `<g ${mirror ? 'transform="translate(880 0) scale(-1 1)"' : ''}>
      <rect width="880" height="620" fill="#ecdfc5"/>
      <circle cx="210" cy="210" r="115" fill="${red}"/>
      <g fill="#f8ebd0">${repeat(14, i => `<ellipse cx="${i % 3 ? 70 + 7 * i : 386}" cy="${193 + i * 8}" rx="${55 + Math.cos(i * 5) * 47}" ry="${i % 4 ? .8 : 2.3}"/>`)}</g>
      ${swift(201, 168, .98, -10)}${swift(299, 127, .46, -23)}${swift(337, 160, .28, 5)}
      ${hill(309, -128, '#d7bc94', '#f4e3bf', 4)}
      ${hill(256, 150, '#b68058', '#e7bf8e', -1)}
      ${hill(405, -130, '#666d5f', '#d2bb92', 1)}
      <path fill="#f3deb5" d="M0 431Q224 418 449 363L880 437V620H0Z"/>
      <g stroke="#b88d69">${repeat(34, i => `<path d="M${145 + 113 * Math.sin(i * 9)} ${430 + i * 5}h${64 + (i % 7) * 30}"/>`)}</g>
      ${hill(352, 278, '#384841', '#89917a', -.8)}
      ${repeat(48, i => pine(i * 9, 428 + i * 3.9 + 12 * Math.cos(i), 42 + (i * 73 % 110), '#263832'))}
      ${hill(515, 57, '#202d29', '#536254', 4)}
      ${pine(58, 572, 281, '#1b2926')}${pine(122, 584, 193, '#1b2926')}${pine(872, 595, 265, '#1b2926')}
    </g>`, 'scene')
  }

  function plate(subject) {
    const water = `<g stroke="${ink}">${repeat(12, i => `<path stroke-width="${i % 3 ? 1 : 2.5}" d="M${16 + (i * 19) % 46} ${133 + i * 2.8}q68 -2 ${169 + 23 * Math.sin(i)} 0"/>`)}</g>`
    const sun = `<circle cx="149" cy="76" r="66" fill="${red}"/>`
    const sail = `<path fill="${ink}" d="M38 113q92 10 183-11l-25 24-120 4zM136 7h2v110h-2zM132 13Q68 48 57 108l75-3z"/>
      <path fill="${paper}" stroke="${ink}" stroke-width="1.6" d="M140 17q19 48 66 80l-65 9q21-29-1-89Z"/>
      <g stroke="${paper}" stroke-width=".9">${repeat(16, i => `<path d="M${72 + 3.7 * i} 102Q${80 + 3 * i} 65 130 21"/>`)}</g>
      ${swift(52, 48, .47, -17)}${swift(73, 24, .24, 6)}${water}`
    const prism = `<path fill="${ink}" d="m137 12 90 125-174-7z"/>
      <path fill="${paper}" stroke="${ink}" stroke-width="2" d="M137 12 106 144 53 130Z"/>
      <g stroke="${paper}">${repeat(20, i => `<path d="M137 18  ${111 + i * 5.6} 135"/>`)}</g>
      <path stroke="${ink}" stroke-width="2.5" d="M12 56 93 86l56-3 96-36M149 83l103-3M149 83l97 24"/>
      <path stroke="${paper}" stroke-width="2" d="M119 85 149 83l32-12m-32 12 39-1m-39 1 49 12"/>
      <circle cx="25" cy="61" r="9" fill="${ink}"/>`
    const plant = `<path d="M88 166Q112 69 189 14M91 158Q103 81 60 49M97 146Q150 92 218 96" stroke="${ink}" stroke-width="3"/>
      ${[[105,119,215,1],[124,84,-101,.93],[149,53,-16,1.05],[168,32,-53,.67],[132,117,12,.94],[166,104,-34,.9],[92,105,203,.74],[80,73,239,.86],[111,103,-13,.69]].map(([x,y,a,s]) => `<g transform="translate(${x} ${y}) rotate(${a}) scale(${s})">
        <path d="M0 0Q20-37 75-9 42 17 0 0Z" fill="${ink}"/><path stroke="${paper}" d="M3-1Q33-10 67-9${repeat(8, i => `M${9+i*6} ${-2-i}l9 -9`)}"/></g>`).join('')}`
    const bridge = `<path fill="${ink}" fill-rule="evenodd" d="M15 68Q134 48 251 69v61H15ZM51 130a25 39 0 0 1 50 0Zm57 0a25 42 0 0 1 50 0Zm57 0a25 39 0 0 1 50 0Z"/>
      <path stroke="${ink}" d="M15 63Q134 43 251 64${repeat(25, i => `M${16 + 9.7 * i} ${57 + .07 * (12 - i) ** 2}v-8`)}"/>
      <path stroke="${paper}" d="M16 74Q133 54 249 75M47 130a29 44 0 0 1 58 0 29 47 0 0 1 57 0 29 44 0 0 1 57 0"/>
      ${water}${swift(70, 27, .49, -10)}`
    const tower = `<path fill="${ink}" d="M38 132 82 110 157 114 205 132ZM97 120l7-80h26l11 80ZM98 42v-4h39v4zM99 24l17-14 20 14z"/>
      <path fill="${paper}" d="M106 47h14l4 68h-25ZM33 15l78 12v8L21 48Z"/>
      <path stroke="${ink}" stroke-width="2" d="M105 23v17m24-17v17m-13-18v17m0-35v8M103 68l24-11m-27 39 30-13"/>
      ${swift(193, 57, .41, 12)}${swift(221, 39, .23, -10)}${water}`
    const flight = `<g stroke="${ink}">${repeat(12, i => `<path stroke-width="${i % 4 ? .8 : 1.8}" d="M${30 + 8 * Math.cos(i)} ${112+i*4}Q107 ${139 + i*4} 229 ${92+i*5}"/>`)}</g>
      ${swift(139, 75, 1.99, -13)}${swift(208, 29, .45, -8)}${swift(67, 25, .28, 8)}`
    return svg('0 0 266 170', sun + ({ news:sail, models:prism, skills:plant, plans:bridge, settings:tower }[subject] || flight), 'plate')
  }

  function readings(state) {
    const stale = state === 'stale', waiting = state === 'waiting'
    return {
      stale, waiting,
      measured: stale ? '11h20' : '12h58',
      title: stale ? 'Leitura antiga' : '14h05',
      forecast: stale ? 'Sem previsão' : 'Limite semanal estimado',
      status: waiting ? 'Mac respondeu · Claude aguarda API até 13h02' : stale ? 'Codex · Medido às 11h20, recebido às 12h58' : 'Mac sincronizado · 3 fontes confirmadas',
      detail: waiting ? 'Codex e Cursor confirmados' : stale ? 'Claude e Cursor confirmados' : 'iCloud privado',
      mark: glyph(stale || waiting ? 'clock' : 'check')
    }
  }
  const meter = (value, muted = false) => `<div class="ti-meter ${muted ? 'ti-muted' : ''}"><span style="width:${value}%"></span></div>`
  const kicker = text => `<div class="ti-kicker">${text}</div>`
  const rail = r => `<div class="ti-rail">${r.mark}<span>${r.status}</span><span class="ti-push">${r.detail}</span></div>`
  const statusBar = r => `<div class="ti-bar"><strong></strong><b>Finder</b>Arquivo<span>Editar</span><span>Visualizar</span><div class="ti-push"></div><span class="ti-item">${brand} ${r.stale ? "11h20" : "92%"}</span>${glyph('wifi')}${glyph('battery')}${glyph('search')}<b>13h00</b></div>`

  function digest(r, phone) {
    const others = [['Claude', 64, '12h57'], ['Cursor', 32, '12h59']]
    return `<div class="ti-digest">
      <div class="ti-head">${wordmark}<span class="ti-push">${phone ? '' : '13h00'}</span>${refresh}</div>
      <div class="ti-lead">
        ${plate('usage')}${kicker('Codex · OpenAI')}
        <div data-pin="1" class="ti-time ${r.stale ? 'ti-old' : ''}">${r.title}</div>
        <div class="ti-est">${r.forecast}</div>
      </div>
      <div class="ti-quota">
        <div class="ti-quotahead">${provider('GPT', 'Codex · Uso')}<span data-pin="2">Medido às ${r.measured}${r.stale ? ' · Antigo' : ''}</span></div>
        <div class="ti-pair">${[['Semana',92,'amanhã'],['Janela de 5h',78,'às 15h']].map(([label, percent, reset]) =>
          `<div><div class="ti-flex"><b>${label}</b><strong>${percent}%</strong></div>${meter(percent, r.stale)}Renova ${reset}</div>`).join('')}</div>
      </div>
      <div class="ti-other">${others.map(([name, value, measured]) =>
        `<div class="ti-source"><div>${provider(name, name)}<div class="ti-meta">Medido às ${measured}${r.waiting && name === 'Claude' ? ' · Em espera' : ''}</div></div>
          <div class="ti-smallmeter"><div class="ti-flex">Semana <b>${value}%</b></div>${meter(value)}</div></div>`).join('')}</div>
      <div class="ti-verdict">${r.mark}<div>${r.status}<br>${r.detail}</div></div>
      ${button(r.stale || r.waiting ? 'refresh' : 'models', r.stale ? 'Atualizar leituras' : r.waiting ? 'Consultar novamente' : 'Comparar alternativas', 'cta', true)}
      ${menu('usage')}
    </div>`
  }

  function portable(r) {
    const ring = svg('0 0 64 64', `<circle cx="32" cy="32" r="28" stroke="#48473f" stroke-width="6"/><circle cx="32" cy="32" r="28" stroke="${r.stale ? '#bebcad' : '#ff6747'}" stroke-width="6" stroke-dasharray="162 176" transform="rotate(-90 32 32)"/>`, 'ring')
    return `${landscape(true)}
      <div class="ti-band"></div>
      <div class="ti-watch">
        <div class="ti-crown"></div><div class="ti-glass">
          <div class="ti-flex">${brand}<b>13h00</b></div>
          <div class="ti-complication">${ring}<b>92<span>%</span></b></div>
          <div class="ti-watchtext">Codex · Semana</div>
          <div class="ti-watchtime">${r.stale ? 'Antigo' : '14h05'}</div>
          <div>${r.forecast}</div>
          <div class="ti-watchage">Medido às ${r.measured}</div>
        </div>
      </div>
      <div class="ti-widget">
        <div class="ti-flex">${wordmark}<span>13h00</span></div>
        ${plate('usage')}
        <div class="ti-widgettitle ${r.stale ? 'ti-old' : ''}" data-pin="1">${r.title}</div>
        <b>${r.forecast}</b>
        <div class="ti-flex"><b>Codex · Semana</b><strong>92% usado</strong></div>${meter(92, r.stale)}
        <div class="ti-meta" data-pin="2">Medido às ${r.measured}${r.stale ? ' · Recebido às 12h58' : ' · Renova amanhã'}</div>
      </div>
      <button type="button" class="ti-island" data-screen="phone" aria-label="Abrir uso no iPhone">${brand}<span>Codex</span><strong>${r.stale ? 'Antigo' : '92%'}</strong></button>
      <div class="ti-live">
        <div class="ti-flex">${wordmark}<span>Codex · 13h00</span></div>
        <div class="ti-livegrid"><div>${r.forecast}<strong>${r.stale ? 'Antigo' : '14h05'}</strong></div>
          <div>Semana · 92% ${meter(92,r.stale)}5h · 78% ${meter(78,r.stale)}</div>
        </div>
        <div class="ti-livefoot"><div>${r.waiting ? 'Claude aguarda API até 13h02' : 'Medido às ' + r.measured}<br>${r.stale ? 'Recebido às 12h58' : r.waiting ? 'Mac respondeu · Codex e Cursor OK' : 'Semana renova amanhã'}</div>${button('refresh', 'Atualizar', 'inverse', true)}</div>
      </div>`
  }

  function heading(key, label, title, copy) {
    return `<div class="ti-opening">${plate(key)}${kicker(label)}<h1 data-pin="1">${title}</h1><p>${copy}</p></div>`
  }
  const actionLine = (description, target, label) => `<div class="ti-actionline"><span>${description}</span>${button(target, label, 'cta', true)}</div>`
  function article() {
    return `${heading('news','Arquivo &nbsp; / &nbsp; OpenAI &nbsp; / &nbsp; 13 fev 2026','GPT-4o saiu<br>do <i>ChatGPT.</i>', 'O aviso tratava do ChatGPT. Na API, o nome exato do modelo faz diferença.')}
      <section class="ti-story" data-pin="2">
        <div>${kicker('01 &nbsp; ChatGPT')}<h2>GPT-4o</h2>Retirado do ChatGPT em 13 de fevereiro de 2026.</div>
        <div>${kicker('02 &nbsp; API')}<h2>gpt-4o</h2>Esse ID ficou fora do aviso de retirada do ChatGPT.</div>
        <div>${kicker('03 &nbsp; Alias da API')}<h2>chatgpt-4o-latest</h2>A OpenAI publicou um aviso separado para 17 de fevereiro.</div>
      </section>
      ${actionLine('Sua tarefa usa imagens. Confira quais modelos aceitam esse formato.', 'models', 'Comparar modelos')}`
  }
  function comparison() {
    const models = [
      ['GPT','GPT-5 mini',2.80], ['GPT','GPT-4.1 mini',3.84],
      ['Claude','Sonnet 4.5',30], ['', 'DeepSeek V3.2', null]
    ]
    return `${heading('models', 'Tarefa salva &nbsp; / &nbsp; Revisar 100 telas', 'GPT-5 mini por <i>US$ 2,80</i>', 'Menor custo estimado entre as opções com imagem.')}
      <div class="ti-parameters" data-pin="2">${glyph('models')} <b>Por execução</b> 80 mil tokens de entrada <span>+</span> 4 mil de saída <span>·</span> Imagem obrigatória</div>
      <div class="ti-comparison">${models.map(([key, model, cost]) =>
        `<div class="ti-modelrow">${key ? provider(key, model) : `<span class="ti-provider">${glyph('x')}${model}</span>`}<span>${cost ? 'Aceita imagem' : 'Sem imagem'}</span>
          <span class="ti-ratio">${cost ? `<span style="width:${(cost / 30 * 100).toFixed(2)}%"></span>` : ''}</span><b>${cost ? 'US$ ' + cost.toFixed(2).replace('.', ',') : 'Excluído'}</b></div>`).join('')}</div>
      ${actionLine('Preço de tabela para 100 execuções. Acesso e qualidade a verificar.', 'plans', 'Revisar planos')}`
  }
  function discovery() {
    return `${heading('skills','ClawHub &nbsp; / &nbsp; Em alta nas últimas 24h', 'SwiftUI no <i>Mac.</i>', 'Duas skills para revisar uma interface e consultar a documentação da Apple.')}
      <div class="ti-skills" data-pin="2">${[
        ['16', 'swiftui-macos', '24', 'Revisão de SwiftUI, concorrência e desempenho no Mac.'],
        ['17', 'apple-docs', '144', 'Consulta à documentação da Apple durante a revisão.']
      ].map(([rank, name, count, text]) => `<section><div class="ti-flex">${kicker('#' + rank + ' · ClawHub')}<b>${count} instalações</b></div><h2>${name}</h2><p>${text}</p>
        <div class="ti-note">${glyph('clock')} Compatibilidade desconhecida</div></section>`).join('')}</div>
      ${actionLine('Antes de usar, confira o código e as permissões de cada pacote.', 'settings', 'Ver fontes')}`
  }
  function planner() {
    const plans = [['Lume',24,true,true,false],['Vento',16,false,true,true],['Sal',12,false,false,true]]
    return `${heading('plans','Simulação &nbsp; / &nbsp; Planos fictícios','Lume + Sal, <i>€36/mês.</i>', 'É a combinação mais barata que mantém as três tarefas. Com os três planos, o total é €52/mês.')}
      <div class="ti-table" data-pin="2"><div><b>Plano</b><span>Código</span><span>Texto</span><span>Imagem</span><b>Por mês</b></div>
       ${plans.map(([name, price, ...features]) => `<div><strong>${name}</strong>${features.map(has =>
         `<span aria-label="${has ? 'Incluído' : 'Ausente'}">${has ? glyph('check') : '—'}</span>`).join('')}<b>€${price}</b></div>`).join('')}</div>
      ${actionLine('Sem Vento, Lume cobre texto e Sal cobre imagem. Nenhum plano foi alterado.', 'models', 'Ver custos de API')}`
  }
  function diagnostics(r) {
    const providers = [
      ['GPT','Codex',r.measured, r.stale ? 'Antigo · Recebido às 12h58' : 'Confirmado'],
      ['Claude','Claude','12h57', r.waiting ? 'Aguarda API até 13h02' : 'Confirmado'],
      ['Cursor','Cursor','12h59','Confirmado']
    ]
    return `${heading('settings', 'Ajustes &nbsp; / &nbsp; Diagnóstico', r.stale ? 'Codex <i>sem previsão.</i>' : r.waiting ? 'Aguardando <i>Claude.</i>' : 'Tudo em <i>dia.</i>',
      r.stale ? 'A leitura tem 1h40. O horário de chegada não altera a idade dos dados.' : r.waiting ? 'O Mac respondeu. Codex e Cursor já confirmaram as leituras.' : 'O Mac respondeu e as três fontes confirmaram as leituras.')}
      <div class="ti-parameters">${glyph('cloud')} <b>iCloud privado</b><span>·</span>Consulta a cada 10 min<span>·</span>3 fontes ativas</div>
      <div data-pin="2" class="ti-diagnostics">${providers.map(([key, name, when, status]) =>
        `<div>${provider(key, name)}<span>Medido às ${when}</span><b ${status !== 'Confirmado' ? 'class="ti-alert"' : ''}>${glyph(status === 'Confirmado' ? 'check' : 'clock')}${status}</b></div>`).join('')}</div>
      ${actionLine('A última medição de cada fonte fica visível até a próxima resposta.', 'refresh', 'Atualizar leituras')}`
  }
  const pages = { news:article, models:comparison, skills:discovery, plans:planner, settings:diagnostics }
  function desktop(key, r) {
    return `<div class="ti-window"><header class="ti-toolbar"><div class="ti-traffic"><i></i><i></i><i></i></div>${wordmark}${menu(key)}${refresh}</header>
      <main class="ti-main ti-${key}">${pages[key](r)}</main>${rail(r)}</div>`
  }

  const style = `<style>
    .ti-root{--ti-ink:#232622;--ti-accent:#b23518;--ti-paper:#fff9eb;--ti-line:#d8d0be;--ti-dim:#626154;--ti-type:"Iowan Old Style","Palatino Linotype",Georgia,serif;position:relative;isolation:isolate;width:880px;height:620px;background:#d9cdb6;color:var(--ti-ink);font:13px/1.35 -apple-system,BlinkMacSystemFont,"Helvetica Neue",Arial,sans-serif;letter-spacing:normal;text-align:left;font-variant-numeric:tabular-nums;color-scheme:light}
    .ti-root *{box-sizing:border-box}
    .ti-root button{appearance:none;display:inline-flex;justify-content:center;align-items:center;gap:6px;border:0;background:transparent;border-radius:8px;color:inherit;padding:0;cursor:pointer;font:inherit;white-space:nowrap;letter-spacing:inherit}
    .ti-root button:hover{background:#e8ddc8}
    .ti-root button:focus-visible{outline:3px solid #337db4;outline-offset:1px}
    .ti-root .ti-cta,.ti-root .ti-inverse{height:38px;padding:0 16px;font-size:13px;font-weight:600;gap:13px;background:var(--ti-ink);color:var(--ti-paper);border-radius:24px}
    .ti-root .ti-cta:hover,.ti-root .ti-inverse:hover{color:white;background:var(--ti-accent)}
    .ti-root .ti-refresh{width:32px;height:32px;border-radius:50%;border:1px solid var(--ti-line)}
    .ti-glyph{display:inline-block;width:17px;height:17px;flex:none}
    .ti-brand{width:25px;height:22px;color:#dc421f;flex:none}
    .ti-scene{position:absolute;inset:0;width:880px;height:620px;z-index:-1}
    .ti-plate{position:absolute;width:241px;right:5px;top:50%;transform:translateY(-50%);pointer-events:none}
    .ti-push{margin-left:auto}
    .ti-flex,.ti-word,.ti-provider,.ti-head,.ti-quotahead,.ti-source,.ti-verdict,.ti-rail,.ti-toolbar,.ti-nav,.ti-actionline,.ti-parameters,.ti-note,.ti-bar,.ti-item,.ti-livefoot{display:flex;align-items:center}
    .ti-flex,.ti-source,.ti-quotahead,.ti-actionline,.ti-livefoot{justify-content:space-between}
    .ti-word{font:700 21px/1 var(--ti-type);letter-spacing:-1px;gap:7px;white-space:nowrap}
    .ti-provider{gap:9px;font-weight:650;font-size:14px}
    .ti-provider img,.ti-provider .ti-glyph{width:20px;height:20px;object-fit:contain}
    .ti-kicker{font:700 10.5px/1.3 -apple-system,BlinkMacSystemFont,Arial,sans-serif;text-transform:uppercase;letter-spacing:1.55px;color:var(--ti-accent)}
    .ti-nav{justify-content:space-between}
    .ti-nav button{font-weight:550;font-size:12px;padding:9px}
    .ti-nav button[aria-current]{background:#f6e2d0;color:#9e2f13}
    .ti-meter,.ti-ratio{height:6px;background:#e6decb;border-radius:6px}
    .ti-meter span,.ti-ratio span{display:block;height:100%;border-radius:6px;background:var(--ti-ink)}
    .ti-pair>div:first-child .ti-meter:not(.ti-muted) span,.ti-widget .ti-meter:not(.ti-muted) span{background:#df431f}
    .ti-muted span{background:repeating-linear-gradient(115deg,#807b70 0 3px,#c1bba9 3px 5px)}
    .ti-meta{color:var(--ti-dim);font-size:11.5px}
    .ti-bar{height:30px;background:#fff9ebad;padding:0 19px;gap:18px;font-size:13px}
    .ti-bar>strong{font-size:18px}
    .ti-item{background:#251d191f;height:25px;padding:0 9px;border-radius:6px;gap:6px;font-weight:600}
    .ti-item .ti-brand{width:19px;color:inherit}
    .ti-digest{background:var(--ti-paper);position:absolute;display:flex;flex-direction:column;justify-content:space-between;padding:0 20px;width:374px;height:552px;top:43px;right:73px;border-radius:19px;box-shadow:0 18px 45px #211b1660,0 1px 5px #362b2140}
    .ti-pop .ti-digest:before{content:"";position:absolute;top:-8px;right:133px;width:18px;height:18px;transform:rotate(45deg);border-radius:4px;background:var(--ti-paper)}
    .ti-head{gap:12px;height:49px;border-bottom:1px solid var(--ti-ink)}
    .ti-head .ti-push{font-size:12px;color:var(--ti-dim)}
    .ti-lead{position:relative;display:flex;flex-direction:column;justify-content:center;height:108px}
    .ti-lead .ti-plate{width:152px;right:-5px}
    .ti-time,.ti-widgettitle{font:500 55px/1.09 var(--ti-type);letter-spacing:-3px}
    .ti-time{width:fit-content}
    .ti-old{font-size:29px;letter-spacing:-1.3px;margin:9px 0;color:var(--ti-accent)}
    .ti-est{font-size:13px;font-weight:550}
    .ti-quota{padding:10px 0 12px;border-block:1px solid var(--ti-line)}
    .ti-quotahead>span+span,.ti-pair,.ti-smallmeter{color:var(--ti-dim);font-size:11.5px}
    .ti-pair{display:grid;grid-template-columns:1fr 1fr;gap:24px;margin-top:8px}
    .ti-pair .ti-flex,.ti-smallmeter b{color:var(--ti-ink);font-size:13px}
    .ti-pair strong{font-size:18px}
    .ti-pair .ti-meter,.ti-smallmeter .ti-meter{margin:4px 0}
    .ti-source{height:53px;border-bottom:1px solid var(--ti-line)}
    .ti-source .ti-meta{margin-top:3px}
    .ti-smallmeter{width:130px}
    .ti-verdict,.ti-rail,.ti-note{font-size:11.5px;color:var(--ti-dim);gap:8px;line-height:1.45}
    .ti-verdict{min-height:43px}
    .ti-verdict .ti-glyph,.ti-rail .ti-glyph,.ti-note .ti-glyph{color:var(--ti-accent)}
    .ti-digest .ti-nav{height:59px;margin:0 -8px}
    .ti-digest .ti-nav button{flex-direction:column;width:16.5%;gap:3px;font-size:10.5px;padding:5px 0}
    .ti-digest .ti-nav button[aria-current]{background:none;color:var(--ti-accent);font-weight:bold}
    .ti-digest .ti-nav .ti-glyph{width:19px;height:19px}
    .ti-handset{position:absolute;left:440px;top:310px;transform:translate(-50%,-50%) scale(.78);width:388px;height:764px;border-radius:62px;background:#151513;box-shadow:0 0 0 3px #a59c8d,0 0 0 5px #3b3730,4px 23px 65px #1317127a;padding:11px}
    .ti-handset:after{content:"";position:absolute;bottom:20px;height:5px;width:120px;left:134px;background:#222;border-radius:10px}
    .ti-handset .ti-digest{inset:11px;width:366px;height:742px;border-radius:52px;padding:48px 20px 26px;box-shadow:none}
    .ti-handset .ti-head{height:57px}
    .ti-handset .ti-word{font-size:26px}
    .ti-handset .ti-lead{height:130px}
    .ti-handset .ti-lead .ti-plate{width:146px}
    .ti-handset .ti-source{height:66px}
    .ti-handset .ti-provider,.ti-handset .ti-pair .ti-flex{font-size:16px}
    .ti-handset .ti-meta,.ti-handset .ti-pair,.ti-handset .ti-quotahead>span+span,.ti-handset .ti-smallmeter,.ti-handset .ti-verdict{font-size:12.5px}
    .ti-handset .ti-pair strong{font-size:21px}
    .ti-handset .ti-smallmeter{width:115px}
    .ti-handset .ti-cta{font-size:16px;height:47px}
    .ti-handset .ti-nav .ti-glyph{width:22px;height:22px}
    .ti-iosbar{position:absolute;top:19px;left:46px;right:40px;height:33px;display:flex;align-items:center;gap:7px;font-size:15px}
    .ti-iosbar:before{content:"";position:absolute;left:89px;background:black;border-radius:28px;width:119px;height:34px}
    .ti-iosbar .ti-glyph{width:21px;height:21px}

    .ti-band{position:absolute;left:126px;top:0;width:151px;height:620px;background:repeating-linear-gradient(0deg,#994126 0,#e16337 3px,#d55632 7px,#7b341f 9px);border-inline:4px solid #c24e27;box-shadow:0 0 25px #251c1355}
    .ti-watch{position:absolute;left:80px;top:164px;width:243px;height:292px;border-radius:67px;padding:9px;background:linear-gradient(125deg,#615a51,#f7edcf 15%,#968d7b 48%,#504940 76%,#e0d9c7);box-shadow:0 22px 34px #18130fa3,0 0 0 2px #494339}
    .ti-crown{position:absolute;right:-14px;top:68px;width:14px;height:49px;background:repeating-linear-gradient(0deg,#776e60 0,#eae0cb 2px,#7c7366 3px);border-radius:0 4px 5px 0}
    .ti-glass{height:100%;border-radius:59px;background:#090a09;color:var(--ti-paper);padding:24px 28px;text-align:center;font-size:13px}
    .ti-glass .ti-flex{font-size:18px}
    .ti-complication{width:76px;height:76px;margin:5px auto;position:relative;font-size:22px;display:grid;place-items:center}
    .ti-complication span{font-size:13px}
    .ti-ring{position:absolute;width:100%;height:100%;inset:0}
    .ti-watchtext{font-weight:600}
    .ti-watchtime{font:40px/1.1 var(--ti-type);letter-spacing:-1.8px;color:#ff744e}
    .ti-watchage{margin-top:6px;color:#c5bdae;font-size:12px}
    .ti-widget,.ti-live{position:absolute;left:403px;width:390px;border-radius:31px;background:var(--ti-paper);box-shadow:0 12px 30px #1c1a1750;padding:19px 24px}
    .ti-widget{top:46px;height:217px}
    .ti-widget .ti-plate{width:146px;right:14px;top:88px}
    .ti-widgettitle{font-size:41px;margin-top:10px;letter-spacing:-2px;width:fit-content}
    .ti-widgettitle.ti-old{font-size:27px;line-height:45px;margin-bottom:0}
    .ti-widget>.ti-flex:nth-last-child(3){margin:17px 0 6px}
    .ti-widget .ti-meta{margin-top:7px;width:fit-content}
    .ti-root .ti-island{position:absolute;top:287px;left:480px;background:#050505;color:white;width:236px;height:53px;border-radius:30px;padding:0 19px;gap:10px;font-size:15px;box-shadow:0 6px 12px #1c1a1730}
    .ti-root .ti-island:hover{background:#272722}
    .ti-island strong{color:#ff8266;margin-left:auto}
    .ti-live{top:366px;background:#171916;color:var(--ti-paper);height:205px}
    .ti-livegrid{display:grid;grid-template-columns:1.15fr 1fr;gap:16px;align-items:center;margin:15px 0}
    .ti-livegrid strong{display:block;font:32px/1.3 var(--ti-type);letter-spacing:-1.4px}
    .ti-livegrid .ti-meter{margin:3px 0 5px;background:#514f46}
    .ti-livegrid .ti-meter:not(.ti-muted) span{background:#ff714a}
    .ti-livefoot{padding-top:12px;border-top:1px solid #54524b;font-size:12px;color:#ded9cc}
    .ti-root .ti-inverse{background:var(--ti-paper);color:var(--ti-ink);height:35px;padding:0 12px;gap:7px}

    .ti-window{position:absolute;inset:22px 25px;border-radius:17px;background:var(--ti-paper);box-shadow:0 12px 28px #42301b36,0 0 0 1px #21161025}
    .ti-toolbar{height:62px;padding:0 18px;gap:16px;border-bottom:1px solid var(--ti-line)}
    .ti-traffic{display:flex;gap:6px}
    .ti-traffic i{display:block;width:11px;height:11px;border-radius:100%;background:#fd5e57;box-shadow:inset 0 0 0 1px #0001}
    .ti-traffic i:nth-child(2){background:#fdbc32}
    .ti-traffic i:last-child{background:#36bf4b}
    .ti-toolbar .ti-nav{flex:1}
    .ti-toolbar .ti-word{font-size:19px}
    .ti-toolbar .ti-brand{width:21px}
    .ti-toolbar .ti-nav button{padding:9px 7px;gap:5px}
    .ti-rail{height:42px;border-top:1px solid var(--ti-line);margin:0 34px;font-size:12px}
    .ti-main{height:472px;padding:0 34px;display:flex;flex-direction:column;justify-content:space-between}
    .ti-opening{position:relative;display:flex;flex-direction:column;justify-content:center;height:169px;padding-right:245px}
    .ti-opening h1,.ti-main h2{color:var(--ti-ink);font:500 43px/1.03 var(--ti-type);letter-spacing:-2px;margin:10px 0}
    .ti-opening h1 i{color:var(--ti-accent)}
    .ti-main p{margin:0;font:15px/1.42 -apple-system,BlinkMacSystemFont,"Helvetica Neue",Arial,sans-serif;color:#525348}
    .ti-actionline{height:80px;border-top:1px solid var(--ti-ink);gap:29px;font-size:14px}
    .ti-actionline>span{max-width:495px}
    .ti-news .ti-opening{height:225px;padding-right:305px}
    .ti-news .ti-plate{width:308px;right:-9px}
    .ti-news h1{font-size:51px;line-height:.98}
    .ti-story{display:grid;grid-template-columns:1fr 1fr 1.14fr;border-top:1px solid var(--ti-ink);padding:18px 0;font-size:14px;line-height:1.47;color:#545448}
    .ti-story>div{padding-right:20px}
    .ti-story>div+div{border-left:1px solid var(--ti-line);padding-left:22px}
    .ti-story>div:last-child{padding-right:0}
    .ti-main h2{font-size:24px;letter-spacing:-.8px;margin:9px 0}
    .ti-parameters{height:39px;background:#eee7d6;border-radius:8px;gap:13px;padding:0 14px;font-size:13px}
    .ti-parameters span{color:var(--ti-accent)}
    .ti-modelrow,.ti-table>div,.ti-diagnostics>div{display:grid;align-items:center;border-bottom:1px solid var(--ti-line);height:41px;font-size:14px;grid-template-columns:1.15fr 1fr 1.1fr .8fr}
    .ti-modelrow:last-child,.ti-table>div:last-child,.ti-diagnostics>div:last-child{border-bottom:none}
    .ti-modelrow>b,.ti-table>div>b:last-child{text-align:right}
    .ti-modelrow:first-child>b{color:var(--ti-accent)}
    .ti-modelrow:last-child{color:var(--ti-dim)}
    .ti-ratio{height:8px;background:transparent}
    .ti-modelrow:first-child .ti-ratio span{background:#df431f}
    .ti-skills{display:grid;grid-template-columns:1fr 1fr;gap:34px}
    .ti-skills section{border-top:1px solid var(--ti-ink);padding:18px 0}
    .ti-skills h2{font-size:31px;margin:13px 0}
    .ti-skills .ti-note{margin-top:15px;font-size:13px}
    .ti-table>div{grid-template-columns:1.2fr 1fr 1fr 1fr .8fr;height:50px}
    .ti-table>div:first-child{border-block:1px solid var(--ti-ink);height:39px;font-size:12px}
    .ti-table span{text-align:center}
    .ti-table strong{font:22px var(--ti-type)}
    .ti-table .ti-glyph{color:var(--ti-accent);vertical-align:middle;width:21px;height:21px}
    .ti-diagnostics>div{grid-template-columns:1fr 1fr 1.3fr;height:55px}
    .ti-diagnostics b{display:flex;align-items:center;justify-content:flex-end;gap:6px}
    .ti-alert{color:var(--ti-accent)}
  </style>`

  window.concepts.intelligence = function (screen, state) {
    const r = readings(state)
    let content
    if (screen === 'usage') {
      content = `<div class="ti-pop">${landscape()}${statusBar(r)}${digest(r, false)}</div>`
    } else if (screen === 'phone') {
      content = `${landscape()}<div class="ti-handset">${digest(r, true)}<div class="ti-iosbar"><b>13h00</b><span class="ti-push"></span>${glyph('wifi')}${glyph('battery')}</div></div>`
    } else if (screen === 'glance') {
      content = portable(r)
    } else {
      content = desktop(screen, r)
    }
    return `<div class="ti-root" lang="pt-BR">${style}${content}</div>`
  }
}
