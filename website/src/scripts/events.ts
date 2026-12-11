export interface SlideChangeDetail {
  index: number;
  previousIndex: number;
  count: number;
}

export const DECK_EVENTS = {
  slideChange: 'deck:slidechange',
  requestNext: 'deck:request-next',
  toggleTimer: 'deck:toggle-timer',
  toggleTimerRun: 'deck:toggle-timer-run',
  resetSlide: 'deck:reset-slide',
  resetTotal: 'deck:reset-total',
  toggleAuto: 'deck:toggle-auto',
} as const;

declare global {
  interface DocumentEventMap {
    'deck:slidechange': CustomEvent<SlideChangeDetail>;
    'deck:request-next': CustomEvent<void>;
    'deck:toggle-timer': CustomEvent<void>;
    'deck:toggle-timer-run': CustomEvent<void>;
    'deck:reset-slide': CustomEvent<void>;
    'deck:reset-total': CustomEvent<void>;
    'deck:toggle-auto': CustomEvent<void>;
  }
}
