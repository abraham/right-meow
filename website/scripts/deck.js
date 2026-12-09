const slides = [...document.querySelectorAll('.slide[data-slide]')];
const counter = document.querySelector('#slide-counter');
const announcer = document.querySelector('#slide-announcer');
const overview = document.querySelector('#overview');
const overviewGrid = document.querySelector('#overview-grid');
const notesPanel = document.querySelector('#notes-panel');
const notesContent = document.querySelector('#notes-content');
const themeChip = document.querySelector('#theme-chip');
const prevButton = document.querySelector('[data-action="previous"]');
const nextButton = document.querySelector('[data-action="next"]');
const overviewButton = document.querySelector('[data-action="overview"]');
const notesButton = document.querySelector('[data-action="notes"]');
const fullscreenButton = document.querySelector('[data-action="fullscreen"]');
const copyButton = document.querySelector('#copy-install');
const copyStatus = document.querySelector('#copy-status');
const shortcutPreviewText = document.querySelector('#shortcut-preview-text');

const themeModes = ['system', 'light', 'dark'];
const themeStorageKey = 'right-meow-theme';

let activeIndex = 0;
let touchStartX = null;
let touchStartY = null;
let idleTimer = 0;
let copiedTimer = 0;

if (slides.length === 0) {
  throw new Error('Slideshow requires at least one slide section.');
}

function getSlideTitle(slide) {
  const label = slide.getAttribute('aria-label') ?? '';
  return label.replace(/^Slide \d+ of \d+:\s*/, '');
}

