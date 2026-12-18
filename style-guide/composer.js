const designs = window.composerDesigns || [
 ['frost','Glacier','Frosted glass, blue ink and a soft edge.'],
 ['slate','Graphite','Charcoal keys with a warm amber accent.'],
 ['paper','Proof','Cream stock, book type and red pencil marks.'],
 ['opal','Rosewater','A pearl finish with a single scarlet rose.'],
 ['terminal','Night Shift','Green phosphor, scan lines and a command prompt.'],
 ['acid','Acid Bloom','A screen-printed frame with candy pink keys.']
]
const paths = {
 pin:'M16 3l5 5-3 1-4 5v4l-8-8h4l5-4zM10 14l-7 7',
 clip:'M20 11l-9 9a5.66 5.66 0 0 1-8-8l9-9a4 4 0 0 1 5.7 5.7l-9 9a2.3 2.3 0 0 1-3.3-3.3L14 6',
 gear:'M10 2h4l.6 2.6 2 .9 2.3-1.3 2.5 3-1.5 2.2.5 1.7 2.1 1-.8 3.9-2.6.1-1.2 1.7.6 2.5-3.6 1.6-1.6-2h-2.6l-1.6 2-3.6-1.6.6-2.5-1.2-1.7-2.6-.1-.8-3.9 2.1-1 .5-1.7-1.5-2.2 2.5-3 2.3 1.3 2-.9z M15.5 12a3.5 3.5 0 1 1-7 0 3.5 3.5 0 0 1 7 0',
 down:'M6 9l6 6 6-6', enter:'M20 5v10H4m5-5-5 5 5 5'
}
const icon = name => '<svg aria-hidden="true" viewBox="0 0 24 24"><path d="'+paths[name]+'"/></svg>'
const all = q => [...document.querySelectorAll(q)]
const sample = 'Pull the key decisions from today’s notes and draft a follow-up.'
let draft = sample, files = [], target = 0, pinned = true
const main = document.querySelector('main'), backButton = document.querySelector('#back')
designs.forEach(([id,name,caption],i)=>{
 const article = document.createElement('article')
 article.className = id
 article.innerHTML = `
 <h2><button title="Toggle focused view"><small>0${i+1}</small>${name}</button><span>${caption}</span></h2>
 <div class="panel">
  <div class="editor"><textarea spellcheck="false" aria-label="${name} prompt" placeholder="Ask Codex, Claude or Dot…   (↩ send · ⇧↩ new line · esc close)"></textarea></div>
  <div class="files"></div>
  <div class="bar">
   <div class="targets">${['Codex','Claude Code','Dot'].map(t=>'<button>'+t+'</button>').join('')}</div>
   <div class="project"><span>aigency ${icon('down')}</span><span class="model">GPT-6.1-Sol ${icon('down')}</span><button class="pin" aria-label="Pin">${icon('pin')}</button></div>
   <span class="dot">Existing Dot conversation in ChatGPT</span>
   <button class="clip" aria-label="Toggle sample attachments">${icon('clip')}</button>
   <span title="Settings">${icon('gear')}</span>
   <span class="send">Send ${icon('enter')}</span>
  </div>
 </div>`
 main.append(article)
 article.querySelector('h2 button').onclick = ()=>focusDesign(main.classList.contains('solo') ? null : article)
})
function focusDesign(article){
 main.classList.toggle('solo',!!article)
 backButton.hidden = !article
 all('article').forEach(a=>a.hidden=!!article && a!==article)
}
backButton.onclick = ()=>focusDesign(null)
document.onkeydown = e=>{if(e.key==='Escape')focusDesign(null)}
function render(){
 all('textarea').forEach(el=>{ if(el.value!==draft) el.value=draft })
 all('.modes button').forEach((b,i)=>b.setAttribute('aria-pressed',i===(files.length?2:draft?1:0)))
 all('.files').forEach(row=>{
  row.replaceChildren()
  files.forEach((file,i)=>{
   const b=document.createElement('button')
   b.style.backgroundImage='url('+file+'.png)'
   b.setAttribute('aria-label','Remove '+file)
   b.onclick=()=>{files.splice(i,1);render()}
   row.append(b)
  })
  if(files.length)row.insertAdjacentHTML('beforeend','<span>'+files.length+'/5</span>')
 })
 all('.targets button').forEach((b,i)=>b.setAttribute('aria-pressed',i%3===target))
 all('.pin').forEach(b=>{b.disabled=target!==0;b.setAttribute('aria-pressed',!target&&pinned)})
 all('.model').forEach(m=>m.firstChild.textContent=target?'Opus 5.5 ':'GPT-6.1-Sol ')
 main.classList.toggle('is-dot',target===2)
}
all('textarea').forEach(el=>el.oninput=()=>{draft=el.value;render()})
all('.targets button').forEach((b,i)=>b.onclick=()=>{target=i%3;render()})
all('.pin').forEach(b=>b.onclick=()=>{pinned=!pinned;render()})
all('.clip').forEach(b=>b.onclick=()=>{files=files.length?[]:['siren','acid','velvet'];render()})
all('.modes button').forEach((b,i)=>b.onclick=()=>{
 draft=i===0?'':draft||sample
 files=i===2?['siren','acid','velvet']:[]
 render()
})
render()
function fitPhone(){
 document.body.style.setProperty('--mobile-scale',Math.min(1,(document.documentElement.clientWidth-24)/720))
}
window.addEventListener('resize',fitPhone)
fitPhone()
