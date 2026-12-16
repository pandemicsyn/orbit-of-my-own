/** All motion is local to the print illustration. No timer runs below the fold. */
export function animatePlate(plate: HTMLElement) {
  const orbit = plate.querySelector<SVGSVGElement>('.plot')!;
  const toggle = plate.querySelector<HTMLButtonElement>('[data-motion]')!;
  const reduced = matchMedia('(prefers-reduced-motion: reduce)');
  let paused = reduced.matches;
  let inView = true;
  let arrival: Animation | undefined;
  const loops: Animation[] = [];
  const cycle = (selector: string, duration: number, frames: Keyframe[]) => {
    plate.querySelectorAll(selector).forEach((el, i) => {
      loops.push(
        el.animate(frames, {
          duration,
          iterations: Infinity,
          direction: 'alternate',
          delay: -i * duration * 0.59,
          easing: 'ease-in-out',
        }),
      );
    });
  };

  cycle('.drift', 4100, [
    { transform: 'translate(-0.7%, 1%) rotate(-0.45deg)' },
    { transform: 'translate(0.7%, -1.4%) rotate(0.45deg)' },
  ]);
  cycle('.plume', 1350, [
    { opacity: 0.65, transform: 'scaleX(.78)' },
    { opacity: 1, transform: 'scaleX(1.02)' },
  ]);
  cycle('.plot use', 2600, [{ opacity: 0.44 }, { opacity: 1 }]);

  function updateMotion() {
    const stopped = paused || !inView || document.hidden;
    plate.toggleAttribute('data-paused', paused);
    toggle.title = paused ? 'Play animation' : 'Pause animation';
    toggle.setAttribute('aria-label', toggle.title);
    if (stopped) orbit.pauseAnimations();
    else orbit.unpauseAnimations();
    for (const loop of loops) stopped ? loop.pause() : loop.play();
    if (stopped) arrival?.finish();
  }
  toggle.addEventListener('click', () => {
    paused = !paused;
    updateMotion();
  });
  reduced.addEventListener('change', () => {
    paused = reduced.matches;
    updateMotion();
  });
  document.addEventListener('visibilitychange', updateMotion);
  new IntersectionObserver(([entry]) => {
    inView = entry.isIntersecting;
    updateMotion();
  }).observe(plate);
  updateMotion();

  return (ship: HTMLElement) => {
    arrival?.cancel();
    if (paused) return;
    arrival = ship.animate(
      [
        { transform: 'translate(-4%, 1%)', opacity: 0.05 },
        { transform: 'translate(0, 0)', opacity: 1 },
      ],
      { duration: 560, easing: 'cubic-bezier(.23,.8,.22,1)' },
    );
  };
}
