const versions = {
  pop: ['Pacifico · Regular','Fraunces · Semibold',
    'Shape the rose like an emoji. Keep the curled tips, the green stem and a few broad red petals so it reads even at app-icon size.',
    'Echo the round petals in the thick strokes of Pacifico. Add a pink shadow to the name and give the show title the same soft curves in Fraunces.'],
  silk: ['Great Vibes · Regular','Cormorant Garamond · Semibold',
    'Let the roses open all the way to the edges. Pick up the red of a petal in the lettering and leave a pool of pale light behind it.',
    'Use the long loops of Great Vibes for the artist. Keep the show title in Cormorant Garamond and give the venue plenty of space between letters.']
}
const labels = document.querySelectorAll('.type .caps:first-child')
const notes = document.querySelectorAll('.notes p')
const parts = [labels[0].lastChild, labels[1].lastChild, notes[0], notes[2]]
versions.original = parts.map(node => node.textContent.trim())
function selectGuide() {
  const key = location.hash.slice(1)
  const version = Object.hasOwn(versions,key) ? key : 'pop'
  document.body.className = version
  document.querySelectorAll('nav a').forEach(link => {
    if (link.hash === '#' + version) link.setAttribute('aria-current','page')
    else link.removeAttribute('aria-current')
  })
  parts.forEach((node,i) => node.textContent = ' ' + versions[version][i])
  resize()
  document.fonts.ready.then(resize)
}
window.addEventListener('hashchange',selectGuide)
selectGuide()
