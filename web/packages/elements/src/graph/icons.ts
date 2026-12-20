// The graph's own icons: a cluster that repeats, an inner view and its control; and
// two marks a host may give its nodes through `renderIcon`: a prompt and a lambda.
import { html } from 'lit';

/** A cycle: a circle that comes back round to where it started, its head at the top right. */
export const cycleIcon = (size = 14) =>
  html`<svg class="ic loop-ic" width=${size} height=${size} viewBox="0 0 16 16" aria-hidden="true" focusable="false">
    <path d="M12.7,9.71 A5,5 0 1 1 11.21,4.17" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round"></path>
    <path d="M12.44,5.2 L9.15,5.06 L11.73,2 z" fill="currentColor"></path>
  </svg>`;

/** Something with an inner view: two cards, one behind the other, as a node with one is drawn. */
export const innerIcon = () =>
  html`<svg class="ic in-ic" width="12" height="12" viewBox="0 0 12 12" aria-hidden="true" focusable="false">
    <rect x="3.4" y="0.7" width="7.9" height="7.9" rx="1.6" fill="none" stroke="currentColor" stroke-width="1.2"></rect>
    <path d="M0.7,3.6 V9.7 Q0.7,11.3 2.3,11.3 H8.4" fill="none" stroke="currentColor" stroke-width="1.2" stroke-linecap="round"></path>
  </svg>`;

/** Show inside (a plus) or hide inside (a minus), in a square: the control of an item that can be drawn open. */
export const toggleIcon = (open: boolean) =>
  html`<svg class="ic tog-ic" width="12" height="12" viewBox="0 0 12 12" aria-hidden="true" focusable="false">
    <rect x="0.7" y="0.7" width="10.6" height="10.6" rx="2.2" fill="none" stroke="currentColor" stroke-width="1.2"></rect>
    <path d=${open ? 'M3.5,6 H8.5' : 'M3.5,6 H8.5 M6,3.5 V8.5'} fill="none" stroke="currentColor" stroke-width="1.3" stroke-linecap="round"></path>
  </svg>`;

/** A prompt in a square: a chevron and a cursor line. In `currentColor`; `.prompt-ic` for the host's colour. */
export const promptIcon = () =>
  html`<svg class="ic prompt-ic" width="12" height="12" viewBox="0 0 12 12" fill="none" stroke="currentColor" stroke-width="1.35"
    aria-hidden="true" focusable="false">
    <rect x="1" y="1" width="10" height="10"></rect>
    <path d="M3.5 4.2L5.8 6 3.5 7.8M6.5 8h2.2" stroke-linecap="square"></path>
  </svg>`;

/** A lambda: a function. In `currentColor`; `.lambda-ic` for the host's colour. */
export const lambdaIcon = () =>
  html`<svg class="ic lambda-ic" width="12" height="12" viewBox="0 0 12 12" fill="none" stroke="currentColor" stroke-width="1.35"
    stroke-linecap="square" aria-hidden="true" focusable="false">
    <path d="M3.2 2.2h1.4l4.2 7.6M5.7 5.8L3.2 9.8"></path>
  </svg>`;