function parseHashIndex() {
  const match = location.hash.match(/^#slide-(\d+)$/);
  if (!match) return null;
  const parsed = Number(match[1]) - 1;
  if (Number.isNaN(parsed)) return null;
  return Math.max(0, Math.min(slides.length - 1, parsed));
}

function setSlide(index, { updateHash = true, announce = true } = {}) {
  const clamped = Math.max(0, Math.min(slides.length - 1, index));
  const previousIndex = activeIndex;
  activeIndex = clamped;

  slides.forEach((slide, slideIndex) => {
    const isActive = slideIndex === activeIndex;
    slide.classList.toggle('is-active', isActive);
    slide.classList.toggle('is-before', slideIndex < activeIndex);
    slide.setAttribute('aria-hidden', String(!isActive));
    slide.inert = !isActive;
  });

  const number = activeIndex + 1;
  if (counter) {
    counter.innerHTML = `${number} <span>/</span> ${slides.length}`;
  }
  if (prevButton) prevButton.disabled = activeIndex === 0;
  if (nextButton) nextButton.disabled = activeIndex === slides.length - 1;

  if (announce && announcer) {
    announcer.textContent = `Slide ${number} of ${slides.length}: ${getSlideTitle(slides[activeIndex])}`;
  }

  if (updateHash && location.hash !== `#slide-${number}`) {
    history.replaceState(null, '', `#slide-${number}`);
  }

  updateOverviewSelection();
  updateNotes();

  document.dispatchEvent(
    new CustomEvent('deck:slidechange', {
      detail: { index: activeIndex, previousIndex, count: slides.length },
    }),
  );
}

function nextSlide() {
  if (activeIndex < slides.length - 1) {
    setSlide(activeIndex + 1);
  }
}

function previousSlide() {
  if (activeIndex > 0) {
    setSlide(activeIndex - 1);
  }
}

function buildOverviewGrid() {
  if (!overviewGrid) return;
  overviewGrid.textContent = '';

  slides.forEach((slide, index) => {
    const button = document.createElement('button');
    button.type = 'button';
    button.className = 'overview-card';

    const meta = document.createElement('span');
    meta.className = 'overview-card-meta';

    const num = document.createElement('span');
    num.className = 'overview-card-num';
    num.textContent = String(index + 1).padStart(2, '0');

    const windowSpan = document.createElement('span');
    windowSpan.className = 'overview-card-window';
    windowSpan.textContent = slide.dataset.window ?? '';

    meta.append(num, windowSpan);

    const title = document.createElement('span');
    title.className = 'overview-card-title';
    title.textContent = getSlideTitle(slide);

    button.append(meta, title);
    button.addEventListener('click', () => {
      setSlide(index);
      toggleOverview(false);
    });
    overviewGrid.append(button);
  });
}

function updateOverviewSelection() {
  if (!overviewGrid) return;
  overviewGrid.querySelectorAll('.overview-card').forEach((card, index) => {
    card.setAttribute('aria-current', String(index === activeIndex));
  });
}

function toggleOverview(shouldOpen = overview?.hidden ?? false) {
  if (!overview) return;
  overview.hidden = !shouldOpen;
  overview.setAttribute('aria-hidden', String(!shouldOpen));
  overviewButton?.setAttribute('aria-pressed', String(shouldOpen));

  if (shouldOpen) {
    updateOverviewSelection();
    overview.querySelector('.overview-card[aria-current="true"]')?.focus();
  } else {
    overviewButton?.focus();
  }
}

function updateNotes() {
  if (!notesContent) return;
  const note = slides[activeIndex]?.querySelector('.speaker-notes');
  notesContent.textContent = note ? note.textContent.trim() : '';
}

function toggleNotes(shouldOpen = notesPanel?.hidden ?? false) {
  if (!notesPanel) return;
  notesPanel.hidden = !shouldOpen;
  notesButton?.setAttribute('aria-pressed', String(shouldOpen));

  if (shouldOpen) {
    updateNotes();
    notesPanel.querySelector('button')?.focus();
  } else {
    notesButton?.focus();
  }
}

function applyTheme(mode, { persist = true, announce = false } = {}) {
  const validMode = themeModes.includes(mode) ? mode : 'system';
  document.documentElement.dataset.theme = validMode;
  if (themeChip) themeChip.textContent = validMode;

  if (persist) {
    try {
      localStorage.setItem(themeStorageKey, validMode);
    } catch {
      // Ignore storage quota/privacy mode failures.
    }
  }

  if (announce && announcer) {
    announcer.textContent = `Theme set to ${validMode}`;
  }
}

function cycleTheme() {
  const current = document.documentElement.dataset.theme || 'system';
  const nextMode = themeModes[(themeModes.indexOf(current) + 1) % themeModes.length];
  applyTheme(nextMode, { persist: true, announce: true });
}

function toggleFullscreen() {
  if (document.fullscreenElement) {
    document.exitFullscreen().catch(() => {});
  } else if (document.documentElement.requestFullscreen) {
    document.documentElement.requestFullscreen().catch(() => {});
  }
}

function handleAction(action) {
  switch (action) {
    case 'next':
      nextSlide();
      break;
    case 'previous':
      previousSlide();
      break;
    case 'first':
      setSlide(0);
      break;
    case 'overview':
      toggleOverview();
      break;
    case 'notes':
      toggleNotes();
      break;
    case 'timer':
      document.dispatchEvent(new CustomEvent('deck:toggle-timer'));
      break;
    case 'theme':
      cycleTheme();
      break;
    case 'fullscreen':
      toggleFullscreen();
      break;
    default:
      break;
  }
}

// Slide 4 interactive shortcut preview
document.addEventListener('click', (event) => {
  const keycapButton = event.target.closest('[data-shortcut-preview]');
  if (keycapButton && shortcutPreviewText) {
    document.querySelectorAll('[data-shortcut-preview]').forEach((btn) => {
      btn.setAttribute('aria-pressed', String(btn === keycapButton));
    });
    shortcutPreviewText.textContent = keycapButton.dataset.shortcutPreview;
    return;
  }

  const actionButton = event.target.closest('[data-action]');
  if (actionButton) {
    handleAction(actionButton.dataset.action);
  }
});

// Slide 10 copy-to-clipboard with 1.2 s feedback morph
copyButton?.addEventListener('click', async () => {
  const text = copyButton.dataset.copy ?? '';
  if (!text) return;

  try {
    await navigator.clipboard.writeText(text);
    copyButton.classList.add('is-copied');
    copyButton.textContent = '✓ Copied';
    if (copyStatus) copyStatus.textContent = 'Copied Homebrew commands';

    window.clearTimeout(copiedTimer);
    copiedTimer = window.setTimeout(() => {
      copyButton.classList.remove('is-copied');
      copyButton.textContent = 'Copy';
      if (copyStatus) copyStatus.textContent = 'macOS 26+ · Apple Silicon';
    }, 1200);
  } catch {
    if (copyStatus) copyStatus.textContent = 'Clipboard unavailable — copy commands above.';
  }
});

// Keyboard shortcuts
document.addEventListener('keydown', (event) => {
  const target = event.target;
  const inTextInput =
    target instanceof HTMLElement &&
    (target.isContentEditable || target.matches('input, textarea, select, [role="textbox"]'));

  if (event.key === 'Escape') {
    if (overview && !overview.hidden) {
      toggleOverview(false);
      event.preventDefault();
    } else if (notesPanel && !notesPanel.hidden) {
      toggleNotes(false);
      event.preventDefault();
    }
    return;
  }

  if (inTextInput || event.metaKey || event.ctrlKey || event.altKey) return;

  const key = event.key.toLowerCase();

  if (event.shiftKey && key === 'a') {
    document.dispatchEvent(new CustomEvent('deck:toggle-auto'));
    event.preventDefault();
    return;
  }

  if (event.shiftKey && key === 'r') {
    document.dispatchEvent(new CustomEvent('deck:reset-total'));
    event.preventDefault();
    return;
  }

  if (event.shiftKey || event.repeat) return;

  // Keep Space working naturally on focused buttons/links.
  if (key === ' ' && target instanceof HTMLElement && target.matches('button, a, summary')) {
    return;
  }

  if (overview && !overview.hidden && key !== 'g') return;

  switch (key) {
    case 'arrowright':
    case ' ':
    case 'pagedown':
    case 'j':
      nextSlide();
      event.preventDefault();
      break;
    case 'arrowleft':
    case 'pageup':
    case 'k':
      previousSlide();
      event.preventDefault();
      break;
    case 'home':
      setSlide(0);
      event.preventDefault();
      break;
    case 'end':
      setSlide(slides.length - 1);
      event.preventDefault();
      break;
    case 'g':
      toggleOverview();
      event.preventDefault();
      break;
    case 'f':
      toggleFullscreen();
      event.preventDefault();
      break;
    case 'n':
      toggleNotes();
      event.preventDefault();
      break;
    case 'l':
      cycleTheme();
      event.preventDefault();
      break;
    case 't':
      document.dispatchEvent(new CustomEvent('deck:toggle-timer'));
      event.preventDefault();
      break;
    case 'p':
      document.dispatchEvent(new CustomEvent('deck:toggle-timer-run'));
      event.preventDefault();
      break;
    case 'r':
      document.dispatchEvent(new CustomEvent('deck:reset-slide'));
      event.preventDefault();
      break;
    default:
      if (/^[0-9]$/.test(key)) {
        const targetIndex = key === '0' ? 9 : Number(key) - 1;
        setSlide(Math.min(targetIndex, slides.length - 1));
        event.preventDefault();
      }
      break;
  }
});

// Listen for auto-advance requests from timer.js
document.addEventListener('deck:request-next', () => {
  nextSlide();
});

// Hash routing
window.addEventListener('hashchange', () => {
  const hashIndex = parseHashIndex();
  if (hashIndex !== null && hashIndex !== activeIndex) {
    setSlide(hashIndex, { updateHash: false });
  }
});

// Touch swipe navigation (>= 40 px horizontal)
document.addEventListener(
  'touchstart',
  (event) => {
    if (event.touches.length === 1) {
      touchStartX = event.touches[0].clientX;
      touchStartY = event.touches[0].clientY;
    }
  },
  { passive: true },
);

document.addEventListener(
  'touchend',
  (event) => {
    if (touchStartX === null || touchStartY === null || event.changedTouches.length !== 1) return;
    const dx = event.changedTouches[0].clientX - touchStartX;
    const dy = event.changedTouches[0].clientY - touchStartY;
    touchStartX = null;
    touchStartY = null;

    if (Math.abs(dx) >= 40 && Math.abs(dx) > Math.abs(dy) * 1.2) {
      if (dx < 0) nextSlide();
      else previousSlide();
    }
  },
  { passive: true },
);

// Fullscreen state & idle HUD dimming
document.addEventListener('fullscreenchange', () => {
  const isFullscreen = Boolean(document.fullscreenElement);
  document.body.classList.toggle('is-fullscreen', isFullscreen);
  fullscreenButton?.setAttribute('aria-pressed', String(isFullscreen));
});

function notePointerActivity() {
  document.body.classList.remove('controls-idle');
  window.clearTimeout(idleTimer);
  idleTimer = window.setTimeout(() => {
    document.body.classList.add('controls-idle');
  }, 2400);
}

document.addEventListener('mousemove', notePointerActivity, { passive: true });
document.addEventListener('keydown', notePointerActivity, { passive: true });

// Restore theme preference & initialize slide
try {
  const saved = localStorage.getItem(themeStorageKey);
  if (saved && themeModes.includes(saved)) {
    applyTheme(saved, { persist: false });
  }
} catch {
  // Ignore storage access errors.
}

buildOverviewGrid();
const initialIndex = parseHashIndex() ?? 0;
setSlide(initialIndex, { updateHash: false, announce: false });
