import { DECK_EVENTS, type SlideChangeDetail } from './events';
import { normalizeBase, slideHref } from '../data/slides';

type ThemeMode = 'system' | 'light' | 'dark';
type HistoryMode = 'push' | 'replace' | 'none';

const themeModes: readonly ThemeMode[] = ['system', 'light', 'dark'];
const themeStorageKey = 'right-meow-theme';
const baseUrl = normalizeBase(document.documentElement.dataset.base ?? '/');

function isThemeMode(value: string | undefined): value is ThemeMode {
  return value === 'system' || value === 'light' || value === 'dark';
}

const slides = [...document.querySelectorAll<HTMLElement>('.slide[data-slide]')];
const counter = document.querySelector<HTMLElement>('#slide-counter');
const announcer = document.querySelector<HTMLElement>('#slide-announcer');
const overview = document.querySelector<HTMLElement>('#overview');
const overviewGrid = document.querySelector<HTMLElement>('#overview-grid');
const notesPanel = document.querySelector<HTMLElement>('#notes-panel');
const notesContent = document.querySelector<HTMLElement>('#notes-content');
const themeChip = document.querySelector<HTMLElement>('#theme-chip');
const prevButton = document.querySelector<HTMLButtonElement>('[data-action="previous"]');
const nextButton = document.querySelector<HTMLButtonElement>('[data-action="next"]');
const overviewButton = document.querySelector<HTMLButtonElement>('[data-action="overview"]');
const notesButton = document.querySelector<HTMLButtonElement>('[data-action="notes"]');
const fullscreenButton = document.querySelector<HTMLButtonElement>('[data-action="fullscreen"]');
const copyButton = document.querySelector<HTMLButtonElement>('#copy-install');
const copyStatus = document.querySelector<HTMLElement>('#copy-status');
const shortcutPreviewText = document.querySelector<HTMLElement>('#shortcut-preview-text');

let activeIndex = 0;
let touchStartX: number | null = null;
let touchStartY: number | null = null;
let idleTimer = 0;
let copiedTimer = 0;

if (slides.length === 0) {
  throw new Error('Slideshow requires at least one slide section.');
}

function getSlideTitle(slide: HTMLElement | undefined): string {
  const label = slide?.getAttribute('aria-label') ?? '';
  return label.replace(/^Slide \d+ of \d+:\s*/, '');
}

function getDocumentTitle(slideNumber: number, slide: HTMLElement | undefined): string {
  const title = getSlideTitle(slide);
  if (slideNumber === 1 || !title) {
    return 'Right Meow — Focus on One GitHub Task. Right Meow.';
  }
  return `${title} — Right Meow`;
}

function normalizePathname(pathname: string): string {
  if (pathname.length > 1 && pathname.endsWith('/')) {
    return pathname.slice(0, -1);
  }
  return pathname;
}

function parsePathIndex(): number | null {
  const relative = location.pathname.startsWith(baseUrl)
    ? location.pathname.slice(baseUrl.length)
    : location.pathname.replace(/^\/+/, '');
  const trimmed = relative.replace(/^\/+|\/+$/g, '');
  if (trimmed === '' || trimmed === 'index.html') {
    return 0;
  }
  const match = trimmed.match(/^(\d+)(?:\/index\.html)?$/);
  if (!match) return null;
  const parsed = Number(match[1]) - 1;
  if (Number.isNaN(parsed)) return null;
  return Math.max(0, Math.min(slides.length - 1, parsed));
}

