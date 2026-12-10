const SLIDE_DURATION_MS = 23_000;
const TALK_DURATION_MS = 300_000;
const WARNING_THRESHOLD_MS = 5_000;

const timerPanel = document.querySelector('#timer-panel');
const timerButton = document.querySelector('[data-action="timer"]');
const timerSlideEl = document.querySelector('#timer-slide');
const timerTotalEl = document.querySelector('#timer-total');
const timerIndexEl = document.querySelector('#timer-slide-index');
const timerProgress = document.querySelector('#timer-progress');
const timerProgressBar = timerProgress?.querySelector('span');
const timerPlayBtn = document.querySelector('#timer-play');
const timerResetBtn = document.querySelector('#timer-reset');
const timerAutoBtn = document.querySelector('#timer-auto');

let running = false;
let autoAdvance = false;
let slideElapsedMs = 0;
let totalElapsedMs = 0;
let lastTickAt = 0;
let rafId = 0;
let currentSlideIndex = 0;
let slideCount = document.querySelectorAll('.slide[data-slide]').length || 13;

function formatSeconds(totalSeconds) {
  const safe = Math.max(0, totalSeconds);
  const mins = Math.floor(safe / 60);
  const secs = safe % 60;
  return `${mins}:${String(secs).padStart(2, '0')}`;
}

function render() {
  const isOvertime = slideElapsedMs >= SLIDE_DURATION_MS;
  const remainingMs = Math.max(0, SLIDE_DURATION_MS - slideElapsedMs);
  const isWarning = !isOvertime && remainingMs <= WARNING_THRESHOLD_MS && slideElapsedMs > 0;

  if (timerSlideEl) {
    if (isOvertime && !autoAdvance) {
      const overSeconds = Math.floor((slideElapsedMs - SLIDE_DURATION_MS) / 1000);
      timerSlideEl.textContent = overSeconds > 0 ? `+${formatSeconds(overSeconds)}` : '0:00';
    } else {
      const remainingSeconds = Math.ceil(remainingMs / 1000);
      timerSlideEl.textContent = formatSeconds(remainingSeconds);
    }
    timerSlideEl.classList.toggle('is-warning', isWarning);
    timerSlideEl.classList.toggle('is-overtime', isOvertime && !autoAdvance);
  }

  if (timerTotalEl) {
    const shownTotalSec = Math.floor(Math.min(TALK_DURATION_MS, totalElapsedMs) / 1000);
    timerTotalEl.textContent = `${formatSeconds(shownTotalSec)} / 5:00`;
  }

  if (timerIndexEl) {
    timerIndexEl.textContent = `${currentSlideIndex + 1} / ${slideCount}`;
  }

  if (timerProgress && timerProgressBar) {
    const pct = Math.min(100, (slideElapsedMs / SLIDE_DURATION_MS) * 100);
    timerProgressBar.style.width = `${pct}%`;
    timerProgress.classList.toggle('is-warning', isWarning);
    timerProgress.classList.toggle('is-overtime', isOvertime && !autoAdvance);
  }

  if (timerPlayBtn) {
    timerPlayBtn.textContent = running ? '⏸' : '▶';
    timerPlayBtn.setAttribute('aria-label', running ? 'Pause timer' : 'Start timer');
  }

  if (timerAutoBtn) {
    timerAutoBtn.setAttribute('aria-pressed', String(autoAdvance));
  }
}

function advanceClock(now) {
  if (!running) return;
  const delta = Math.max(0, now - lastTickAt);
  lastTickAt = now;

  slideElapsedMs += delta;
  totalElapsedMs += delta;

  if (autoAdvance && slideElapsedMs >= SLIDE_DURATION_MS) {
    if (currentSlideIndex >= slideCount - 1) {
      // Stop cleanly on the last slide without looping.
      slideElapsedMs = SLIDE_DURATION_MS;
      pause();
      return;
    }
    slideElapsedMs = 0;
    document.dispatchEvent(new CustomEvent('deck:request-next'));
  }

  render();
}

function tick(now) {
  if (!running) return;
  advanceClock(now);
  if (running) {
    rafId = requestAnimationFrame(tick);
  }
}

function start() {
  if (running) return;
  running = true;
  lastTickAt = performance.now();
  rafId = requestAnimationFrame(tick);
  render();
}

function pause() {
  if (!running) {
    render();
    return;
  }
  running = false;
  cancelAnimationFrame(rafId);
  render();
}

function toggleRun() {
  if (running) pause();
  else start();
}

function resetSlide() {
  slideElapsedMs = 0;
  lastTickAt = performance.now();
  render();
}

function resetTotal() {
  totalElapsedMs = 0;
  resetSlide();
}

function toggleTimerPanel() {
  if (!timerPanel) return;
  const willShow = timerPanel.hidden;
  timerPanel.hidden = !willShow;
  timerButton?.setAttribute('aria-pressed', String(willShow));
}

function toggleAutoAdvance() {
  autoAdvance = !autoAdvance;
  render();
}

document.addEventListener('deck:slidechange', (event) => {
  currentSlideIndex = event.detail.index;
  slideCount = event.detail.count;
  slideElapsedMs = 0;
  lastTickAt = performance.now();
  render();
});

document.addEventListener('deck:toggle-timer', toggleTimerPanel);
document.addEventListener('deck:toggle-timer-run', toggleRun);
document.addEventListener('deck:reset-slide', resetSlide);
document.addEventListener('deck:reset-total', resetTotal);
document.addEventListener('deck:toggle-auto', toggleAutoAdvance);

// Keep elapsed time accurate when returning from a backgrounded tab.
document.addEventListener('visibilitychange', () => {
  if (!document.hidden && running) {
    advanceClock(performance.now());
  }
});

timerPlayBtn?.addEventListener('click', toggleRun);
timerResetBtn?.addEventListener('click', (event) => {
  if (event.shiftKey) resetTotal();
  else resetSlide();
});
timerAutoBtn?.addEventListener('click', toggleAutoAdvance);

render();
