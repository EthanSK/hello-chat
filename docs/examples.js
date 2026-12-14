for (const demo of document.querySelectorAll('[data-example]')) {
  const screen = demo.querySelector('.example-screen');
  const choices = demo.querySelectorAll('button');
  for (const choice of choices) choice.addEventListener('click', () => {
    for (const item of choices) item.setAttribute('aria-pressed', String(item === choice));
    screen.querySelector('strong').textContent = choice.dataset.result;
    screen.querySelector('p').textContent = choice.dataset.description;
    if (!matchMedia('(prefers-reduced-motion: reduce)').matches) {
      screen.querySelector('.screen-glyph').animate([{transform: 'translateY(4px) scale(.88)'}, {transform: 'none'}], {duration: 320, easing: 'ease-out'});
    }
  });
}