function parseLegacyHashIndex(): number | null {
  const match = location.hash.match(/^#slide-(\d+)$/);
  if (!match) return null;
  const parsed = Number(match[1]) - 1;
  if (Number.isNaN(parsed)) return null;
  return Math.max(0, Math.min(slides.length - 1, parsed));
}

function setSlide(
  index: number,
  { historyMode = 'push', announce = true }: { historyMode?: HistoryMode; announce?: boolean } = {},
): void {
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
  const activeSlide = slides[activeIndex];
  if (counter) {
    counter.innerHTML = `${number} <span>/</span> ${slides.length}`;
  }
  if (prevButton) prevButton.disabled = activeIndex === 0;
  if (nextButton) nextButton.disabled = activeIndex === slides.length - 1;

  document.title = getDocumentTitle(number, activeSlide);

  if (announce && announcer) {
    announcer.textContent = `Slide ${number} of ${slides.length}: ${getSlideTitle(activeSlide)}`;
  }

  if (historyMode !== 'none') {
    const targetPath = slideHref(number, baseUrl);
    const currentPath = normalizePathname(location.pathname);
    const desiredPath = normalizePathname(targetPath);
    if (currentPath !== desiredPath || location.hash) {
      if (historyMode === 'replace') {
        history.replaceState({ slide: number }, '', targetPath);
      } else {
        history.pushState({ slide: number }, '', targetPath);
      }
    }
  }

  updateOverviewSelection();
  updateNotes();

  const detail: SlideChangeDetail = {
    index: activeIndex,
    previousIndex,
    count: slides.length,
  };
  document.dispatchEvent(new CustomEvent<SlideChangeDetail>(DECK_EVENTS.slideChange, { detail }));
}

function nextSlide(): void {
  if (activeIndex < slides.length - 1) {
    setSlide(activeIndex + 1);
  }
}

function previousSlide(): void {
  if (activeIndex > 0) {
    setSlide(activeIndex - 1);
  }
}

function buildOverviewGrid(): void {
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

function updateOverviewSelection(): void {
  if (!overviewGrid) return;
  overviewGrid.querySelectorAll('.overview-card').forEach((card, index) => {
    card.setAttribute('aria-current', String(index === activeIndex));
  });
}

function toggleOverview(shouldOpen = overview?.hidden ?? false): void {
  if (!overview) return;
  overview.inert = !shouldOpen;
  overview.hidden = !shouldOpen;
  overviewButton?.setAttribute('aria-pressed', String(shouldOpen));

  if (shouldOpen) {
    updateOverviewSelection();
    overview.querySelector<HTMLButtonElement>('.overview-card[aria-current="true"]')?.focus();
  } else {
    overviewButton?.focus();
  }
}

function updateNotes(): void {
  if (!notesContent) return;
  const note = slides[activeIndex]?.querySelector('.speaker-notes');
  notesContent.textContent = note?.textContent?.trim() ?? '';
}

function toggleNotes(shouldOpen = notesPanel?.hidden ?? false): void {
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

function applyTheme(mode: string | undefined, { persist = true, announce = false } = {}): void {
  const validMode: ThemeMode = isThemeMode(mode) ? mode : 'system';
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

function cycleTheme(): void {
  const current = document.documentElement.dataset.theme;
  const currentMode: ThemeMode = isThemeMode(current) ? current : 'system';
  const nextMode = themeModes[(themeModes.indexOf(currentMode) + 1) % themeModes.length];
  applyTheme(nextMode, { persist: true, announce: true });
}

function toggleFullscreen(): void {
  if (document.fullscreenElement) {
    document.exitFullscreen().catch(() => {});
  } else if (document.documentElement.requestFullscreen) {
    document.documentElement.requestFullscreen().catch(() => {});
  }
}

function handleAction(action: string | undefined): void {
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
      document.dispatchEvent(new CustomEvent(DECK_EVENTS.toggleTimer));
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

// Slide 6 interactive shortcut preview, internal slide links & delegated control actions
document.addEventListener('click', (event: MouseEvent) => {
  const target = event.target;
  if (!(target instanceof Element)) return;

  const slideLink = target.closest<HTMLAnchorElement>('a[data-slide-link]');
  if (slideLink && event.button === 0 && !event.metaKey && !event.ctrlKey && !event.shiftKey && !event.altKey) {
    const targetSlide = Number(slideLink.dataset.slideLink);
    if (!Number.isNaN(targetSlide) && targetSlide >= 1 && targetSlide <= slides.length) {
      event.preventDefault();
      setSlide(targetSlide - 1);
      return;
    }
  }

  const keycapButton = target.closest<HTMLElement>('[data-shortcut-preview]');
  if (keycapButton && shortcutPreviewText) {
    document.querySelectorAll('[data-shortcut-preview]').forEach((btn) => {
      btn.setAttribute('aria-pressed', String(btn === keycapButton));
    });
    shortcutPreviewText.textContent = keycapButton.dataset.shortcutPreview ?? '';
    return;
  }

  const actionButton = target.closest<HTMLElement>('[data-action]');
  if (actionButton) {
    handleAction(actionButton.dataset.action);
  }
});

// Slide 13 copy-to-clipboard with 1.2 s feedback morph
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
document.addEventListener('keydown', (event: KeyboardEvent) => {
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
    document.dispatchEvent(new CustomEvent(DECK_EVENTS.toggleAuto));
    event.preventDefault();
    return;
  }

  if (event.shiftKey && key === 'r') {
    document.dispatchEvent(new CustomEvent(DECK_EVENTS.resetTotal));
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
      document.dispatchEvent(new CustomEvent(DECK_EVENTS.toggleTimer));
      event.preventDefault();
      break;
    case 'p':
      document.dispatchEvent(new CustomEvent(DECK_EVENTS.toggleTimerRun));
      event.preventDefault();
      break;
    case 'r':
      document.dispatchEvent(new CustomEvent(DECK_EVENTS.resetSlide));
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

// Listen for auto-advance requests from timer.ts
document.addEventListener(DECK_EVENTS.requestNext, () => {
  nextSlide();
});

// Path routing (browser back / forward)
window.addEventListener('popstate', () => {
  const pathIndex = parsePathIndex();
  if (pathIndex !== null && pathIndex !== activeIndex) {
    setSlide(pathIndex, { historyMode: 'none' });
  }
});

// Touch swipe navigation (>= 40 px horizontal)
document.addEventListener(
  'touchstart',
  (event: TouchEvent) => {
    if (event.touches.length === 1) {
      touchStartX = event.touches[0].clientX;
      touchStartY = event.touches[0].clientY;
    }
  },
  { passive: true },
);

document.addEventListener(
  'touchend',
  (event: TouchEvent) => {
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

function notePointerActivity(): void {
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
  if (saved && isThemeMode(saved)) {
    applyTheme(saved, { persist: false });
  }
} catch {
  // Ignore storage access errors.
}

buildOverviewGrid();
const legacyHashIndex = parseLegacyHashIndex();
const initialFromAttr = Number(document.documentElement.dataset.initialSlide ?? '1') - 1;
const initialIndex = legacyHashIndex ?? parsePathIndex() ?? (Number.isNaN(initialFromAttr) ? 0 : initialFromAttr);
const shouldNormalizeUrl = legacyHashIndex !== null || normalizePathname(location.pathname) === `${baseUrl}1`;
setSlide(initialIndex, { historyMode: shouldNormalizeUrl ? 'replace' : 'none', announce: false });
